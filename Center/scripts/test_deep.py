import unittest
from unittest.mock import patch
import deep
import assistant
import tempfile
from pathlib import Path


class LocalOnly(unittest.TestCase):
    def test_no_draft_sent_without_local_weights(self):
        with patch.object(deep,'request',return_value={'models':[
                {'name':deep.EMBED,'size':640000000,'remote_host':'remote'},
                {'name':deep.CHAT,'size':1}]}) as request:
            self.assertEqual(deep.run({'texts':['sample']}),{})
            self.assertEqual(deep.run({'deep':True,'names':['imagegen'],'text':'sample'}),{})
            self.assertTrue(all(c.args==('tags',) for c in request.call_args_list))

    def test_only_known_indices(self):
        with patch.object(deep,'request',return_value={'message':{'content':
                '{"steps":[-1,1,1,"imagegen",true,500,0]}'}}):
            self.assertEqual(deep.classify('sample',['a','b']),['b','a'])

    def test_vector_ranking(self):
        with patch.object(deep,'encode',return_value=[[1.0,0.0]]):
            rows=[['a',[1.,0.]],['b',[0.,1.]],['a',[.8,.2]]]
            self.assertEqual(deep.nearest(rows,['sample'])[0]['name'],'a')

    def test_settings(self):
        with tempfile.TemporaryDirectory() as d,patch.object(assistant,'STATE',Path(d)):
            self.assertEqual(assistant.recommendation(),'smart')
            for mode in ['light','deep','smart']:
                assistant.set_mode([mode])
                self.assertEqual(assistant.recommendation(),mode)
            for invalid in [[],['remote'],['light','deep'],'deep']:
                with self.assertRaises(ValueError):assistant.set_mode(invalid)
            self.assertFalse((Path(d)/'preferences.json').exists())


if __name__=='__main__':unittest.main()
