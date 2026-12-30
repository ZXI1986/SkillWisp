#!/usr/bin/env python3
"""Local Codex assistant. Python 3.9+, no third-party dependencies."""
import os, json, sys, time, datetime as dt, re, subprocess, tempfile, secrets, fcntl
import socket, http.server, urllib.request, threading, shutil, hashlib
from pathlib import Path
from contextlib import contextmanager
from collections import Counter
from zoneinfo import ZoneInfo
os.umask(0o077)
HOME=Path.home()
ROOT=HOME/'.codex'
STATE=ROOT/'command-assistant'
SKILLS=[ROOT/'skills',HOME/'.agents/skills']
CACHE=ROOT/'plugins/cache'
BASE=Path(__file__).resolve().parent.parent
ASSETS=BASE/'assets'
LABELS=json.loads((ASSETS/'labels.json').read_text())
custom=ROOT/'skills/command-assistant/assets/labels.json'
if custom.is_file():
 try:LABELS.update(json.loads(custom.read_text()))
 except (OSError,ValueError,TypeError):pass
TZ=ZoneInfo('Asia/Shanghai')
EVENTS=['suggest','accept','decline','used','failed']
VALID=re.compile(r'[a-zA-Z0-9_.:+-]{1,140}')
TOOLS={
'search':'联网搜索','exec_command':'本机终端','view_image':'检查本地图片','apply_patch':'编辑文件','browser':'浏览器操作','computer-use':'操作电脑','spawn_agent':'多代理协作','codex_app':'项目与会话管理','automations':'定时自动化','apple-reminders':'苹果日历与提醒事项','node_repl':'JavaScript 执行','xcode':'苹果应用开发','github':'代码仓库与议题','gmail':'邮件处理','chatgpt_space':'协作空间','codex_document_control':'文档控制','sound':'音频生成','sites':'网站管理','pets':'桌面宠物','plugin_management':'插件目录','video_understanding':'视频分析','wallet':'钱包','safety_settings':'安全设置','hotline':'热线查询','goals':'目标管理','dws-minutes':'钉钉听记命令','request_user_input_async':'交互提问','clock':'时间查询','image_gen':'图片生成与编辑'}
PLUGINS={'codex-app-tools':'桌面项目与会话','chrome':'Chrome 自动化','browser':'浏览器自动化','unified-computer-use':'桌面与浏览器控制','computer-use':'电脑操作','mattpocock-skills':'需求与工程方法','github':'代码仓库与议题','gmail':'谷歌邮箱','openai-templates':'默认办公模板','pages':'协作页面与空间','cloud-environment':'云端计算机','work-pets':'桌面宠物','video-tool':'视频理解','audiogen':'音频生成','plugin-management':'插件管理','sites':'网站搭建','spreadsheets':'表格','documents':'文档','pdf':'PDF 文件','presentations':'演示文稿','visualize':'交互可视化','template-creator':'办公模板','plan':'计划模式'}
FLOWS=[
 ('需求与决策','grill-with-docs domain-modeling'),
 ('产品原型','grill-me prototype impeccable'),
 ('数据汇报','spreadsheets Presentations'),
 ('界面打磨','impeccable make-interfaces-feel-better'),
 ('排查与回归','diagnosing-bugs tdd code-review'),
 ('项目交接','to-spec to-tickets handoff')]
def now():return dt.datetime.now(TZ)
def today():return now().date().isoformat()
def read(name,default=None):
 try:return json.loads((STATE/name).read_text())
 except FileNotFoundError:return default
def save(name,obj):
 dest=STATE/name
 dest.parent.mkdir(parents=True,exist_ok=True)
 with tempfile.NamedTemporaryFile('w',dir=dest.parent,delete=False) as f:
  if isinstance(obj,str):f.write(obj)
  else:json.dump(obj,f,ensure_ascii=False,indent=1)
  f.flush();os.fsync(f.fileno())
 os.replace(f.name,dest)
@contextmanager
def lock(name='data'):
 STATE.mkdir(parents=True,exist_ok=True)
 with (STATE/(name+'.lock')).open('a') as fd:
  fcntl.flock(fd,fcntl.LOCK_EX)
  yield
