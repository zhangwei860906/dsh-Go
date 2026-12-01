// Actual DSH Host + original PAW MCP. Only the model responses are synthetic.
// The isolated DSH store is removed; no production session/profile is changed.
import assert from 'node:assert/strict';
import {createServer} from 'node:http';
import {createHash} from 'node:crypto';
import {spawn} from 'node:child_process';
import {once} from 'node:events';
import {mkdtemp,mkdir,writeFile,rm,readFile} from 'node:fs/promises';
import {homedir,tmpdir} from 'node:os';
import {join,resolve} from 'node:path';
import {preparePreset,PRESET_ID} from './prepare-preset.mjs';
const home=homedir(), dsh=join(home,'.local/lib/node_modules/@deepseek-ai/dsh');
const entry=resolve(process.argv[2]);
const profile=join(home,'.dsh-beta/profiles/desktop/cordis.patch.yml');
const root=await mkdtemp(join(tmpdir(),'paw-trading-role-'));
const privateHome=join(root,'home'), work=join(root,'work');
await mkdir(privateHome);await mkdir(work);
const patch=await preparePreset({profilePatch:profile,dshPackage:join(dsh,'package.json'),serverEntry:entry,tradingRead:true});
const connector=patch[0].insert[0].config.plugins.find(x=>x.id==='paw-trading-read').config;
connector.env.HOME=home; // original authorized MCP home only, DSH stays isolated
const toolName=(raw)=>{
 const v='mcp__paw-trading__'+raw,n=v.replace(/[^a-zA-Z0-9_-]/g,'_');
 return n===v?n:n.slice(0,51)+'_'+createHash('sha256').update('paw-trading\0'+raw).digest('hex').slice(0,12);
};
let modelTurns=0,modelReceipt=false,roleTools=[],fixtureFailure;
const fake=createServer(async(req,res)=>{
 try{
  if(req.method!=='POST'){
   res.writeHead(404);res.end();return;
  }
  let bytes='';for await(const c of req)bytes+=c;
  const b=JSON.parse(bytes);modelTurns++;
  const tools=(b.tools||[]).map(t=>t.name);
  const frames=[{type:'message_start',message:{id:'candidate-'+modelTurns,type:'message',role:'assistant',model:b.model,content:[],usage:{input_tokens:3,output_tokens:0}}}];
  let call;
  if(modelTurns===1){
   roleTools=tools;
   assert(!tools.some(n=>/^(bash|write|edit|run_code)$/.test(n)||/confirm_paper_operation|submit_factory_task|start_factory_test|set_primary_watchlist_member/.test(n)),'unrelated execution tool visible');
   const name=tools.find(n=>n.includes('paw_get_paper_session'));
   assert(name,'paper tool not visible');
   call={name,input:{}};
  }else if(modelTurns===2){
   assert(JSON.stringify(b.messages).includes('paper_session'),'actual paper evidence did not reach DSH model');
   const name=tools.find(n=>n.includes('paw_list_market_quotes'));
   assert(name,'market tool not visible');
   call={name,input:{venue:'okx',limit:1,compact:true}};
  }else if(modelTurns===3){
   const t=JSON.stringify(b.messages);
   assert(/market_quotes|market_list/.test(t),'market result missing from DSH model input');
   modelReceipt=true;
  }else throw Error('unexpected model turn');
  if(call)frames.push({type:'content_block_start',index:0,content_block:{type:'tool_use',id:'read-'+modelTurns,name:call.name,input:{}}},
    {type:'content_block_delta',index:0,delta:{type:'input_json_delta',partial_json:JSON.stringify(call.input)}});
  else frames.push({type:'content_block_start',index:0,content_block:{type:'text',text:''}},
    {type:'content_block_delta',index:0,delta:{type:'text_delta',text:'ISOLATED_READ_TOOL_CHAIN_OK'}});
  frames.push({type:'content_block_stop',index:0},{type:'message_delta',delta:{stop_reason:call?'tool_use':'end_turn',stop_sequence:null},usage:{output_tokens:5}},{type:'message_stop'});
  res.writeHead(200,{'content-type':'text/event-stream'});
  res.end(frames.map(f=>'event: '+f.type+'\ndata: '+JSON.stringify(f)+'\n\n').join(''));
 }catch(e){fixtureFailure=e.message;res.writeHead(500,{'content-type':'application/json'});res.end(JSON.stringify({error:{type:'invalid_request_error',message:'fixture verification failed'}}));}
});
fake.listen(0,'127.0.0.1');await once(fake,'listening');
const rows=['session-title-llm','llm-pi-ai','llm-deepseek-account','session-telemetry-otel','desktop-product-telemetry','web-search-deepseek','web-deepseek-api','web-fetch-http','tool-web'].map(id=>({id,disabled:true}));
rows.push(
 {id:'llm-deepseek',config:{baseURL:'http://127.0.0.1:'+fake.address().port+'/v1',apiKeyEnv:'DSH_PAW_TEST_KEY',thinking:'disabled',maxTokens:2048}},
 {id:'agent-default-model',config:{provider:'deepseek-official',model:'deepseek-flash'}},
 {id:'session-persistence-jsonl',config:{root:join(privateHome,'sessions'),compression:'none'}},
 {id:'sandbox-policy',config:{mode:'read-only',workspaceRoot:work}},
 {id:'permission',config:{presets:{'paw-read-test':{sandbox:'read-only',approval:'ask'}},defaultPreset:'paw-read-test'}},
 {id:'fs-sandbox',config:{cwd:work}},
 ...patch);
