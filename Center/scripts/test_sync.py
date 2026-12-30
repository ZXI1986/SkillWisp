import json
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch
import assistant as ca
import deep


class SyncTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.path = Path(temp.name)
        self.skill = self.path/'skills'/'sample'/'SKILL.md'
        self.skill.parent.mkdir(parents=True)
        self.skill.write_text('---\nname: sample\ndescription: 发票核对\n---\nDo not run this body')
        self.entries = [dict(path=str(self.skill), name='sample', enabled=True)]
        for obj,name,value in [(ca,'ROOT',self.path),(ca,'CACHE',self.path/'plugins'),
                               (ca,'SKILLS',[self.path/'skills']),(ca,'registry',lambda:self.entries),
                               (ca,'STATE',self.path),(deep,'STATE',self.path)]:
            ctx=patch.object(obj,name,value)
            ctx.start()
            self.addCleanup(ctx.stop)

    def test_metadata(self):
        row=ca.refresh(True)['rows']['sample']
        self.assertEqual(row['title'],'发票与报销')
        self.assertNotIn('body',row['desc'])
        with patch.dict(ca.LABELS,{'sample':['自选','我的技能']}):
            self.assertEqual(ca.refresh(True)['rows']['sample']['title'],'我的技能')

    def test_incremental(self):
        ca.refresh(True)
        with patch.object(deep,'encode',side_effect=lambda words,timeout:[[1,0] for x in words]) as encode:
            deep.index('local',True)
            encode.reset_mock()
            deep.index('local',True)
            encode.assert_not_called()
            self.entries[0]['description']='发票查重'
            ca.refresh(True)
            deep.index('local',True)
            self.assertEqual(encode.call_args.args[0],['发票查重'])
            self.entries[0]['enabled']=False
            ca.refresh(True)
            self.assertNotIn('sample',deep.samples())
            self.assertFalse(any(k=='sample' for k,v in deep.index('local',False)))
            self.entries.clear()
            self.assertEqual(ca.refresh(True)['rows']['sample']['status'],'已移除')

    def test_sensitive(self):
        self.entries[0]['description']='password=example'
        row=ca.refresh(True)['rows']['sample']
        self.assertEqual(row['desc'],'')

    def test_failure(self):
        original=ca.refresh(True)
        with patch.object(ca,'registry',side_effect=RuntimeError):
            self.assertTrue(ca.refresh(True)['stale'])
        self.assertEqual(json.loads((self.path/'inventory.json').read_text()),original)

if __name__=='__main__':unittest.main()