def codex_registry():
 # Query from a neutral directory, never mix project skills into the global cache.
 root=Path('/private/tmp')
 exe=next((x for x in ['/Applications/ChatGPT.app/Contents/Resources/codex-cli/CodexCLI.app/Contents/MacOS/codex','/Applications/Codex.app/Contents/Resources/codex','/opt/homebrew/bin/codex','/usr/local/bin/codex',shutil.which('codex')] if x and os.access(x,os.X_OK)),None)
 if not exe:raise FileNotFoundError('codex')
 p=subprocess.Popen([exe,'app-server'],cwd=root,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,text=True)
 timer=threading.Timer(18,p.kill);timer.start()
 try:
  for i,m,a in [(1,'initialize',{'clientInfo':{'name':'command-center','version':'1'}}),(2,'skills/list',{'cwds':[str(root)],'forceReload':True})]:
   print(json.dumps(dict(id=i,method=m,params=a)),file=p.stdin,flush=True)
   for line in p.stdout:
    v=json.loads(line)
    if v.get('id')==i:break
   else:raise RuntimeError('Codex 不可用')
   if 'error' in v:raise RuntimeError('注册查询失败')
  group=v['result']['data'][0]
  if group.get('errors') or not group.get('skills'):raise RuntimeError('注册清单不完整')
  return group['skills']
 finally:
  timer.cancel();p.terminate()
  try:p.wait(timeout=1)
  except subprocess.TimeoutExpired:p.kill();p.wait()
def registry():
 try:return codex_registry()
 except (RuntimeError,KeyError,OSError,IndexError,ValueError):
  # A temporary CLI failure must not replace a verified registry with a partial scan.
  old=read('inventory.json',{})
  if old.get('rows') and not old.get('local_only'):raise
  skills=[]
  for root in SKILLS:
   for file in root.glob('*/SKILL.md'):
    if file.is_file():skills.append({'name':file.parent.name,'path':str(file),'enabled':True,'scope':'local_file'})
  return skills
def signature():
 h=hashlib.sha256()
 for f in [ROOT/'config.toml',*SKILLS,CACHE,*[p for s in SKILLS for p in s.glob('*/SKILL.md')],*CACHE.glob('*/*'),*CACHE.glob('*/*/*'),*CACHE.glob('*/*/*/skills/*/SKILL.md')]:
  try:h.update(str((f,f.stat().st_mtime_ns)).encode())
  except OSError:continue
 return h.hexdigest()
def describe(key,path,description):
 # Read bounded front matter only. Never import or execute installed skills.
 with path.open('rb') as f:head=f.read(8192).decode('utf-8','ignore').split('---\n',2)
 meta=head[1] if len(head)>1 else ''
 def field(name):
  match=re.search(r'(?m)^'+name+r':\s*([^\n]+)',meta)
  return match[1].strip().strip('"\'') if match else ''
 text=' '.join(str(description or field('description')).split())[:320]
 if re.search(r'(?i)authorization:|secret\s*[:=]|password|private key|api[_-]?key|gh[pousr]_|sk-[a-z0-9_-]{12,}|密码|私钥|验证码',text):
  text=''
 label=LABELS.get(key)
 manual=bool(re.search(r'(?m)^(?:disable-model-invocation:\s*true|allow_implicit_invocation:\s*false)',meta))
 if label:return label[0],label[1],text,manual
 title=field('display_name') or key.split(':')[-1]
 category='其他技能'
 for terms,cat,name in [
   ('invoice|发票|报销','办公','发票与报销'),('spreadsheet|excel|表格','办公','表格处理'),
   ('presentation|slides|演示文稿','办公','演示文稿'),('translat|翻译','办公','语言翻译'),
   ('transcri|会议纪要|转录','办公','语音转写'),('pdf','办公','PDF 处理'),
   ('image|illustrat|图像|插画','产品与界面','图像处理'),('design|设计','产品与界面','界面设计'),
   ('test|测试','工程交付','软件测试'),('debug|诊断','工程交付','故障诊断'),
   ('code review|代码审查','工程交付','代码审查'),('research|调研','需求与调研','资料调研')]:
  if re.search(terms,text.lower()):
   category=cat
   if not field('display_name'):title=name
   break
 if title==key.split(':')[-1] and re.search('[一-龥]',text):
  title=re.split('[，。！？；]',text)[0][:16] or title
 return category,title[:64],text,manual

