#!/usr/bin/env python3
"""Persistent profile activation tests using temporary files; no hardware actions."""
import json, sys, tempfile, unittest
from pathlib import Path
from unittest.mock import Mock, patch
ROOT=Path(__file__).resolve().parents[1]
SCRIPTS=ROOT/'test_scripts'
sys.path.insert(0,str(SCRIPTS))
import rcd_control as control
from config_gui import Editor

class ProfileLoad(unittest.TestCase):
    def setUp(self):
        tmp=tempfile.TemporaryDirectory(); self.addCleanup(tmp.cleanup)
        base=Path(tmp.name); self.config=base/'defconfig.json'; self.source=base/'external.json'; self.state=base/'state'; self.boot=base/'boot'; self.boot.write_text('boot-a')
        self.old=(SCRIPTS/'defconfig_uCOM-IMX95.json').read_text(); self.new=(SCRIPTS/'defconfig_IMX8PL.json').read_text()
        self.config.write_text(self.old); self.source.write_text(self.new)
        for obj,attrs in [(control,{'CONFIG':self.config,'BASE':self.state}), (control.power,{'STATE_DIR':self.state,'BOOT_ID':self.boot})]:
            p=patch.multiple(obj,**attrs); p.start(); self.addCleanup(p.stop)
    def test_persistence_after_source_removed_and_boot_change(self):
        raw,data=control.read_profile(self.source); control.save_config(raw,expected=self.old)
        self.assertEqual(json.loads(self.config.read_text()),data)
        self.assertEqual(self.source.read_text(),self.new)
        self.assertEqual(self.config.with_suffix('.json.bak').read_text(),self.old)
        self.source.unlink(); self.boot.write_text('boot-b')
        self.assertEqual(control.validate(json.loads(self.config.read_text())),data)
    def test_invalid_profile_does_not_touch_active_or_backup(self):
        self.source.write_text('{bad json')
        with self.assertRaises(ValueError): control.read_profile(self.source)
        bad=json.loads(self.new); bad['Order']=['NO_SUCH_TEST']; self.source.write_text(json.dumps(bad))
        with self.assertRaises(ValueError): control.read_profile(self.source)
        with self.assertRaises(ValueError): control.save_config(self.source.read_text(),expected=self.old)
        self.assertEqual(self.config.read_text(),self.old); self.assertFalse(self.config.with_suffix('.json.bak').exists())
    def test_reject_external_change(self):
        changed=json.loads(self.old); changed['Machine']='external edit'; text=json.dumps(changed); self.config.write_text(text)
        with self.assertRaisesRegex(ValueError,'changed externally'): control.save_config(self.new,expected=self.old)
        self.assertEqual(self.config.read_text(),text); self.assertFalse(self.config.with_suffix('.json.bak').exists())
    def test_reject_active_controllers(self):
        self.state.mkdir(); p=self.state/'state.json'; state=control.power.fresh(); state['enabled']=True; p.write_text(json.dumps(state))
        with self.assertRaisesRegex(ValueError,'Stop active'): control.save_config(self.new,expected=self.old)
        p.unlink()
        for name in ('manual.json','stress.json'):
            p=self.state/name; p.write_text(json.dumps({'status':'RUNNING','boot_id':'boot-a'}))
            with self.assertRaisesRegex(ValueError,'Stop active'): control.save_config(self.new,expected=self.old)
            p.unlink()
        self.assertEqual(self.config.read_text(),self.old); self.assertFalse(self.config.with_suffix('.json.bak').exists())
    def test_recover_missing_or_invalid_active_file(self):
        self.config.unlink(); control.save_config(self.new,expected=None)
        self.config.write_text('invalid'); control.save_config(self.old,expected='invalid')
        self.assertEqual(self.config.with_suffix('.json.bak').read_text(),'invalid'); self.assertEqual(json.loads(self.config.read_text()),json.loads(self.old))
    def test_gui_activation_refreshes_defaults(self):
        e=Editor.__new__(Editor); e.control=control; e.original=self.old; e.reload=Mock(); e.on_save=Mock()
        e.apply_profile(self.new)
        e.reload.assert_called_once_with(); e.on_save.assert_called_once_with(reset_selection=True)
        self.assertEqual(json.loads(self.config.read_text()),json.loads(self.new))
    def test_source_snapshot_reviewed_before_change(self):
        raw,data=control.read_profile(self.source); self.source.write_text(self.old)
        control.save_config(raw,expected=self.old)
        self.assertEqual(json.loads(self.config.read_text()),data); self.assertEqual(self.source.read_text(),self.old)

if __name__=='__main__': unittest.main(verbosity=2)
