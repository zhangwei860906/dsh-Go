"""Read-only historical capability census, anchored to exact branch tips."""
from pathlib import Path
import subprocess as sp, json, ast, re, hashlib, concurrent.futures, collections, sys
repo=Path.home()/'Projects/paw'
out=Path(sys.argv[1]); out.mkdir(parents=True,exist_ok=True)
def git(*args):
 return sp.check_output(['git','-C',str(repo),*args],stderr=sp.DEVNULL)
def txt(*args):return git(*args).decode('utf-8','replace').strip()
head=txt('rev-parse','HEAD')
refs={}
for line in Path('/tmp/paw-trading-agent-remote-refs-20261130.tsv').read_text().splitlines():
 sha,name=line.split(); refs['remote/'+name.removeprefix('refs/heads/')]=sha
for line in txt('for-each-ref','--format=%(objectname) %(refname:short)','refs/heads').splitlines():
 sha,name=line.split(); refs['local/'+name]=sha
# Broad path census includes the original UI, professional core, runtime,
# gateway/control/identity paths, and option-protection workstreams.
scope=['apps/paw-agent-ui','apps/paw-web/src/trading','apps/paw-web/src/trading-hifi.jsx',
'apps/paw-web/scripts/paw_gar_read_proxy_v1.py','apps/paw-web/scripts/paw_gar_recovery_routes_v1.py',
'apps/agent-action-bridge','apps/trading-gateway','apps/coin-catcher-paper',
'services/trading-agent','services/paw-nexus-live/generic-agent-runtime',
'services/paw-strategy-ops-270c7fd7/generic-agent-runtime',
'apps/strategy-factory/integrations/chatgpt',
':(glob)docs/**/[Pp][Aa][Ww]*[Tt][Rr][Aa][Dd][Ii][Nn][Gg]*[Aa][Gg][Ee][Nn][Tt]*',
':(glob)docs/**/paw-trading-agent-options-*/**',':(glob)scripts/*option*',':(glob)scripts/*protection*']
def names(a,b):
 return set(x for x in git('diff','--no-renames','--name-only','-z',a,b,'--',*scope).decode('utf-8','replace').split('\0') if x)