def scan():
 rows={}; groups={}
 config=(ROOT/'config.toml').read_text() if (ROOT/'config.toml').is_file() else ''
 def insert(k,cat,title,status,source,kind='技能',manual=False,desc=''):
  rows[k]=dict(id=k,cat=cat,title=title,status=status,source=source,kind=kind,manual=manual,desc=desc)
 for s in registry():
  k=s['name'];f=Path(s['path'])
  if not VALID.fullmatch(k) or not f.is_file() or s.get('scope')=='repo':continue
  group=k.split(':')[0] if ':' in k else '本机'
  if s['enabled']:groups.setdefault(group,set()).add(k)
  cat,title,desc,manual=describe(k,f,s.get('description'))
  status='手动调用' if manual and s['enabled'] else '已注册' if s['enabled'] else '已停用'
  insert(k,cat,title,'本地文件' if s.get('scope')=='local_file' else status,group,manual=manual,desc=desc)
 # Extra desktop-only entries are marked separately, never inferred as callable.
 for market in CACHE.glob('*'):
  if not market.is_dir():continue
  for p in market.iterdir():
   if not p.is_dir() or not VALID.fullmatch(p.name) or not VALID.fullmatch(market.name):continue
   group=p.name
   if market.name=='openai-curated-remote':
    for f in sorted(p.glob('*/skills/*/SKILL.md')):
     k=group+':'+f.parent.name
     if k.endswith(':runtime'):k=group+':cloud-environment-runtime'
     if k in LABELS and k not in rows:insert(k,*LABELS[k],'待确认','桌面端')
   key=group+'@'+market.name
   section=re.search(r'(?ms)^\[plugins\."'+re.escape(key)+r'"\](.*?)(?=^\[|\Z)',config)
   enabled=section and re.search(r'(?m)^enabled\s*=\s*true\b',section[1])
   pk='plugin:'+group
   if pk in rows:
    rows[pk]['source']+=' · '+market.name
    if enabled:rows[pk]['status']='配置启用'
   else:insert(pk,'插件',PLUGINS.get(group,group),'配置启用' if enabled else '已停用' if section else '待确认',market.name,'插件')
 for k in set(TOOLS)|set(re.findall(r'(?m)^\[mcp_servers\.([\w-]+)\]',config)):
  if k=='dws-minutes' and not shutil.which('dws'):continue
  insert('tool:'+k,'工具',TOOLS.get(k,k),'待确认','按会话核实','工具')
 return rows
def refresh(force=False):
 with lock('inventory'):
  old=read('inventory.json',{})
  sig=signature()
  if not force and old.get('sig')==sig and 0<=time.time()-old.get('time',0)<1800:return old
  try:rows=scan()
  except Exception:
   if not old:return dict(rows={},since=today(),time=int(time.time()),stale=True)
   return dict(old,stale=True)
  previous=old.get('rows',{})
  for k,r in rows.items():
   before=previous.get(k,{})
   r['since']=before.get('since',today()) if before.get('status') not in ('已移除','已停用') else today()
   r['new']=before.get('new',False) if before and before.get('status') not in ('已移除','已停用') else bool(old)
  for k,r in previous.items():
   if k not in rows:rows[k]=dict(r,status='已移除',new=False)
  local_only=not any(r['kind']=='技能' and r['status'] in ('已注册','手动调用','已停用') for r in rows.values())
  obj=dict(rows=rows,since=old.get('since',today()),time=int(time.time()),sig=sig,stale=False,local_only=local_only)
  save('inventory.json',obj)
  return obj
def prefs():return read('preferences.json',{'stars':[],'rules':{}})
def resolve(rows,k):
 if k in rows:return k
 m=[i for i in rows if i.split(':')[-1].lower()==k.lower() and rows[i]['status'] not in ('已移除','已停用')]
 skills=[i for i in m if rows[i]['kind']=='技能']
 if len(skills)==1:return skills[0]
 if len(m)!=1:raise ValueError('请用完整标识')
 return m[0]
def change(action,ids,event=None):
 if not isinstance(ids,list) or not 1<=len(ids)<=16 or any(not isinstance(i,str) or not VALID.fullmatch(i) for i in ids):raise ValueError()
 with lock():
  rows=read('inventory.json')['rows']
  ids=list(dict.fromkeys(resolve(rows,x) for x in ids))
  if action not in ('unstar','reset') and any(rows[k]['status'] in ('已移除','已停用') for k in ids):raise ValueError()
  p=prefs()
  if action=='event' and event in EVENTS:
   name='usage/'+today()[:7]+'.json'
   data=read(name,{})
   day=data.setdefault(today(),{})
   for k in ids:
    counters=day.setdefault(k,{})
    counters[event]=counters.get(event,0)+1
   save(name,data);return
  if action in ('save','unstar'):
   if ids in p['stars']:p['stars'].remove(ids)
   if action=='save':p['stars'].insert(0,ids)
  elif action in ('prefer','mute','reset'):
   for k in ids:
    if action=='reset':p['rules'].pop(k,None)
    else:p['rules'][k]=action
  else:raise ValueError()
  save('preferences.json',p)
