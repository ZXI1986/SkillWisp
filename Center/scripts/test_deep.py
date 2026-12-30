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

    def test_upgrade(self):
        with tempfile.TemporaryDirectory() as d,patch.object(assistant,'STATE',Path(d)):
            assistant.migrate(True)
            self.assertEqual(assistant.settings()['local7B'],'ask')
            assistant.save('recommendation.json',{'mode':'light','custom':42})
            assistant.migrate(True)
            self.assertEqual(assistant.recommendation(),'light')
            assistant.set_option(['shortcut','control'])
            assistant.set_option(['sensitivity','quiet'])
            assistant.set_mode(['smart'])
            self.assertEqual(assistant.settings()['sensitivity'],'quiet')
            self.assertEqual(assistant.settings()['shortcut'],'control')
            self.assertEqual(assistant.read('recommendation.json')['custom'],42)
            for value in [['local7B','external'],['shortcut','bad'],['mode','network'],['unknown','allow']]:
                with self.assertRaises(ValueError):assistant.set_option(value)

    def test_new_install(self):
        with tempfile.TemporaryDirectory() as d,patch.object(assistant,'STATE',Path(d)):
            assistant.migrate(False)
            self.assertEqual(assistant.settings(),{'mode':'smart','local7B':'allow',
                            'sensitivity':'balanced','shortcut':'option','notify':'off','keepOpen':'off','delay':'600','limit':'3','theme':'system','glass':'on','reduce':'off'})
            assistant.set_option(['local7B','deny'])
            assistant.migrate(True)
            self.assertEqual(assistant.settings()['local7B'],'deny')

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
