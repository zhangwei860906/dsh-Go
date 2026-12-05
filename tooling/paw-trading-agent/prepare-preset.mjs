/** Generate a reviewable, local DSH preset overlay. Never write a running
 * profile or copy credential contents. The PAW server is the original module
 * (or a reviewed candidate worktree), not a new trading implementation. */
import {createRequire} from 'node:module';
import {readFile,writeFile,realpath,stat} from 'node:fs/promises';
import {homedir} from 'node:os';
import {join,resolve,dirname,basename} from 'node:path';
import {pathToFileURL} from 'node:url';

export const PRESET_ID = 'trading-agent';
export async function preparePreset({profilePatch, dshPackage, serverEntry, output, tradingRead=false}) {
  const require=createRequire(dshPackage);
  const yaml=require('yaml');
  const source=yaml.parse(await readFile(profilePatch,'utf8'));
  const row=source.flatMap(r=>r.insert||[]).find(r=>r.id==='paw-studio-mcp');
  if(!row||row.name!=='@deepseek-ai/dsh-mcp-client'||row.config.transport!=='stdio') throw Error('ORIGINAL_PAW_MCP_UNAVAILABLE');
  const c=row.config;
  if(!Array.isArray(c.args)||c.args.length!==1||basename(c.args[0])!=='server.mjs')throw Error('ORIGINAL_PAW_ENTRY_UNVERIFIED');
  const original=await realpath(c.args[0]);
  const entry=await realpath(serverEntry||original);
  if(basename(entry)!=='server.mjs'||!entry.endsWith('/apps/strategy-factory/integrations/chatgpt/server.mjs'))throw Error('PAW_ENTRY_IDENTITY_INVALID');
  const env={PAW_MCP_READ_ONLY:'1'};
  // Keep existing authorization and transport mode. Only file references,
  // not token bytes or provider secrets, enter the generated overlay.
  for(const key of ['PAW_PLUGIN_FACTORY_RUNTIME','PAW_MCP_HTTP_TOKEN_FILE','PAW_PROJECT_IDENTITY_TOKEN_FILE']) {
    if(typeof c.env?.[key]==='string'&&c.env[key])env[key]=c.env[key];
  }
  if(tradingRead) env.PAW_MCP_TRADING_AGENT_READ='1';
  for(const key of ['PAW_MCP_HTTP_TOKEN_FILE','PAW_PROJECT_IDENTITY_TOKEN_FILE']) {
    if(env[key]&&!(await stat(env[key])).isFile())throw Error('PAW_CREDENTIAL_REFERENCE_INVALID');
  }
  const connector={serverName:'paw-trading',transport:'stdio',command:c.command,args:[entry],cwd:dirname(entry),
    env,failOnStartupError:true,startupTimeoutMs:20000,toolCallTimeoutMs:20000,toolLoading:'eager',
    reconnect:{enabled:true,maxAttempts:3}};
  const prefix=[
    '你是 PAW 的全局交易智能体（trading-agent），使用 DSH 当前会话所选模型。',
    '对话、分析、记忆与任务恢复都服务于 PAW，不依赖某个固定页面或币种。',
    '优先使用 paw-trading MCP 的原始只读工具取得证据；根据实际工具目录调用，不虚构工具、账户、价格、状态或结果。',
    '准确区分模拟与实盘、快照与实时、请求受理与实际完成。缺失数据明确说缺失，绝不把读取失败解释为零。',
    '分析可提出交易计划，但不得自行下单、撤单、启动策略、变更资金或风险配置。实际操作留在原 PAW 交易页面及其权限与确认机制。',
    '历史任务优先按原编号只读查回，不能重发未知结果。图片和附件按模型实际能力理解，不声称未读内容已读。',
    '此角色没有普通代码代理的终端、文件写入、策略制造权限；只使用本角色获准的专业工具。'
  ].join('\n');
  const patch=[{insert:[{id:'preset-trading-agent',name:'@deepseek-ai/dsh-agent-preset',config:{
    id:PRESET_ID,name:'PAW 交易智能体',description:'DSH 全局专业交易分析；原 PAW 只读 MCP；不依赖 Tab',order:80,plugins:[
      {id:'persona',name:'@deepseek-ai/dsh-persona',config:{complete:true,includeRuntimeContext:true,prefix}},
      {id:'time-context',name:'@deepseek-ai/dsh-time-context'},
      {id:'paw-trading-read',name:'@deepseek-ai/dsh-mcp-client',config:connector},
      {id:'compaction',name:'cordis:group',group:true,isolate:{compaction:true},config:[{id:'compaction-basic',name:'@deepseek-ai/dsh-compaction-basic'},{id:'command-compact',name:'@deepseek-ai/dsh-command-compact'}]}
    ]
  }}]}];
  if(output) await writeFile(output,JSON.stringify(patch,null,2)+'\n',{mode:0o600,flag:'wx'});
  return patch;
}

if(process.argv[1]&&import.meta.url===pathToFileURL(resolve(process.argv[1])).href) {
  const args=process.argv.slice(2);
  if(args.length<2||args.length>3)throw Error('usage: node prepare-preset.mjs EXISTING_PROFILE_PATCH OUTPUT [PAW_CANDIDATE_SERVER]');
  const [profilePatch,output,serverEntry]=args;
  await preparePreset({profilePatch,dshPackage:join(homedir(),'.local/lib/node_modules/@deepseek-ai/dsh/package.json'),serverEntry,output,tradingRead:!!serverEntry});
  console.log(JSON.stringify({preset:PRESET_ID,readOnly:true,candidateTradingReads:!!serverEntry,output:basename(output)}));
}