def stats(start,end):
 result={}
 month=start.replace(day=1)
 while month<end:
  for date,events in read('usage/'+month.isoformat()[:7]+'.json',{}).items():
   if start.isoformat()<=date<end.isoformat():
    for k,counts in events.items():result.setdefault(k,Counter()).update(counts)
  month=(month+dt.timedelta(days=32)).replace(day=1)
 return result
def health(inv,end=None):
 end=end or now().date()+dt.timedelta(days=1)
 start=end-dt.timedelta(days=30)
 counts=stats(start,end); idle=[];new=[];lost=[];dups={};observing=[]
 for k,r in inv['rows'].items():
  if r['since']>=end.isoformat():continue
  if r['status'] in ('已移除','已停用'):lost.append(k);continue
  if r['new'] and start.isoformat()<=r['since']<end.isoformat():new.append(k)
  if r['kind']!='技能' or r['status']=='待确认':continue
  dups.setdefault(k.split(':')[-1].lower(),[]).append(k)
  if r['since']>start.isoformat() or inv['stale'] or (end-dt.date.fromisoformat(r['since'])).days<=30 and end>now().date():observing.append(k)
  elif not counts.get(k,{}).get('used'):idle.append(k)
 return dict(counts=counts,idle=idle,new=new,lost=lost,observing=len(observing),duplicates=[v for v in dups.values() if len(v)>1],start=max(start.isoformat(),inv['since']),end=(end-dt.timedelta(days=1)).isoformat())
def report(inv,end=None):
 end=end or now().date()+dt.timedelta(days=1)
 start=(end-dt.timedelta(days=1)).replace(day=1)
 h=health(inv,end)
 top=stats(start,end)
 lines=['# 命令助手月度体检','',f"统计期 {max(start.isoformat(),inv['since'])} 至 {h['end']}。仅覆盖助手可确认的事件，未见记录不等于未使用。",'','| 能力 | 推荐 | 采纳 | 拒绝 | 成功 | 失败 |','|---|---|---|---|---|---|']
 for k,c in sorted(top.items(),key=lambda x:-x[1]['used']):
  lines.append('| '+' | '.join([k]+[str(c[e]) for e in EVENTS])+' |')
 if not top:lines.append('\n本期暂无已记录事件。')
 lines+=['','## 近 30 天',f"观察不足或目录过期 {h['observing']} 项。"]
 for key,label in [('idle','满 30 天未见调用'),('new','新增'),('lost','已停用或移除'),('duplicates','同名待核实')]:
  lines+=['',label+'　'+('、'.join(' / '.join(v) if isinstance(v,list) else v for v in h[key]) or '暂无')]
 lines+=['','## 流程建议']
 if h['lost']:lines+=['检查收藏中的失效步骤并替换。']
 if h['idle']:lines+=['优先复核低频能力是否与现有流程重叠，不自动卸载。']
 hot=[k for k in top if top[k]['used']>=2]
 lines+=['建议收藏常用步骤 '+'、'.join(hot[:4]) if hot else '积累更多成功记录后，再评估常用组合。']
 return '\n'.join(lines)+'\n'
def monthly(inv):
 with lock('monthly'):
  if inv.get('stale'):return '清单过期，刷新后重试'
  when=now();end=dt.date.fromisoformat(inv['since']).replace(day=1);status='未到首个结算日'
  while True:
   end=(end+dt.timedelta(days=32)).replace(day=1)
   if end>when.date() or (end==when.date() and when.hour<9):break
   name='reports/'+(end-dt.timedelta(days=1)).isoformat()[:7]+'.md'
   if not (STATE/name).exists():save(name,report(inv,end))
   status=str(STATE/name)
  return status
OPTIONS={
 'mode':('smart','light','deep'),
 'local7B':('ask','allow','deny'),
 'sensitivity':('balanced','quiet','active'),
 'shortcut':('option','shift','control','off'),
 'delay':('600','400','900','1200'),
 'limit':('3','2','1'),
 'theme':('system','light','dark'),
 'glass':('on','off'),
 'reduce':('off','on'),
 'notify':('off','on'),
 'keepOpen':('off','on'),
}
def settings():
 raw=read('recommendation.json',{})
 return {key:raw.get(key) if raw.get(key) in opts else opts[0] for key,opts in OPTIONS.items()}