const patchPath=join(root,'patch.json');await writeFile(patchPath,JSON.stringify(rows),{mode:0o600});
const env=Object.fromEntries(['PATH','LANG','LC_ALL','TMPDIR'].filter(k=>process.env[k]).map(k=>[k,process.env[k]]));
Object.assign(env,{HOME:privateHome,DSH_HOME:privateHome,DSH_TELEMETRY_DISABLED:'1',DSH_PAW_TEST_KEY:'synthetic-no-real-provider-key',CI:'true'});
const child=spawn(join(home,'.local/bin/dsh'),['web','--patch',patchPath,'--host','127.0.0.1','--port','0','--no-open'],{cwd:work,env,stdio:['ignore','pipe','pipe']});
const exited=once(child,'close');let log='';
const ready=Promise.withResolvers();function receive(c){log+=c;const u=log.match(/http:\/\/127\.0\.0\.1:\d+\/\?token=[\w-]+/);if(u)ready.resolve(u[0]);}
child.stdout.on('data',receive);child.stderr.on('data',receive);
const watchdog=setTimeout(()=>child.kill('SIGKILL'),65000);
try{
 const launch=await Promise.race([ready.promise,exited.then(()=>{throw Error('isolated host exited before ready')})]);
 const base=new URL(launch).origin;
 const login=await fetch(launch,{redirect:'manual',signal:AbortSignal.timeout(10000)});
 const cookie=login.headers.getSetCookie().map(x=>x.split(';',1)[0]).join('; ');assert(cookie);
 let i=0;
 async function rpc(method,args={}){
  const r=await fetch(base+'/api/'+method,{method:'POST',headers:{cookie,origin:base,'content-type':'application/json'},
   body:JSON.stringify({type:'client-request',rpcId:'paw-role-'+(++i),method,payload:{args}}),signal:AbortSignal.timeout(30000)});
  assert.equal(r.status,200,method);const out=(await r.json()).result;
  if(!out.ok)throw Error(method+': '+out.error?.code);return out.value;
 }
 const list=await rpc('agentPresets/list');
 const role=list.presets.find(x=>x.id===PRESET_ID);console.log(JSON.stringify({presetIds:list.presets.map(x=>x.id),roleBroken:role?.broken?String(role.broken).slice(0,280):null}));assert(role&&!role.broken,'role missing/broken');
 const doc=await rpc('agentPresets/read',{agentPreset:PRESET_ID});assert(doc.agentPreset===PRESET_ID&&doc.content.includes('paw-trading-read'));
 console.log(JSON.stringify({roleRegistered:true,roleReadable:true,defaultUnchanged:list.presets.some(p=>p.id!==PRESET_ID&&p.isDefault)}));
 const made=await rpc('session/create',{request:{agentPreset:PRESET_ID,cwd:work}});
 assert.equal(made.agentPreset,PRESET_ID);
 const proj=await rpc('session/projections',{request:{sessionId:made.sessionId}});assert.equal(proj.values.agentPreset,PRESET_ID);
 console.log(JSON.stringify({sessionRoleVerified:true,sessionId:made.sessionId}));
 const sent=await rpc('session/prompt',{request:{sessionId:made.sessionId,requestId:'paw-trading-isolated-read-1',mode:'queue',content:[{type:'text',text:'仅验收原 PAW 只读数据通道，读取模拟账户及行情，不执行交易。'}]}});
 assert.equal(sent.accepted,true);
 const result=await rpc('session/wait',{request:{sessionId:made.sessionId,timeoutMs:25000}});
 assert.equal(result.reason,'idle');
 assert(modelReceipt,'model chain not verified '+(fixtureFailure||''));
 assert(JSON.stringify(result).includes('ISOLATED_READ_TOOL_CHAIN_OK'));
 console.log(JSON.stringify({status:'PASS_DSH_NATIVE_ROLE_REAL_MCP_SYNTHETIC_MODEL',modelTurns,roleToolCount:roleTools.length,realMcpReads:2,modelReceipt,realTradingWrites:0}));
}catch(e){
 console.log(JSON.stringify({status:'BLOCKED',reason:String(e.message).slice(0,240),fixtureFailure,modelTurns,roleToolCount:roleTools.length}));
 // Diagnostics without launch tokens, raw tool results or credential material.
 console.log('host_errors',log.split('\n').filter(x=>/error|failed|did not activate/i.test(x)).map(x=>x.replace(/token=[^\s]+/g,'token=[REDACTED]')).slice(-8).join('\n').slice(0,1400));
 process.exitCode=1;
}finally{
 child.kill('SIGTERM');await exited;clearTimeout(watchdog);fake.closeAllConnections();await new Promise(r=>fake.close(r));await rm(root,{recursive:true,force:true});
}
