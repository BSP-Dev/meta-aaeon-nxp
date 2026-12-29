#!/usr/bin/env python3
"""No hardware, no real service or shutdown calls. Run as a normal developer."""
import contextlib, importlib.util, json, os, shutil, signal, subprocess, sys, tempfile, time, unittest
from pathlib import Path
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'test_scripts'))
import rcd_control as control
power=control.power

class Tests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.base=Path(self.tmp.name); self.here=self.base/'scripts'; self.here.mkdir()
        self.state=self.base/'state'; self.bid=self.base/'boot'; self.bid.write_text('boot-a')
        self.old=(control.BASE,control.HERE,control.CONFIG,power.STATE_DIR,power.HERE,power.BOOT_ID,power.ctl)
        control.BASE=power.STATE_DIR=self.state; control.HERE=power.HERE=self.here; control.CONFIG=self.here/'defconfig.json'; power.BOOT_ID=self.bid
        self.calls=[]; power.ctl=lambda *args:self.calls.append(args)
        self.data={'Machine':'mock','Order':['LAN','GPIO'],'Test_items':{'LAN':1,'GPIO':['gpio0 1','gpio0 2']}}
        control.CONFIG.write_text(json.dumps(self.data))
        shutil.copy(ROOT/'test_scripts'/'looptest.sh',self.here/'looptest.sh')
        for n in self.data['Order']: (self.here/f'{n}-test.sh').write_text(f'echo "{n} [PASS]"\nexit 0\n')
        self.addCleanup(self.restore)
    def restore(self):
        control.BASE,control.HERE,control.CONFIG,power.STATE_DIR,power.HERE,power.BOOT_ID,power.ctl=self.old
    def command(self,loops='1'):
        return subprocess.run(['bash',str(self.here/'looptest.sh'),loops,str(control.CONFIG)],cwd=self.here,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=10)
    def test_config_original(self):
        data=json.loads((ROOT/'test_scripts'/'defconfig.json').read_text()); old=control.HERE; control.HERE=ROOT/'test_scripts'
        try: self.assertEqual(control.validate(data),data)
        finally: control.HERE=old
    def test_config_save_and_invalid(self):
        data=dict(self.data,Machine='new'); control.save_config(json.dumps(data)); self.assertEqual(json.loads(control.CONFIG.read_text())['Machine'],'new')
        self.assertEqual(json.loads(control.CONFIG.with_suffix('.json.bak').read_text())['Machine'],'mock')
        with self.assertRaises(ValueError): control.save_config(json.dumps(dict(data,Order=['../bad'])))
    def test_loop_pass_fail_archive(self):
        self.assertEqual(self.command('2').returncode,0)
        self.assertIn('[LOOP 2] => PASS',(self.here/'output'/'LoopTest.txt').read_text())
        (self.here/'GPIO-test.sh').write_text('echo "GPIO [Fail]"; exit 0\n')
        r=self.command(); self.assertEqual(r.returncode,1,r.stdout)
        self.assertIn('[GPIO] FAIL',r.stdout); self.assertEqual(len(list((self.here/'output_history').glob('*/output/LoopTest.txt'))),1)
    def test_progress_counts_and_run_isolation(self):
        (self.here/'GPIO-test.sh').write_text('if [[ $1 == 1 ]]; then exit 1; else exit 0; fi\n')
        control.start(['LAN','GPIO'],2,5); self.assertEqual(control.run(),1)
        m=control.manual_state(); p=control.manual_progress(m)
        self.assertEqual((p['completed_loops'],p['passed_loops'],p['failed_loops'],p['status']),(2,1,1,'FAIL'))
        self.assertEqual((p['items']['GPIO']['passed'],p['items']['GPIO']['failed'],p['items']['GPIO']['status'],p['items']['GPIO']['last_loop']),(1,1,'PASS',2))
        old=Path(m['run'])/'progress.json'
        control.start(['LAN'],1,5); self.assertEqual(control.manual_progress(control.manual_state()),{})
        self.assertEqual(control.run(),0); p=control.manual_progress(control.manual_state()); self.assertEqual(list(p['items']),['LAN'])
        self.assertEqual(json.loads(old.read_text())['failed_loops'],1)
    def test_progress_timeout(self):
        (self.here/'LAN-test.sh').write_text('sleep 60\n')
        control.start(['LAN'],1,1); self.assertEqual(control.run(),1)
        p=control.manual_progress(control.manual_state()); r=p['items']['LAN']
        self.assertEqual((r['status'],r['failed'],r['exit_code']),('TIMEOUT',1,124))
    def test_progress_interrupted_reconcile(self):
        control.start(['LAN'],1,5); m=control.manual_state(); m['status']='RUNNING'; control.save(m)
        p=Path(m['run'])/'progress.json'; p.write_text(json.dumps({'version':1,'status':'RUNNING','current_item':'LAN','items':{'LAN':{'status':'RUNNING','passed':0,'failed':0}}}))
        self.bid.write_text('boot-b'); m=control.manual_state(); self.assertEqual(m['status'],'INTERRUPTED')
        progress=control.manual_progress(m); self.assertEqual(progress['items']['LAN']['status'],'INTERRUPTED'); self.assertIsNone(progress['current_item'])
        self.assertEqual(progress['items']['LAN']['failed'],0)
    def test_single_and_manual_interlock(self):
        control.start(['LAN'],1,5); self.assertTrue(control.busy())
        with self.assertRaises(ValueError): control.start(['GPIO'],1,5)
        with self.assertRaises(ValueError): control.save_config(json.dumps(self.data))
        self.assertEqual(control.run(),0); m=control.manual_state(); self.assertEqual(m['status'],'PASS')
        self.assertEqual(json.loads((Path(m['run'])/'config.json').read_text())['Order'],['LAN'])
        self.assertEqual(json.loads(control.CONFIG.read_text())['Order'],['LAN','GPIO'])
        self.assertTrue((Path(m['run'])/'item-logs'/'1_LAN.log').exists())
    def test_single_with_saved_onoff_settings(self):
        data=dict(self.data,OnOff={'Mode':'reboot','Items':['LAN','GPIO']})
        control.CONFIG.write_text(json.dumps(data)); original=control.CONFIG.read_bytes()
        control.start(['LAN'],1,5)
        run=Path(control.manual_state()['run']); snap=json.loads((run/'config.json').read_text())
        self.assertEqual(snap['Order'],['LAN']); self.assertNotIn('OnOff',snap)
        self.assertEqual(control.run(),0); self.assertEqual(control.CONFIG.read_bytes(),original)
    def test_manual_stop_and_boot_change(self):
        control.start(['LAN'],0,5); control.stop(); self.assertEqual(control.manual_state()['status'],'INTERRUPTED'); self.assertIn(('stop',control.SERVICE),self.calls)
        control.start(['LAN'],1,5); self.bid.write_text('boot-b'); self.assertFalse(control.busy()); self.assertEqual(control.manual_state()['status'],'INTERRUPTED')
    def test_power_two_boots_reset(self):
        from types import SimpleNamespace
        a=SimpleNamespace(config=str(control.CONFIG),items='LAN,GPIO',cycles=2,mode='reboot',settle=0,delay=0,timeout=5,stop_on_fail=False)
        power.start(a); power.run_locked(); power.run_locked()
        with power.locked() as s: self.assertEqual((s['count'],s['passed']),(1,1))
        self.bid.write_text('boot-b'); power.run_locked()
        with power.locked() as s: self.assertEqual((s['count'],s['passed'],s['enabled']),(2,2,False))
        # Patch systemctl query, not the actual host PID 1.
        old=power.subprocess.run
        from unittest.mock import patch
        with patch.object(power.subprocess,'run',return_value=SimpleNamespace(returncode=3)):
            power.reset()
        with power.locked() as s: self.assertEqual((s['count'],s['passed'],s['failed'],s['interrupted']),(0,0,0,0))
        self.assertEqual(len(list((self.state/'archive').glob('*/logs/cycle_000002/result.json'))),1)
    def test_reset_reject_active(self):
        with power.locked() as s: s['enabled']=True; power.save(s)
        with self.assertRaises(ValueError): power.reset()
    def test_manual_power_exclusion(self):
        from types import SimpleNamespace
        control.start(['LAN'],1,5)
        a=SimpleNamespace(config=str(control.CONFIG),items='LAN',cycles=1,mode='reboot',settle=0,delay=0,timeout=5,stop_on_fail=False)
        with self.assertRaises(ValueError): power.start(a)
    def test_timeout_and_stop(self):
        (self.here/'LAN-test.sh').write_text('sleep 60\n'); env=dict(os.environ,RCD_ITEM_TIMEOUT='1')
        r=subprocess.run(['bash',str(self.here/'looptest.sh'),'1'],env=env,stdout=subprocess.PIPE,stderr=subprocess.STDOUT,text=True,timeout=8)
        self.assertEqual(r.returncode,1); self.assertIn('errno:124',r.stdout)
        p=subprocess.Popen(['bash',str(self.here/'looptest.sh'),'0'],env=dict(os.environ,RCD_ITEM_TIMEOUT='10'),stdout=subprocess.PIPE,stderr=subprocess.STDOUT,start_new_session=True)
        try:
            time.sleep(.3); os.killpg(p.pid,signal.SIGTERM); out=p.communicate(timeout=5)[0]; self.assertEqual(p.returncode,130,out)
            progress=json.loads((self.here/'output'/'progress.json').read_text()); self.assertEqual(progress['status'],'INTERRUPTED')
        finally:
            if p.poll() is None: os.killpg(p.pid,signal.SIGKILL); p.wait()
if __name__=='__main__': unittest.main(verbosity=2)
