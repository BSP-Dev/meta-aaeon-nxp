#!/usr/bin/env python3
"""Validate bundled board profiles without touching hardware."""
import json,sys,unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]; SCRIPTS=ROOT/'test_scripts'; sys.path.insert(0,str(SCRIPTS))
import rcd_control as control
from onoff_config import settings as onoff
from stress_config import settings as stress

def load(name): return json.loads((SCRIPTS/name).read_text())

class Profiles(unittest.TestCase):
    def test_profiles(self):
        names=['defconfig.json','defconfig_ECB960P_uCOM-IMX8P.json','defconfig_IMX8PL.json','defconfig_RS485_IMX8PL.json','defconfig_uCOM-IMX95.json']
        for name in names:
            with self.subTest(name=name):
                d=load(name); self.assertEqual(control.validate(d),d); self.assertEqual(d['Version'],'v1.0'); self.assertEqual(onoff(d)['Items'],[x for x in d['Order'] if x not in ('CPU','RAM')]); self.assertEqual(stress(d)['RAM_Percent'],60)
    def test_template(self):
        d=load('defconfig_sample.json'); self.assertEqual(d['Version'],'v1.0')
        with self.assertRaisesRegex(ValueError,'Invalid storage device'): control.validate(d)
        d['Test_items'].update(EMMC='/dev/mmcblk0',SDCARD='/dev/mmcblk1'); self.assertEqual(control.validate(d),d)
    def test_gpio_pair_guard(self):
        for name in ('defconfig_IMX8PL.json','defconfig_RS485_IMX8PL.json'):
            d=load(name); self.assertEqual(len(d['Test_items']['GPIO']),3); self.assertNotIn('GPIO',d['Order']); control.validate(d)
            d['Order']=['GPIO']; d.pop('OnOff')
            with self.assertRaisesRegex(ValueError,'GPIO must contain pairs'): control.validate(d)
    def test_active_profile(self):
        a=load('defconfig.json'); b=load('defconfig_uCOM-IMX95.json'); self.assertEqual(a['Test_items'],b['Test_items']); self.assertEqual(a['Order'],b['Order']); self.assertEqual(a['DB']['Option'],'n'); self.assertEqual(a['Flash']['Option'],'n'); self.assertEqual(a['Flash']['Image'],'')
    def test_uart_defaults_explicit(self):
        for p in SCRIPTS.glob('defconfig*.json'):
            d=load(p.name)
            self.assertTrue(all('wires' in t for t in d['Test_items']['UART']['test']))
            self.assertTrue(all('interface' in x for x in d['Test_items']['UART']['devices']))

if __name__=='__main__': unittest.main(verbosity=2)
