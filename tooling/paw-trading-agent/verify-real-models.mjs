// Real DSH model route acceptance: no model credential bytes are written
// to disk, printed, or sent to the MCP subprocess. Only non-sensitive
// synthetic questions are submitted to the user's configured provider.
import assert from 'node:assert/strict';
import {createRequire} from 'node:module';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {mkdtemp,mkdir,writeFile,readFile,rm} from 'node:fs/promises';
import {homedir,tmpdir} from 'node:os';
import {join} from 'node:path';
import {preparePreset,PRESET_ID} from './prepare-preset.mjs';
const home=homedir(),dsh=join(home,'.local/lib/node_modules/@deepseek-ai/dsh');
const yaml=createRequire(join(dsh,'package.json'))('yaml');
const profile=join(home,'.dsh-beta/profiles/desktop/cordis.patch.yml');
const source=yaml.parse(await readFile(profile,'utf8'));
const provider=source.flatMap(r=>[r,...(r.insert||[])]).find(r=>r.id==='llm-pi-ai')?.config?.providers?.yigekey;
assert(provider&&provider.api==='openai-completions','original provider config missing');
assert(new URL(provider.baseURL).origin==='https://api.router.ai','unexpected provider origin');
const refs=yaml.parse(await readFile(join(home,'.dsh-beta/.credentials.yaml'),'utf8')).refs;
const key=refs[provider.apiKeyEnv];assert(typeof key==='string'&&key,'credential missing');
const models=['claude-sonnet-5-5','gpt-6.2-astra'];
for(const model of models)assert(provider.models.some(m=>m.id===model));
const root=await mkdtemp(join(tmpdir(),'paw-real-model-')),privateHome=join(root,'home'),work=join(root,'work');
await mkdir(privateHome);await mkdir(work);
const patch=await preparePreset({profilePatch:profile,dshPackage:join(dsh,'package.json'),serverEntry:process.argv[2],tradingRead:true});
// Model verification needs no PAW business data. Use the identical role
// identity and persona, with the MCP connector omitted ONLY in this isolated
// model transport test, so the external endpoint cannot see account data.
const role=patch[0].insert[0].config;
role.plugins=role.plugins.filter(x=>x.id!=='paw-trading-read');
const rows=['session-title-llm','llm-deepseek-account','llm-deepseek','session-telemetry-otel','desktop-product-telemetry','web-search-deepseek','web-deepseek-api','web-fetch-http','tool-web'].map(id=>({id,disabled:true}));
rows.push({id:'llm-pi-ai',name:'@deepseek-ai/dsh-llm-pi-ai',config:{providers:{yigekey:provider}}},
 {id:'agent-default-model',config:{provider:'yigekey',model:models[0]}},
 {id:'session-persistence-jsonl',config:{root:join(privateHome,'sessions'),compression:'none'}},
 {id:'sandbox-policy',config:{mode:'read-only',workspaceRoot:work}},
 {id:'permission',config:{presets:{'paw-read-test':{sandbox:'read-only',approval:'ask'}},defaultPreset:'paw-read-test'}},
 {id:'fs-sandbox',config:{cwd:work}},...patch);