def migrate(upgrade):
 with lock():
  old=read('recommendation.json',{})
  values=settings()
  if not upgrade and not old:values['local7B']='allow'
  save('recommendation.json',{**old,**values})
def recommendation():return settings()['mode']
def set_option(ids):
 if not isinstance(ids,list) or len(ids)!=2:raise ValueError()
 key,value=ids
 if not isinstance(key,str) or value not in OPTIONS.get(key,()):raise ValueError()
 with lock():
  raw=read('recommendation.json',{})
  raw[key]=value
  save('recommendation.json',raw)
def set_mode(ids):
 if not isinstance(ids,list) or len(ids)!=1:raise ValueError()
 set_option(['mode',ids[0]])
def snapshot(inv):
 h=health(inv);rows=inv['rows'];flows=[]
 for title,steps in read('workflows.json',FLOWS):
  try:ids=[resolve(rows,k) for k in steps.split()]
  except ValueError:continue
  if all(rows[k]['status'] not in ('已停用','已移除') for k in ids):flows.append([title,ids])
 return dict(settings=settings(),mode=recommendation(),rows=rows,health=h,flows=flows,prefs=prefs(),stale=inv['stale'],since=inv['since'],updated=inv['time'],reports=sorted(f.stem for f in (STATE/'reports').glob('????-??.md')))

class Handler(http.server.BaseHTTPRequestHandler):
 def log_message(self,*a):pass
 def send(self,b,typ='application/json',code=200):
  self.send_response(code)
  for k,v in {'Content-Type':typ+'; charset=utf-8','Cache-Control':'no-store','Content-Length':str(len(b)),'Content-Security-Policy':"default-src 'self'; base-uri 'none'; object-src 'none'; frame-ancestors 'none'; form-action 'none'",'X-Frame-Options':'DENY','Referrer-Policy':'no-referrer','X-Content-Type-Options':'nosniff'}.items():self.send_header(k,v)
  self.end_headers();self.wfile.write(b)
 def allowed(self):
  return self.headers.get('Host')==self.server.addr and self.headers.get('Origin','http://'+self.server.addr)=='http://'+self.server.addr and self.headers.get('Sec-Fetch-Site','none') in ['none','same-origin']
 def do_GET(self):
  if not self.allowed() and not (self.path=='/' and self.headers.get('Host')==self.server.addr and self.headers.get('Sec-Fetch-Mode')=='navigate' and self.headers.get('Sec-Fetch-Dest')=='document'):return self.send(b'{}',code=403)
  if self.path=='/ping':return self.send(b'{"app":"command-assistant"}')
  if self.path not in ['/','/main.js','/style.css']:return self.send(b'{}',code=404)
  name,typ={'/':('index.html','text/html'),'/main.js':('main.js','text/javascript'),'/style.css':('style.css','text/css')}[self.path]
  b=(ASSETS/name).read_bytes()
  if self.path=='/':
   key=secrets.token_urlsafe()
   self.server.keys={k:t for k,t in self.server.keys.items() if t>time.time()}
   self.server.keys[key]=time.time()+1800
   b=b.replace(b'__LOCAL_KEY__',key.encode())
  self.send(b,typ)
 def do_POST(self):
  srv=self.server
  if (not self.allowed() or self.path!='/api' or self.headers.get('Origin')!='http://'+srv.addr
      or srv.keys.get(self.headers.get('X-Local',''),0)<time.time() or self.headers.get('Content-Type')!='application/json'):
   return self.send(b'{}',code=403)
  try:
   length=int(self.headers['Content-Length'])
   if not 0<length<=5000:raise ValueError()
   d=json.loads(self.rfile.read(length));op=d['action']
   if op not in ('read','refresh','save','unstar','mute','prefer','reset','report','mode','setting'):raise ValueError()
   srv.last=time.monotonic()
   if op=='report':
    if not re.fullmatch(r'\d{4}-\d{2}',d['month']):raise ValueError()
    response={'text':(STATE/'reports'/(d['month']+'.md')).read_text()}
   else:
    if op in ('read','refresh'):
     inv=refresh(op=='refresh');monthly(inv);srv.stale=inv['stale']
    else:
     if op=='mode':set_mode(d['ids'])
     elif op=='setting':set_option(d['ids'])
     else:change(op,d['ids'])
     inv=read('inventory.json')
     if srv.stale:inv['stale']=True
    response=snapshot(inv)
   self.send(json.dumps(response,ensure_ascii=False).encode())
  except Exception:self.send(b'{}',code=400)
