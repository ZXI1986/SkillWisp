'use strict';
const $=id=>document.getElementById(id), el=(tag,txt='',cls='')=>{const v=document.createElement(tag);v.className=cls;v.textContent=txt;return v}
const paths={
 home:'M3 10 12 3 21 10V21H15V14H9V21H3Z',
 star:'M12 2 15 9 22 10 17 15 18 22 12 18 6 22 7 15 2 10 9 9Z',
 grid:'M3 3H10V10H3ZM14 3H21V10H14ZM3 14H10V21H3ZM14 14H21V21H14Z',
 flow:'M3 3H10V10H3ZM14 14H21V21H14ZM10 6H18V10M6 10V18H14',
 search:'M17 10A7 7 0 1 1 3 10A7 7 0 1 1 17 10M15 15L21 21',
 copy:'M9 8H21V21H9ZM5 16H3V3H15V5',
 moon:'M20 15A9 9 0 0 1 9 3A9 9 0 1 0 20 15Z',
 chart:'M4 21V12M12 21V3M20 21V8',
 refresh:'M20 4V10H14M4 20V14H10M20 10A8 8 0 0 0 5 8M4 14A8 8 0 0 0 19 16',
 book:'M4 4Q8 2 12 5Q16 2 20 4V19Q16 17 12 20Q8 17 4 19ZM12 5V20',
 settings:'M3 7H9M15 7H21M3 17H13M19 17H21M9 4H15V10H9ZM13 14H19V20H13Z',
 code:'M8 6 2 12 8 18M16 6 22 12 16 18M14 3 10 21',
 folder:'M3 5H10L12 8H21V20H3Z',
 file:'M5 3H14L19 8V21H5ZM14 3V8H19M9 12H15M9 16H15',
 chat:'M3 4H21V17H10L5 21V17H3ZM8 9H16M8 13H12',
 health:'M2 12H7L10 4 14 20 17 12H22',
 add:'M4 12H20M12 4V20'
}
function icon(name){
 const svg=document.createElementNS('http://www.w3.org/2000/svg','svg')
 for(const [k,v] of Object.entries({width:18,height:18,viewBox:'0 0 24 24',stroke:'currentColor','stroke-width':1.8,'stroke-linejoin':'round','stroke-linecap':'round',fill:'none','aria-hidden':true}))svg.setAttribute(k,v)
 const path=document.createElementNS(svg.namespaceURI,'path');path.setAttribute('d',paths[name]||paths.folder);svg.append(path);return svg
}
function btn(text,fn,ico,cls=''){let b=el('button',text,cls);b.type='button';b.onclick=fn;if(ico)b.prepend(icon(ico));return b}
let data,rows,all,tab='总览',delay
const root=$('content'),q=$('search'),pop=$('pop')
function toast(msg){const b=$('toast');b.textContent=msg;b.hidden=false;clearTimeout(delay);delay=setTimeout(()=>b.hidden=true,2300)}
async function api(action='read',ids=[],month){
 try{
  let r=await fetch('/api',{method:'POST',headers:{'Content-Type':'application/json','X-Local':document.querySelector('meta[name=local]').content},body:JSON.stringify({action,ids,month})})
  if(!r.ok)throw Error(r.status===403?'页面已过期，请重新载入。':'操作未完成，请刷新后重试。')
  const res=await r.json()
  if(action==='report'){modal(month+' 月度体检',el('pre',res.text));return}
  data=res;rows=data.rows;all=Object.values(rows).filter(r=>r.status!=='已移除')
  $('alert').textContent=data.stale?'清单刷新受限，正在显示历史快照。请点刷新重试。':''
  render()
  if(!['read','refresh'].includes(action))toast('偏好已保存到本机')
 }catch(e){if(pop.open)pop.close();$('alert').textContent=e instanceof TypeError?'连接已结束，请从 SkillWisp 菜单重新打开。':e.message}
}
function go(t){category='';tab=t;q.value='';render();window.scrollTo(0,0)}
function modal(title,...nodes){$('detail').textContent=title;$('info').replaceChildren(...nodes);if(!pop.open)pop.showModal()}
const title=k=>rows[k]?.title||k, fixed=k=>rows[k]?.id||k
function mention(id){
 if(rows[id]?.kind!=='技能')return fixed(id)
 const tail=id.split(':').pop()
 const same=Object.keys(rows).filter(k=>rows[k].kind==='技能'&&!invalid(k)&&k.split(':').pop().toLowerCase()===tail.toLowerCase())
 return '$'+(same.length>1?id:tail)
}
function promptFor(ids){
 const names=ids.map(mention).join(' ')
 return names+(ids.length>1?' 按顺序从第一步开始，后续等我确认。 ':' ')
}
async function copy(ids){
 const text=promptFor(ids)
 try{await navigator.clipboard.writeText(text);if(pop.open)pop.close();toast('提示词已复制，粘贴后补充任务即可')}
 catch{let area=el('textarea');area.readOnly=true;area.value=text;modal('复制提示词',area,el('p','已选中文字，请按 ⌘ C 复制。'));area.select()}
}
function star(ids){
 const on=data.prefs.stars.some(a=>JSON.stringify(a)===JSON.stringify(ids))
 const b=btn('',()=>api(on?'unstar':'save',ids),'star',on?'fav':'')
 b.title=(on?'取消收藏':'收藏')+' · '+title(ids[0]);b.setAttribute('aria-label',b.title);b.setAttribute('aria-pressed',on);return b
}
function details(ids,name){
 let lines=[]
 for(const id of ids){
  let r=rows[id],n=data.health.counts[id]||{}
  lines.push(el('strong',title(id)),el('code',mention(id)),el('p',r?[r.cat,r.source,r.status].join(' · '):'暂不可用'))
  if(r?.desc)lines.push(el('p',r.desc))
  lines.push(el('p','近 30 天　推荐 '+(n.suggest||0)+'　采纳 '+(n.accept||0)+'　拒绝 '+(n.decline||0)+'　成功 '+(n.used||0)+'　失败 '+(n.failed||0)))
  let box=el('div','','row')
  for(let [op,t] of [['prefer','优先推荐'],['mute','不再推荐'],['reset','恢复默认']]){
   if(op!=='reset'&&invalid(id))continue
   const on=(data.prefs.rules[id]||'reset')===op
   box.append(btn(t,()=>{pop.close();api(op,[id])},null,on?'fav':''))
  }
  lines.push(box,el('hr'))
 }
 if(!ids.some(invalid))lines.push(btn('复制提示词',()=>copy(ids),'copy','primary'))
 modal(name,...lines)
}
function invalid(k){return !rows[k]||['已停用','已移除'].includes(rows[k].status)}
const categories={'产品与界面':['grid',0],'办公':['file',1],'需求与调研':['chat',3],'个人协作':['flow',2],'钉钉':['chat',1],'工程交付':['code',4],'系统':['settings',0],'工具':['code',2],'插件':['grid',3],'复盘与写作':['book',4]}
function card(ids,name){
 const combo=ids.length>1,r=rows[ids[0]],a=el('article','',combo?'flow':''),top=el('div','','row')
 const [ic,i]=combo?['flow',0]:categories[r?.cat]||['folder',1],badge=el('span','','glyph g'+i)
 badge.append(icon(ic))
 const open=btn(name,()=>details(ids,name),null,'jump');open.prepend(badge)
 top.append(open,star(ids));a.append(top)
 a.append(combo?el('div',ids.map(title).join(' → '),'path'):el('code',mention(ids[0])))
 const bottom=el('div','','tools'),flag=data.prefs.rules[ids[0]]
 let mode=combo?ids.length+' 个步骤':(r?.cat||'')+' · '+(flag==='prefer'?'优先':flag==='mute'?'已静音':r?.status||'待确认')
 if(ids.some(invalid))mode='包含失效项'
 else if(combo&&ids.some(k=>rows[k].status==='待确认'))mode+=' · 核实连接'
 bottom.append(el('span',mode,'status'))
 if(!ids.some(invalid)){const b=btn('',()=>copy(ids),'copy');b.title='复制提示词';b.setAttribute('aria-label','复制 '+name+' 的提示词');bottom.append(b)}
 a.append(bottom);return a
}
function cards(list,empty='暂无匹配项，试试其他关键词。'){
 if(!list.length){root.append(el('p',empty,'empty'));return}
 let g=el('div','','grid')
 for(const i of list)g.append(Array.isArray(i)?card(i[1],i[0]):card([i.id],i.title))
 root.append(g)
}
function heading(text,to){
 const n=el('div','','tops');n.append(el('h2',text))
 if(to)n.append(btn('查看全部',()=>go(to),null,'more'));root.append(n)
}
const aliases={'spreadsheets:Spreadsheets':'毛利 收入 营业 成本 销售 数据 报表 xlsx 表格','dingtalk-minutes':'会议纪要 会议记录 语音 摘要 行动项','mattpocock-skills:grill-me':'想法 梳理需求 需求梳理 追问 访谈','presentations:Presentations':'汇报 演示 幻灯片 pptx','mattpocock-skills:diagnosing-bugs':'报错 排查 修复 缺陷 bug','documents:documents':'报告 docx 写文档'}
let category=''
function render(){
 if(!data)return
 const h=data.health,stars=data.prefs.stars,keyword=q.value.trim().toLowerCase(),skills=all.filter(r=>r.kind==='技能')
 const name=keyword?'搜索结果':tab,nav=$('nav');$('categories').replaceChildren()
 nav.replaceChildren();root.replaceChildren()
 $('title').textContent=name;$('time').textContent='更新于 '+new Date(data.updated*1000).toLocaleString('zh-CN',{month:'short',day:'numeric',hour:'2-digit',minute:'2-digit'})
 function item(t,ic,n){let b=btn(t,()=>go(t),ic,name===t?'on':'');if(n!=null)b.append(el('span',n));nav.append(b)}
 item('总览','home');item('我的收藏','star',stars.length);item('工作流','flow')
 nav.append(el('small','目录'));item('全部技能','grid',skills.length);item('工具与插件','code');item('最近新增','add')
 nav.append(el('small','管理'));item('使用统计','chart');item('技能体检','health');item('偏好设置','settings')
 if(['全部技能','工具与插件'].includes(name)){
  const c=el('select');c.setAttribute('aria-label','选择分类')
  for(const k of ['',...new Set((name==='全部技能'?skills:all.filter(r=>r.kind!=='技能')).map(r=>r.cat))])c.add(new Option(k||'所有分类',k))
  c.value=category;c.onchange=()=>{category=c.value;render()};$('categories').append(c)
 }
 const combos=stars.map(ids=>data.flows.find(f=>JSON.stringify(f[1])===JSON.stringify(ids))||[ids.map(title).join(' + '),ids])
 if(keyword){
  const match=s=>keyword.split(/\s+/).every(w=>s.toLowerCase().includes(w))
  const found=all.filter(x=>match([x.title,x.cat,x.id,x.desc,x.source,x.status,aliases[x.id]||''].join(' ')))
  let flows=data.flows.filter(([t,ids])=>match(t+' '+ids.map(title).join(' ')))
  heading(found.length+' 项能力 · '+flows.length+' 个流程');cards([...flows,...found]);return
 }
 if(name==='总览'){
  $('title').textContent='命令中心'
  const order=['grill-me','spreadsheets:Spreadsheets','impeccable','prototype','presentations:Presentations','documents:documents']
  if(combos.length){heading('我的收藏','我的收藏');cards(combos.slice(0,3))}
  function rank(r){let i=order.findIndex(x=>r.id===x||r.id.endsWith(':'+x));return (data.prefs.rules[r.id]==='prefer'?100:0)+(h.counts[r.id]?.used||0)*12+(i<0?0:10-i)}
  heading('常用技能','全部技能');cards(skills.filter(x=>!invalid(x.id)&&x.status!=='待确认'&&data.prefs.rules[x.id]!=='mute').sort((a,b)=>rank(b)-rank(a)).slice(0,6))
  if(data.flows.length){heading('工作流','工作流');cards(data.flows.filter(f=>!f[1].some(k=>data.prefs.rules[k]==='mute')).slice(0,3),'暂无可推荐的工作流。')}
 }else if(name==='我的收藏')cards(combos,'点击技能或工作流右上角的星标，在这里快速找到它。')
 else if(name==='工作流'){heading('常用组合');cards(data.flows);const saved=combos.filter(i=>i[1].length>1);if(saved.length){heading('已收藏的组合');cards(saved)}}
 else if(name==='最近新增'){heading('最近 30 天');cards(h.new.map(k=>rows[k]),'从 '+data.since+' 建立基线后，暂未发现新能力。')}
 else if(name==='使用统计'||name==='技能体检'){
  root.append(el('p',h.start+' 至 '+h.end+' · 仅统计助手确认的事件。未见记录不代表未使用。'))
  if(name==='使用统计'){
   const pairs=Object.entries(h.counts).sort((a,b)=>(b[1].used||0)-(a[1].used||0))
   if(!pairs.length)root.append(el('div','尚无记录。推荐、采纳和调用结果会分别统计。','empty'))
   for(const [k,c] of pairs){let l=el('div','','entry');l.append(el('strong',title(k)));for(let [key,label] of Object.entries({suggest:'推荐',accept:'采纳',decline:'拒绝',used:'成功',failed:'失败'}))l.append(el('span',label+' '+(c[key]||0)));root.append(l)}
  }else{
   heading('月度报告')
   if(!data.reports.length)root.append(el('p','首份月报在次月结算。'))
   for(const m of data.reports)root.append(btn(m+' 月度体检',()=>api('report',[],m),'file'))
   heading('近 30 天未见调用');root.append(el('p',h.observing+' 项仍在观察或待核实。'));cards(h.idle.map(k=>rows[k]),'暂无满 30 天且未见调用的技能。')
   heading('重复与失效');root.append(el('p',[...h.duplicates.map(a=>a.join(' / ')),...h.lost].join('、')||'暂无同名或已失效能力。'))
  }
 }else if(name==='偏好设置'){
  root.append(el('p','点开任意技能或工具的名称可设置优先、静音或恢复默认。只影响主动推荐。'))
  for(let [id,r] of Object.entries(data.prefs.rules)){let l=el('div','','entry');l.append(el('strong',title(id)),el('span',r==='prefer'?'优先推荐':'已静音'),btn('恢复默认',()=>api('reset',[id])));root.append(l)}
  heading('发送前推荐')
  const modes=[
   ['light','轻量','只用本地规则。适合省电或暂时停用模型。'],
   ['smart','智能','本地语义匹配。优先使用已配置的 Qwen3 向量模型，不可用时使用系统句向量。'],
   ['deep','深度','复杂任务额外交给本机 Ollama 的 Qwen 7B 判断，可能需要几秒。']
  ]
  for(const [key,label,desc] of modes){
   const active=key===data.mode,line=el('div','','entry')
   const choose=btn(active?'使用中':'切换',()=>{
    if(key!=='deep')return api('mode',[key])
    modal('开启深度模式',el('p','允许将当前输入的部分文本和技能名称交给这台 Mac 上的 Ollama 分析。不会读取聊天记录或自动执行。'),btn('允许本机分析',()=>{pop.close();api('mode',[key])},null,'primary'))
   },null,active?'fav':'')
   choose.disabled=active;choose.setAttribute('aria-label',label+'模式')
   const copy=el('div');copy.style.flex='1 1 200px'
   copy.append(el('strong',label),el('p',desc))
   line.append(copy,choose);root.append(line)
  }
  function setting(key,name,options){
   const line=el('label','','entry'),select=el('select')
   select.setAttribute('aria-label',name)
   for(const [value,text] of options)select.add(new Option(text,value,false,data.settings[key]===value))
   select.onchange=()=>api('setting',[key,select.value])
   line.append(el('strong',name),select);root.append(line)
  }
  if(data.mode==='smart'){
   setting('local7B','智能模式下的本机 7B 复核',[['ask','首次需要时提醒'],['allow','允许按需复核'],['deny','关闭']])
   root.append(el('p','开启后，疑难任务的部分文本和候选技能名可交给本机 Ollama 复核。模型不可用时自动降级。'))
  }
  heading('悬浮提示')
  setting('sensitivity','自动推荐灵敏度',[['quiet','安静'],['balanced','平衡'],['active','积极']])
  setting('shortcut','快速搜索',[['option','⌥ Space'],['shift','⇧ ⌥ Space'],['control','⌃ ⌥ Space'],['off','关闭快捷键']])
  root.append(el('p','仅在 Codex 前台生效。冲突时请查看菜单栏状态并更换快捷键。选中文字后点胶囊可单独分析选区。'))
  root.append(el('p','从菜单栏为当前输入框选择项目，或清除工作流进度。采纳只会把提示加入草稿。'))
  heading('数据范围');root.append(el('p','收藏和偏好仅保存在本机。当前会话的工具授权与连接状态优先于目录。复制只生成提示词，不会启动任务。'))
 }else{
  root.append(el('p','点击名称查看详情与偏好。标有“待确认”的能力需在当前对话核实。'))
  cards((name==='全部技能'?skills:all.filter(r=>r.kind!=='技能')).filter(r=>!category||category===r.cat))
 }
}
$('magnify').prepend(icon('search'));$('theme').append(icon('moon'));$('sync').prepend(icon('refresh'))
$('theme').onclick=()=>{let t=document.documentElement.dataset.theme=document.documentElement.dataset.theme==='dark'?'light':'dark';try{localStorage.setItem('theme',t)}catch{}}
document.documentElement.dataset.theme=matchMedia('(prefers-color-scheme: dark)').matches?'dark':'light'
try{document.documentElement.dataset.theme=localStorage.getItem('theme')||document.documentElement.dataset.theme}catch{}
q.oninput=()=>{render();window.scrollTo(0,0)}
document.addEventListener('keydown',e=>{if(pop.open)return;if((e.metaKey||e.ctrlKey)&&e.key.toLowerCase()==='k'){e.preventDefault();q.focus();q.select()}if(e.key==='Escape'&&q.value)go(tab)})
$('sync').onclick=async e=>{const b=e.currentTarget;b.disabled=true;b.textContent='刷新中';await api('refresh');b.replaceChildren(icon('refresh'),'刷新');b.disabled=false}
api()