const patchPath=join(root,'patch.json');await writeFile(patchPath,JSON.stringify(rows),{mode:0o600});
const env=Object.fromEntries(['PATH','LANG','LC_ALL','TMPDIR','HTTPS_PROXY','HTTP_PROXY','ALL_PROXY','NO_PROXY'].filter(k=>process.env[k]).map(k=>[k,process.env[k]]));
Object.assign(env,{HOME:privateHome,DSH_HOME:privateHome,DSH_TELEMETRY_DISABLED:'1',CI:'true',[provider.apiKeyEnv]:key});
const child=spawn(join(home,'.local/bin/dsh'),['web','--patch',patchPath,'--host','127.0.0.1','--port','0','--no-open'],{cwd:work,env,stdio:['ignore','pipe','pipe']});
const exited=once(child,'close'),ready=Promise.withResolvers();let log='';
function receive(c){log+=c;const u=log.match(/http:\/\/127\.0\.0\.1:\d+\/\?token=[\w-]+/);if(u)ready.resolve(u[0]);}
child.stdout.on('data',receive);child.stderr.on('data',receive);
const watchdog=setTimeout(()=>child.kill('SIGKILL'),120000);
let failures=0;
try{
 const launch=await Promise.race([ready.promise,exited.then(()=>{throw Error('DSH startup failed')})]);
 const base=new URL(launch).origin,login=await fetch(launch,{redirect:'manual',signal:AbortSignal.timeout(10000)});
 const cookie=login.headers.getSetCookie().map(x=>x.split(';',1)[0]).join('; ');assert(cookie);
 let i=0;
 async function rpc(method,args={}){
  const r=await fetch(base+'/api/'+method,{method:'POST',headers:{cookie,origin:base,'content-type':'application/json'},body:JSON.stringify({type:'client-request',rpcId:'paw-real-'+(++i),method,payload:{args}}),signal:AbortSignal.timeout(55000)});
  assert.equal(r.status,200,method);const out=(await r.json()).result;
  if(!out.ok)throw Error(method+': '+(out.error?.code||'RPC_ERROR'));return out.value;
 }
 const catalog=await rpc('session/modelCatalog');
 function modelIds(x){if(!x||typeof x!=='object')return [];return [...(typeof x.id==='string'?[x.id]:[]),...Object.values(x).flatMap(modelIds)];}
 const ids=modelIds(catalog);
 console.log(JSON.stringify({dshCatalogContainsConfigured:models.map(id=>({id,present:JSON.stringify(catalog).includes(id)})),codexInDshCatalog:ids.filter(x=>/codex/i.test(x))}));
 const made=await rpc('session/create',{request:{agentPreset:PRESET_ID,cwd:work}});
 assert.equal(made.agentPreset,PRESET_ID);
 for(const [index,model] of models.entries()){
  try {
   const select=await rpc('session/selectModel',{request:{sessionId:made.sessionId,provider:'yigekey',model}});
   assert.equal(select.selected?.model,model,'DSH selection not acknowledged');
   const marker='PAW_DSH_MODEL_OK_'+(index+1);
   const sent=await rpc('session/prompt',{request:{sessionId:made.sessionId,requestId:'paw-real-model-'+index,mode:'queue',content:[{type:'text',text:'这是一项无业务数据的模型连通测试。不要调用工具。只输出标记：'+marker}]}});
   assert.equal(sent.accepted,true);
   const finished=await rpc('session/wait',{request:{sessionId:made.sessionId,timeoutMs:45000}});
   const encoded=JSON.stringify(finished);
   const passed=finished.reason==='idle'&&encoded.includes(marker);
   const projection=await rpc('session/projections',{request:{sessionId:made.sessionId}});
   console.log(JSON.stringify({model,provider:'yigekey',selected:select.selected.model,sessionRole:projection.values.agentPreset,waitReason:finished.reason,answerMarkerObserved:passed,modelReadback:projection.values.modelSelection?.lastUsed?.model??null,resultKeys:Object.keys(finished),passed}));
   if(!passed)failures++;
  }catch(e){failures++;console.log(JSON.stringify({model,passed:false,reason:String(e.message).replaceAll(key,'[REDACTED]').slice(0,200)}));}
 }
}catch(e){failures++;console.log(JSON.stringify({status:'BLOCKED',reason:String(e.message).replaceAll(key,'[REDACTED]').slice(0,200)}))}
finally{
 child.kill('SIGTERM');await exited;clearTimeout(watchdog);
 // No provider result body, credentials or auth tokens in evidence.
 const errors=log.split('\n').filter(x=>/error|failed|did not activate/i.test(x)).map(x=>x.replaceAll(key,'[REDACTED]').replace(/token=[^\s]+/g,'token=[REDACTED]')).slice(-4).join('\n');
 if(failures)console.log('diagnostics',errors.slice(0,700));
 await rm(root,{recursive:true,force:true});
}
console.log(JSON.stringify({status:failures?'PARTIAL':'PASS_REAL_DSH_MODEL_SWITCH',failures,provider:'yigekey',noBusinessData:true}));
process.exitCode=failures?1:0;

