#!/usr/bin/env python3
"""Mock stress worker and fake telemetry; no actual CPU/RAM stress or service actions."""
import json, os, sys, tempfile, time, unittest
from pathlib import Path
from unittest.mock import patch
ROOT=Path(__file__).resolve().parents[1]; sys.path.insert(0,str(ROOT/'test_scripts'))
import rcd_stress as s, rcd_control as c, rcd_history as history
from stress_config import settings,DEFAULTS, duration_seconds, duration_display, RAM_OPTIONS
from onoff_config import settings as onoff_settings
from config_gui import Editor
p=c.power

class Tests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup); self.root=Path(self.tmp.name); self.base=self.root/'state'; self.base.mkdir(); self.boot=self.root/'boot'; self.boot.write_text('test-boot')
        self.cfg=self.root/'defconfig.json'; self.cfg.write_text(json.dumps(dict(Machine='test',Order=['LAN'],Test_items={'LAN':1},Stress={**DEFAULTS,'Duration':5,'Sample_Interval':1})))
        for obj,key,val in [(p,'STATE_DIR',self.base),(p,'BOOT_ID',self.boot),(c,'BASE',self.base),(c,'CONFIG',self.cfg),(p,'ctl',lambda *args:None)]:
            q=patch.object(obj,key,val); q.start(); self.addCleanup(q.stop)
    def test_defaults_and_invalid(self):
        self.assertEqual(settings({}),DEFAULTS); self.assertEqual(settings({'Stress':{'Duration':60}})['Duration'],60)
        for invalid in ({'RAM_Percent':99},{'Duration':0},{'CPU':False,'RAM':False},{'Sample_Interval':60},{'CPU_Workers':True}):
            with self.assertRaises(ValueError): settings({'Stress':invalid})
    def test_ram_budget(self):
        self.assertEqual(s.ram_budget(1024*s.MIB,80),768*s.MIB)
        self.assertEqual(s.ram_budget(4096*s.MIB,60)//s.MIB,2457)
        with self.assertRaises(ValueError): s.ram_budget(260*s.MIB,60)
    def test_cpu_ram_commands(self):
        m={'MemAvailable':2048*s.MIB}
        a=s.command(DEFAULTS,m,6); self.assertIn('--cpu',a); self.assertEqual(a[a.index('--cpu')+1],'6'); self.assertEqual(a[a.index('--vm-bytes')+1],'1228M')
        a=s.command({**DEFAULTS,'RAM':False},m,6); self.assertNotIn('--vm',a)
        a=s.command({**DEFAULTS,'CPU':False},m,6); self.assertNotIn('--cpu',a)
        with self.assertRaises(ValueError): s.command({**DEFAULTS,'CPU_Workers':7},m,6)
    def test_fake_telemetry(self):
        proc=self.root/'proc'; proc.mkdir(); sy=self.root/'sys'; sy.mkdir()
        (proc/'meminfo').write_text('MemTotal: 4096000 kB\nMemAvailable: 2048000 kB\nSwapTotal: 0 kB\nSwapFree: 0 kB\n'); (proc/'stat').write_text('cpu 10 0 10 80 0 0 0 0\n'); (proc/'vmstat').write_text('oom_kill 0\n')
        q=sy/'devices/system/cpu/cpufreq/policy0'; q.mkdir(parents=True); (q/'scaling_cur_freq').write_text('1800000'); (q/'related_cpus').write_text('0 1 2 3 4 5')
        q=sy/'class/thermal/thermal_zone0'; q.mkdir(parents=True); (q/'type').write_text('cpu-thermal'); (q/'temp').write_text('57000'); (q/'trip_point_0_temp').write_text('90000'); (q/'trip_point_0_type').write_text('critical'); (q/'trip_point_1_temp').write_text('75000'); (q/'trip_point_1_type').write_text('passive')
        first,t=s.sample(None,proc,sy); self.assertIsNone(first['cpu_percent']); self.assertEqual(first['ram_used_percent'],50)
        (proc/'stat').write_text('cpu 40 0 20 100 0 0 0 0\n'); second,_=s.sample(t,proc,sy); self.assertAlmostEqual(second['cpu_percent'],66.7); self.assertEqual(second['frequencies']['policy0']['mhz'],1800); self.assertEqual(second['temperatures']['thermal_zone0']['celsius'],57); self.assertEqual(second['temperatures']['thermal_zone0']['limit_c'],75); self.assertEqual(second['temperatures']['thermal_zone0']['limit_trip'],1)
    def test_missing_sensors(self):
        proc=self.root/'proc'; proc.mkdir(); (proc/'meminfo').write_text('MemTotal: 1024 kB\nMemAvailable: 512 kB\n'); (proc/'stat').write_text('cpu 1 0 0 1 0 0 0 0\n')
        v,_=s.sample(None,proc,self.root/'missing'); self.assertEqual(v['frequencies'],{}); self.assertEqual(v['temperatures'],{})
    def arm(self):
        with patch.object(s.shutil,'which',return_value='/fake/stress-ng'),patch.object(s,'meminfo',return_value={'MemAvailable':2048*s.MIB}): s.start()
        return Path(s.state()['run'])
    def test_interlocks_and_stop(self):
        self.arm(); self.assertTrue(p.stress_busy()); self.assertEqual(s.state()['status'],'QUEUED')
        with self.assertRaises(ValueError): c.start(['LAN'],1,5)
        with self.assertRaises(ValueError): c.save_config(self.cfg.read_text())
        from types import SimpleNamespace
        a=SimpleNamespace(config=str(self.cfg),items='LAN',cycles=1,mode='reboot',settle=0,delay=0,timeout=5,stop_on_fail=False)
        with self.assertRaises(ValueError): p.start(a)
        with self.assertRaises(ValueError): p.reset()
        s.stop(); self.assertEqual(s.state()['status'],'INTERRUPTED'); self.assertFalse(p.stress_busy())
    def test_stress_rejected_when_power_or_manual_active(self):
        with p.locked() as state: state['enabled']=True; p.save(state)
        with self.assertRaises(ValueError): s.start()
        with p.locked() as state: state['enabled']=False; p.save(state)
        c.start(['LAN'],1,5)
        with self.assertRaises(ValueError): s.start()
    def test_reboot_interruption(self):
        self.arm(); self.boot.write_text('next'); self.assertEqual(s.state()['status'],'INTERRUPTED'); self.assertFalse(p.stress_busy())
    def fake_sample(self,temp=50,available=1000,oom=0):
        return (dict(time='2026-01-01T00:00:00+00:00',cpu_percent=90,ram_used_percent=50,ram_available_mib=available,ram_total_mib=2000,swap_used_mib=0,frequencies={},temperatures={'zone':{'type':'CPU','celsius':temp,'limit_c':85,'limit_trip':0,'limit_type':'passive'}},oom_kill=oom),None)
    def execute(self,code,samples=None):
        run=self.arm(); worker=self.root/'fake-worker'; worker.write_text('#!/bin/sh\n'+code+'\n'); worker.chmod(0o755)
        cmd=[str(worker),'--vm-bytes','100M']; mock_samples=patch.object(s,'sample',side_effect=samples) if samples else patch.object(s,'sample',return_value=self.fake_sample())
        with patch.object(s,'command',return_value=cmd),mock_samples: rc=s.run_locked()
        return rc,run
    def test_mock_completed_and_history(self):
        rc,run=self.execute('sleep 5; exit 0'); self.assertEqual(rc,0); self.assertEqual(s.state()['status'],'PASS'); self.assertTrue((run/'telemetry.csv').is_file())
        e=next(x for x in history.catalog(self.base,self.root) if x['kind']=='Stress Test'); r=history.report(e); self.assertEqual((r['status'],r['passed'],r['completed']),('PASS',1,1)); self.assertIn('CPU + RAM',r['items']); self.assertTrue(any(n=='telemetry.csv' for n,_ in history.log_paths(e)))
    def test_mock_failure_and_early_exit(self):
        for code in ('exit 2','exit 0'):
            rc,_=self.execute(code); self.assertEqual(rc,1); self.assertEqual(s.state()['status'],'FAIL')
    def test_thermal_guard(self):
        rc,_=self.execute('sleep 20',[self.fake_sample(),self.fake_sample(temp=90)]); self.assertEqual(rc,1); self.assertIn('Thermal',s.state()['reason'])
    def test_oom_and_low_memory(self):
        for sample in [self.fake_sample(oom=1),self.fake_sample(available=100)]:
            rc,_=self.execute('sleep 20',[self.fake_sample(),sample]); self.assertEqual(rc,1); self.assertEqual(s.state()['status'],'FAIL')
    def test_ram_choices_and_duration(self):
        for pct in RAM_OPTIONS: self.assertEqual(settings({'Stress':{'RAM_Percent':pct}})['RAM_Percent'],pct)
        for pct in (49,55,85,100):
            with self.assertRaises(ValueError): settings({'Stress':{'RAM_Percent':pct}})
        self.assertEqual(s.ram_budget(16384*s.MIB,95)//s.MIB,15564)
        self.assertEqual(s.ram_budget(4096*s.MIB,90)//s.MIB,3686)
        self.assertEqual(s.ram_budget(4096*s.MIB,95)//s.MIB,3840)
        for unit,expected in [('second',5),('minute',300),('hour',18000),('day',432000)]: self.assertEqual(duration_seconds(5,unit),expected)
        self.assertEqual(duration_display(3600),(1,'hour')); self.assertEqual(duration_display(60,'second'),(60,'second'))
        with self.assertRaises(ValueError): duration_seconds(8,'day')
        self.assertNotIn('Thermal_Limit_C',settings({'Stress':{'Thermal_Limit_C':85}}))
    def test_distinct_zone_limits(self):
        zones={'cpu':{'type':'cpu','celsius':80,'limit_c':95,'limit_trip':1,'limit_type':'passive'},'soc':{'type':'soc','celsius':70,'limit_c':75,'limit_trip':0,'limit_type':'passive'}}
        guarded,error=s.thermal_guard({'temperatures':zones}); self.assertIsNone(error); self.assertEqual(guarded,{'cpu','soc'})
        zones['soc']['celsius']=75; self.assertIn('soc',s.thermal_guard({'temperatures':zones})[1]); zones['soc']['celsius']=70
        zones['cpu']['celsius']=None; self.assertIn('lost',s.thermal_guard({'temperatures':zones},guarded)[1]); self.assertIsNotNone(s.thermal_guard({})[1])
    def test_no_guard_refuses_worker(self):
        no=self.fake_sample(); no[0]['temperatures']={}
        rc,_=self.execute('exit 0',[no]); self.assertEqual(rc,1); self.assertEqual(s.state()['status'],'ERROR'); self.assertIn('guard unavailable',s.state()['reason'])
    def test_onoff_schema(self):
        data=json.loads(self.cfg.read_text()); self.assertEqual(onoff_settings(data)['Items'],['LAN'])
        data['OnOff']={'Mode':'reboot','Cycles':3,'Items':['LAN']}; c.validate(data); self.assertEqual(onoff_settings(data)['Cycles'],3)
        data['OnOff']['Items']=['USB']; self.assertRaises(ValueError,c.validate,data)
    def test_editor_draft_and_lists(self):
        # Pure data handling, no GTK runtime required.
        e=Editor.__new__(Editor); e.control=c; e.draft={'Order':['LAN'],'Test_items':{'LAN':1,'CPU':0,'GPIO':['gpio0 1','gpio0 2'],'UART':{'devices':[{'name':'/dev/ttyLP5'}]}}}; e.dirty=False
        class Status:
            def set_text(self,*args): pass
        e.status=Status(); e.render=lambda:None
        path=('Test_items','GPIO'); e.list_change(path,'add'); self.assertEqual(e.get(path),['gpio0 1','gpio0 2','gpio0 0']); e.list_change(path,'up',2); self.assertEqual(e.get(path),['gpio0 1','gpio0 0','gpio0 2']); e.list_change(path,'remove',1); self.assertEqual(e.get(path),['gpio0 1','gpio0 2']); self.assertEqual(e.draft['Order'],['LAN']); self.assertTrue(e.dirty)
        self.assertEqual(e.default_item(('Test_items','UART','test'),[])['dev1'],'/dev/ttyLP5')

if __name__=='__main__': unittest.main(verbosity=2)
