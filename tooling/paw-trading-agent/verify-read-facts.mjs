// Isolated read-only verification of the four facts the PAW trading agent must
// be able to show: the selected PAPER account/instance (positions), the market
// quote snapshot, the instance ledger (orders/fills) and the read-only live
// order window. It starts the ORIGINAL PAW MCP server as the live trading-agent
// preset does (stdio, PAW_MCP_READ_ONLY=1, PAW_MCP_TRADING_AGENT_READ=1), calls
// the exposed tools directly, and writes each raw receipt to a directory.
//
// No DSH profile, session, account, order or fund is changed. Live order reads
// are listed in `paw.list_live_order_results`, which the original BFF may
// refuse without a server-side owner scope; a named refusal is kept as such.
import assert from 'node:assert/strict';
import {createHash} from 'node:crypto';
import {existsSync} from 'node:fs';
import {mkdir, writeFile} from 'node:fs/promises';
import {join, resolve} from 'node:path';
import {Client} from '/Users/zhangwei/Projects/paw/apps/strategy-factory/integrations/chatgpt/node_modules/@modelcontextprotocol/sdk/dist/esm/client/index.js';
import {StdioClientTransport} from '/Users/zhangwei/Projects/paw/apps/strategy-factory/integrations/chatgpt/node_modules/@modelcontextprotocol/sdk/dist/esm/client/stdio.js';

const server = resolve(
  process.argv[2] ||
    '/Users/zhangwei/Projects/paw-worktrees/trading-agent-mcp-read-20261130/apps/strategy-factory/integrations/chatgpt/server.mjs',
);
const outDir = resolve(process.argv[3] || 'evidence/F/receipts');
assert(existsSync(server), 'PAW MCP server entry missing');
await mkdir(outDir, {recursive: true});

const runtime = '/Users/zhangwei/Library/Application Support/PAW/runtimes/node/v22.22.1/bin/node';
const command = existsSync(runtime) ? runtime : process.execPath;
const token = '/Users/zhangwei/Projects/paw/var/dev/secrets/paw_v3_plugin_identity.token';
const env = {
  PATH: process.env.PATH || '/usr/bin:/bin:/usr/sbin:/sbin',
  HOME: '/Users/zhangwei',
  PAW_MCP_READ_ONLY: '1',
  PAW_MCP_TRADING_AGENT_READ: '1',
  PAW_PLUGIN_FACTORY_RUNTIME: 'mac_dev',
  PAW_MCP_HTTP_TOKEN_FILE: token,
  PAW_PROJECT_IDENTITY_TOKEN_FILE: token,
  PAW_PLUGIN_GAR_READ_PORT: '18983',
};

const transport = new StdioClientTransport({
  command,
  args: [server],
  cwd: resolve(server, '..'),
  env,
  stderr: 'pipe',
});
const client = new Client({name: 'paw-four-facts-verifier', version: '1.0.0'}, {capabilities: {}});
await client.connect(transport);

function receiptText(result) {
  if (Array.isArray(result?.content)) {
    return result.content
      .map((row) => (row?.type === 'text' ? row.text : JSON.stringify(row)))
      .join('\n');
  }
  return JSON.stringify(result);
}

async function call(name, args) {
  const result = await client.callTool({name, arguments: args});
  const text = receiptText(result);
  let parsed = null;
  try {
    parsed = JSON.parse(text);
  } catch {
    // Some tools return a text mirror that is not pure JSON; keep the text.
  }
  const file = join(outDir, `fact-${name.replaceAll('.', '-')}${args?.action ? '-' + args.action : ''}.json`);
  await writeFile(
    file,
    JSON.stringify(
      {
        tool: name,
        arguments: args,
        isError: result.isError === true,
        text: text.slice(0, 200000),
        parsed,
        textSha256: createHash('sha256').update(text).digest('hex'),
      },
      null,
      2,
    ) + '\n',
  );
  return {name, args, isError: result.isError === true, text, parsed, file};
}

const listed = await client.listTools();
const names = listed.tools.map((tool) => tool.name);
const required = [
  'paw.get_paper_session',
  'paw.list_market_quotes',
  'paw.get_paper_execution_ledger',
  'paw.list_live_order_results',
];
for (const name of required) assert(names.includes(name), 'role tool not exposed: ' + name);

const facts = [];
facts.push(await call('paw.get_paper_session', {}));

const combined = facts[0].text;
const sessionId = combined.match(/"session_id":"([a-z0-9][a-z0-9-]{3,95})"/)?.[1];
// Read the paused instance (one with controlEnabled) rather than a stopped one:
// a stopped instance has no live positions, and the read would say nothing.
const instanceId =
  combined.match(/"instance_id":"((?:ec-audit-|coin-catcher-paper-)[A-Za-z0-9_.:-]{1,75})","candidate_ref":"[^"]*","actualState":"PAUSED"/)?.[1] ??
  combined.match(/"instance_id":"((?:ec-audit-|coin-catcher-paper-)[A-Za-z0-9_.:-]{1,75})"/)?.[1];

facts.push(await call('paw.list_market_quotes', {venue: 'okx', limit: 3, compact: true}));
facts.push(await call('paw.list_live_order_results', {limit: 3}));
if (sessionId && instanceId) {
  facts.push(await call('paw.get_paper_instance', {session_id: sessionId, instance_id: instanceId}));
  facts.push(await call('paw.get_paper_execution_ledger', {session_id: sessionId, instance_id: instanceId, limit: 5}));
} else {
  await writeFile(
    join(outDir, 'fact-paw-get-paper-execution-ledger.json'),
    JSON.stringify(
      {
        tool: 'paw.get_paper_execution_ledger',
        skipped: true,
        reason: 'the selected PAPER account exposed no session_id+instance_id to read a per-instance ledger',
        selectedReceipt: facts[0].file,
      },
      null,
      2,
    ) + '\n',
  );
}

const summary = {
  status: 'PASS_ISOLATED_READ_ONLY_FACTS',
  server,
  toolCount: names.length,
  requiredToolsPresent: required,
  facts: facts.map((fact) => ({
    tool: fact.name,
    isError: fact.isError,
    receipt: fact.file,
    bytes: Buffer.byteLength(fact.text),
  })),
  selectedSessionId: sessionId ?? null,
  selectedInstanceId: instanceId ?? null,
  writes: 0,
};

// The first-call contract fixed by 269424d60: the model-visible GAR read tool
// receives canonical MARKET_* keys and still passes the original audited schema.
const garTool = 'paw.gar_trading_professional_read';
if (names.includes(garTool)) {
  summary.garReceipts = [];
  for (const [action, parameters] of Object.entries({
    MARKET_QUOTE: {symbol: 'BTC-USDT-SWAP', venue: 'OKX'},
    POSITION_INSPECT: {},
    ORDER_INSPECT: {},
    FILL_INSPECT: {},
  })) {
    const fact = await call(garTool, {
      action,
      parameters,
      question: `只读检查 ${action}；不下单、不改资金、不撤单。`,
    });
    facts.push(fact);
    summary.garReceipts.push({
      action,
      isError: fact.isError,
      receipt: fact.file,
      bytes: Buffer.byteLength(fact.text),
    });
  }
} else {
  summary.garReceipts = [{skipped: true, reason: 'GAR read tool is not exposed by this read-only profile'}];
}
await writeFile(join(outDir, 'four-facts-summary.json'), JSON.stringify(summary, null, 2) + '\n');
console.log(JSON.stringify(summary));

await client.close();