def inspect(sha):
 labels=sorted(k for k,v in refs.items() if v==sha)
 if sp.run(['git','-C',str(repo),'cat-file','-e',sha+'^{commit}'],stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode:
  return {'sha':sha,'refs':labels,'status':'OBJECT_MISSING'}
 if not sp.run(['git','-C',str(repo),'merge-base','--is-ancestor',sha,head],stdout=sp.DEVNULL,stderr=sp.DEVNULL).returncode:
  return {'sha':sha,'refs':labels,'status':'ANCESTOR'}
 base=txt('merge-base',head,sha); branch=names(base,sha)
 if not branch:return {'sha':sha,'refs':labels,'status':'NO_SCOPED_CHANGE','mergeBase':base}
 diff=names(head,sha); newer=names(base,head)
 unresolved=branch&diff; donors=unresolved-newer; conflicts=unresolved&newer
 # Don't call a deleted or historic blob a safe new asset.
 return {'sha':sha,'refs':labels,'status':'SCOPED_DIVERGENCE' if unresolved else 'SCOPED_IDENTICAL',
 'mergeBase':base,'branchChanged':len(branch),'exactAbsorbed':len(branch-diff),
 'donorOnlyPaths':sorted(donors),'bothChangedPaths':sorted(conflicts)}
with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool: branches=list(pool.map(inspect,sorted(set(refs.values()))))
def declaration(path,name):
 tree=ast.parse((repo/path).read_text())
 for n in tree.body:
  if isinstance(n,ast.Assign) and any(isinstance(a,ast.Name) and a.id==name for a in n.targets):return n.value
  if isinstance(n,ast.AnnAssign) and isinstance(n.target,ast.Name) and n.target.id==name:return n.value
 raise ValueError(name)
core='services/trading-agent/atlas_os/trading_agent/capabilities.py'
gar='services/paw-nexus-live/generic-agent-runtime/gar_packages/trading-agent/gar_adapter.py'
proxy='apps/paw-web/scripts/paw_gar_read_proxy_v1.py'
prof=list(ast.literal_eval(declaration(gar,'PROFESSIONAL_READ_ACTIONS')))
coretools=ast.literal_eval(declaration(core,'TOOL_TO_ACTIONS'))
audit=json.loads(ast.literal_eval(declaration(proxy,'ALLOWLIST_SNAPSHOT_JSON')))
actions=[]
for call in ast.walk(declaration('services/trading-agent/atlas_os/trading_agent/execution_engine/governed_write.py','TOOL_SPECS')):
 if isinstance(call,ast.Call) and isinstance(call.func,ast.Name) and call.func.id=='ActionSpec' and call.args:
  a=call.args[0];actions.append(a.value if isinstance(a,ast.Constant) else ast.unparse(a))
matrix=repo/'docs/execution-reports/PAW_TRADING_AGENT_TAKEOVER_20261031/A01_COVERAGE_MATRIX.md'
rows=[]
for line in matrix.read_text().splitlines():
 if re.match(r'^\| [A-Z]+-\d+ \|',line):
  cols=[x.strip() for x in line.split('|')[1:-1]]
  rows.append({'id':cols[0],'domain':cols[1],'action':cols[2],'oldSource':cols[4] if len(cols)>4 else '', 'oldAgent':cols[6] if len(cols)>6 else ''})
packages=[]
for p in ['services/trading-agent/gar_packages/trading-agent/agent.yaml','services/paw-nexus-live/generic-agent-runtime/gar_packages/trading-agent/agent.yaml','services/paw-strategy-ops-270c7fd7/generic-agent-runtime/gar_packages/trading-agent/agent.yaml']:
 s=(repo/p).read_text(); groups={}; current=None
 for l in s.splitlines():
  if re.match(r'^[a-z_]+:',l):
   current=l.split(':',1)[0]
   if current in ['capabilities','tools']: groups[current]=[]
  if current in groups and re.match(r'^  - ',l):groups[current].append(l[4:].strip())
 packages.append({'path':p,'version':re.search(r'^version:\s*(.*)$',s,re.M).group(1).strip('"'),'sha256':hashlib.sha256(s.encode()).hexdigest(),**groups})
# Explicit current state: a manifest or local source is not an operating receipt.
report={'schema':'paw.trading-agent.historical-census.v1','head':head,'scope':scope,
'refs':refs,'branchResults':branches,'manifestVariants':packages,'coreToolFamilies':coretools,
'professionalReadActions':prof,'auditedGarReadTools':{k:{'agent':v['agent_id'],'schema':v['schema']} for k,v in audit['tools'].items() if v.get('dispatch')=='READ_ONLY_DISPATCH_ALLOWED' and v.get('agent_id')=='trading-agent'},
'governedActionDeclarations':actions,'legacyCoverageRows':rows,
'limitations':['Old Mac offline; uncommitted or deleted/unreachable worktrees not proven recovered.','Divergent blobs require semantic review; never replace current authoritative modules with whole historical branches.','Governed writes retained in original business service; no write permission granted by this census.']}
(out/'historical-capability-census.json').write_text(json.dumps(report,ensure_ascii=False,indent=2)+'\n')
c=collections.Counter(b['status'] for b in branches)
print(json.dumps({'head':head,'refs':len(refs),'uniqueTips':len(branches),'classifications':c,
'manifestVariants':len(packages),'coreFamilies':len(coretools),'coreUniqueActions':len(set(x for a in coretools.values() for x in a)),
'professionalReads':len(prof),'governedActionDeclarations':len(actions),'historicalMatrixRows':len(rows),
'garAuditedTradingTools':len(report['auditedGarReadTools']),'uniqueDonorPaths':len(set(x for b in branches for x in b.get('donorOnlyPaths',[]))),
'divergentBothPaths':len(set(x for b in branches for x in b.get('bothChangedPaths',[])))},ensure_ascii=False))
for b in branches:
 if b['status']=='SCOPED_DIVERGENCE':
  print(b['sha'][:9],','.join(b['refs']), 'exact',b['exactAbsorbed'],'donor',len(b['donorOnlyPaths']),'both',len(b['bothChangedPaths']))