def serve():
 with http.server.ThreadingHTTPServer(('127.0.0.1',0),Handler) as srv:
  srv.timeout=2;srv.keys={};srv.last=time.monotonic();srv.stale=False
  srv.addr='127.0.0.1:'+str(srv.server_port)
  save('skiiil-web-v4.json',dict(url='http://'+srv.addr+'/',pid=os.getpid()))
  while time.monotonic()-srv.last<1200:srv.handle_request()
def running():
 info=read('skiiil-web-v4.json',{});url=info.get('url','')
 if not re.fullmatch('http://127[.]0[.]0[.]1:[0-9]{1,5}/',url):return
 try:
  with urllib.request.build_opener(urllib.request.ProxyHandler({})).open(url+'ping',timeout=0.5) as res:
   if res.read(100)==b'{"app":"command-assistant"}':return url
 except Exception:pass
def start():
 url=running()
 if url:return url
 with lock('start'):
  url=running()
  if url:return url
  p=subprocess.Popen([sys.executable,'-I',str(Path(__file__).resolve()),'serve'],cwd=BASE,
   stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,start_new_session=True)
  for _ in range(60):
   time.sleep(.1);url=running()
   if url:return url
   if p.poll() is not None:break
  raise RuntimeError('本机页面服务未启动')
def main(args):
 cmd,*ids=args or ['list']
 if cmd=='migrate' and ids in (['upgrade'],['new']):return migrate(ids==['upgrade'])
 if cmd=='setting':return set_option(ids)
 if cmd=='sync':
  inv=refresh(True)
  if inv['stale'] or inv['local_only']:raise RuntimeError('目录待核实')
  return
 if cmd=='native':
  inv=read('inventory.json')
  if not inv:return
  data=snapshot(inv)
  flows=[]
  for name,steps in read('workflows.json',FLOWS):
   keys=[]
   for k in steps.split():
    try:keys.append(resolve(inv['rows'],k))
    except ValueError:keys.append(k)
   if keys:flows.append([name,keys])
  flows.extend(['收藏组合',keys] for keys in prefs()['stars'] if len(keys)>1 and all(keys!=x[1] for x in flows))
  data['flows']=flows
  print(json.dumps(data,ensure_ascii=False));return
 if cmd=='open':
  app=HOME/'Applications/skiiil.app'
  if (app/'Contents/MacOS/skiiil').is_file():
   subprocess.run(['/usr/bin/open',str(app),'--args','--library'],check=True);return
 if cmd=='serve':return serve()
 if cmd in ('open','start'):
  url=start()
  if cmd=='open':subprocess.run(['/usr/bin/open',url],check=False)
  print(url);return
 if cmd in ('save','unstar','prefer','mute','reset','event'):
  event=ids.pop(0) if cmd=='event' else None
  change(cmd,ids,event);print('已记录');return
 if cmd=='list':
  inv=read('inventory.json') or refresh()
  if signature()!=inv['sig'] or time.time()-inv['time']>1800:print('快照需刷新，优先核实会话实际可用项')
  print('偏好与收藏',json.dumps(prefs(),ensure_ascii=False))
  print('近期使用',json.dumps(health(inv)['counts']))
  for r in inv['rows'].values():
   if r['status'] not in ('已移除','已停用'):print(r['id'],r['title'],r['status'])
  return
 if cmd=='health':
  inv=read('inventory.json')
  if not inv:raise RuntimeError('缺少清单')
  if signature()!=inv['sig'] or time.time()-inv['time']>1800:inv['stale']=True
 else:inv=refresh(cmd=='refresh')
 if cmd=='monthly':
  if inv['stale']:raise RuntimeError('清单过期')
  print(monthly(inv))
 elif cmd=='health':
  if inv['stale']:print('清单过期，状态仅供参考')
  print(report(inv))
 elif cmd=='refresh':
  print('清单过期，旧数据仅供参考' if inv['stale'] else '已刷新',dict(Counter(r['status'] for r in inv['rows'].values())))
 else:raise ValueError()
if __name__=='__main__':
 try:main(sys.argv[1:])
 except Exception as e:
  print('命令未完成，检查本地权限、目录状态或能力标识。',type(e).__name__,file=sys.stderr)
  sys.exit(1)
