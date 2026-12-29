import tempfile,unittest,datetime as dt
from pathlib import Path
from unittest.mock import patch
import assistant as ca

class Verify(unittest.TestCase):
 def setUp(self):
  self.t=tempfile.TemporaryDirectory()
  self.addCleanup(self.t.cleanup)
  self.root=Path(self.t.name)
  self.files=[]
  self.date=dt.datetime(2026,12,28,8,tzinfo=ca.TZ)
  for key,v in dict(STATE=self.root/'state',CACHE=self.root/'plugins',ROOT=self.root,SKILLS=[self.root/'skills'],registry=lambda:self.files,now=lambda:self.date).items():
   p=patch.object(ca,key,v);p.start();self.addCleanup(p.stop)
  (self.root/'config.toml').write_text('')
  self.add('spreadsheets:Spreadsheets')
  self.add('grill-me')
  self.inv=ca.refresh(True)
 def add(self,k):
  p=self.root/'skills'/k/'SKILL.md'
  p.parent.mkdir(parents=True)
  p.write_text('---\nname: test\n---\n')
  self.files.append(dict(name=k,path=str(p),enabled=True))
 def test_changes(self):
  self.add('dummy')
  inv=ca.refresh()
  self.assertIn('dummy',ca.health(inv)['new'])
  ca.change('save',['dummy','grill-me'])
  self.files[-1]['enabled']=False
  self.assertEqual(ca.refresh(True)['rows']['dummy']['status'],'已停用')
  self.files.pop()
  self.assertIn('dummy',ca.health(ca.refresh(True))['lost'])
  self.assertEqual(ca.prefs()['stars'],[['dummy','grill-me']])
  with self.assertRaises(ValueError):ca.change('save',['dummy'])
  ca.change('unstar',['dummy','grill-me'])
  self.assertEqual(ca.prefs()['stars'],[])
 def test_aggregates(self):
  for event in ca.EVENTS:ca.change('event',['grill-me'],event)
  self.assertEqual(ca.health(self.inv)['counts']['grill-me'],dict.fromkeys(ca.EVENTS,1))
  self.assertEqual(ca.health(self.inv)['idle'],[])
  self.date+=dt.timedelta(days=31)
  self.assertIn('grill-me',ca.health(self.inv)['idle'])
  self.assertEqual(ca.health(self.inv)['counts'],{})
 def test_months(self):
  ca.change('event',['grill-me'],'suggest')
  self.date=dt.datetime(2027,1,1,8,tzinfo=ca.TZ)
  self.assertIn('未到',ca.monthly(self.inv))
  self.date+=dt.timedelta(hours=1)
  p=Path(ca.monthly(self.inv));original=p.stat().st_mtime_ns
  self.assertIn('grill-me | 1 | 0 | 0 | 0 | 0',p.read_text())
  self.date=dt.datetime(2027,3,1,12,tzinfo=ca.TZ)
  ca.monthly(self.inv)
  self.assertEqual(original,p.stat().st_mtime_ns)
  self.assertEqual(len(list(p.parent.glob('*.md'))),3)
 def test_rules(self):
  for a in ('mute','prefer','reset'):
   ca.change(a,['Spreadsheets'])
   self.assertEqual(ca.prefs()['rules'].get('spreadsheets:Spreadsheets','reset'),a)
  for x in ('/tmp/file','客户金额','not-an-id','x y'):
   with self.assertRaises(ValueError):ca.change('save',[x])
 def test_stale(self):
  with patch.object(ca,'registry',side_effect=RuntimeError()):
   failed=ca.refresh(True)
   self.assertTrue(failed['stale'])
   self.assertIn('过期',ca.monthly(failed))
class Offline(unittest.TestCase):
 def test_folder_refresh(self):
  with tempfile.TemporaryDirectory() as d:
   root=Path(d)
   folder=root/'.agents/skills'
   with patch.multiple(ca,ROOT=root/'.codex',STATE=root/'state',CACHE=root/'cache',SKILLS=[root/'.codex/skills',folder]),patch.object(ca,'codex_registry',side_effect=FileNotFoundError()):
    self.assertTrue(ca.refresh(True)['local_only'])
    f=folder/'demo'/'SKILL.md'
    f.parent.mkdir(parents=True)
    f.write_text('---\nname: demo\n---\n')
    self.assertEqual(ca.refresh(True)['rows']['demo']['status'],'本地文件')
    f.unlink()
    self.assertEqual(ca.refresh(True)['rows']['demo']['status'],'已移除')
 def test_transient_failure(self):
  with tempfile.TemporaryDirectory() as d,patch.object(ca,'STATE',Path(d)),patch.object(ca,'codex_registry',side_effect=FileNotFoundError()):
   ca.save('inventory.json',{'rows':{'demo':{}}})
   self.assertTrue(ca.refresh(True)['stale'])
if __name__=='__main__':unittest.main()
