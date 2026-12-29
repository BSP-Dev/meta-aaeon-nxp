#!/usr/bin/env python3
"""Historical report fixtures; does not touch /var/lib, hardware or systemd."""
import json
from pathlib import Path
import sys
import tempfile
import unittest
ROOT=Path(__file__).resolve().parents[1]
sys.path.insert(0,str(ROOT/'test_scripts'))
import rcd_history as h

class HistoryTests(unittest.TestCase):
    def setUp(self):
        self.tmp=tempfile.TemporaryDirectory(); self.addCleanup(self.tmp.cleanup)
        self.root=Path(self.tmp.name); self.base=self.root/'state'; self.here=self.root/'scripts'; self.base.mkdir(); self.here.mkdir()
    def write(self,p,data):
        p.parent.mkdir(parents=True,exist_ok=True); p.write_text(json.dumps(data) if isinstance(data,dict) else data)
    def entries(self): return h.catalog(self.base,self.here)
    def manual(self,name='abc',progress=True):
        p=self.base/'manual-runs'/name
        self.write(p/'config.json',dict(Machine='uCOM',Order=['LAN','RTC'],Test_items={'LAN':2,'RTC':0}))
        self.write(p/'run.json',dict(status='FAIL',start='2026-12-10T00:00:00+00:00',end='2026-12-10T00:01:00+00:00',loops=2))
        if progress:
            self.write(p/'progress.json',dict(version=1,status='FAIL',target_loops=2,completed_loops=2,passed_loops=1,failed_loops=1,items={'LAN':dict(passed=2,failed=0,last_loop=2,last_result='PASS',exit_code=0),'RTC':dict(passed=1,failed=1,last_loop=2,last_result='PASS',exit_code=0)}))
        return p
    def test_structured_manual_historical_failure(self):
        p=self.manual(); r=h.report(self.entries()[0]); self.assertEqual(r['machine'],'uCOM'); self.assertEqual((r['completed'],r['passed'],r['failed']),(2,1,1)); self.assertEqual((r['items']['RTC']['failed'],r['items']['RTC']['last_result']),(1,'PASS')); self.assertEqual(r['ended'],'2026-12-10T00:01:00+00:00')
    def test_manual_run_isolation(self):
        a=self.manual('a'); b=self.manual('b'); self.write(b/'progress.json',dict(version=1,status='PASS',target_loops=1,completed_loops=1,passed_loops=1,failed_loops=0,items={'LAN':dict(passed=1,failed=0)})); data={e['path'].name:h.report(e) for e in self.entries()}; self.assertEqual(data['a']['failed'],1); self.assertEqual(data['b']['failed'],0); self.assertIsNone(data['b']['items']['RTC']['passed'])
    def test_legacy_partial_no_inferred_pass(self):
        p=self.manual(progress=False); self.write(p/'console.log','LOOP_TIME: 1\n[LAN] PASS\n* [RTC] FAIL: cnt=1 errno:124\n[LOOP 1] => FAIL\nLOOP_TIME: 2\n[LAN] PASS\n'); r=h.report(self.entries()[0]); self.assertEqual((r['completed'],r['passed'],r['failed']),(1,0,1)); self.assertEqual(r['items']['RTC']['last_result'],'TIMEOUT'); self.assertEqual(r['items']['LAN']['passed'],2)
    def test_legacy_cli_unknown_end(self):
        self.write(self.here/'output/LoopTest.txt','LOOP_TIME: 1\n[LAN] PASS\n[LOOP 1] => PASS\n'); r=h.report(self.entries()[0]); self.assertEqual(r['status'],'UNKNOWN'); self.assertEqual(r['passed'],1); self.assertIsNone(r['config']); self.assertIsNone(r['target'])
    def test_no_data_not_pass(self):
        p=self.manual(progress=False); r=h.report(self.entries()[0]); self.assertIsNone(r['passed']); self.assertIsNone(r['items']['LAN']['passed']); self.assertTrue(r['warnings'])
    def test_deduplicate_manual_cli_copy_and_logs(self):
        p=self.manual(); output=self.here/'output_history/run-1/output'; self.write(output/'LoopTest.txt',f'Config: {p}/config.json\n'); self.write(output/'console/2_RTC.log','read failed'); self.assertEqual(len(self.entries()),1); self.assertEqual(h.log_paths(self.entries()[0],'RTC')[0][1],output/'console/2_RTC.log')
    def test_cli_archives_and_config(self):
        for n in ('a','b'):
            p=self.here/f'output_history/{n}/output'; self.write(p/'LoopTest.txt','LOOP_TIME: 1\n[LAN] PASS\n[LOOP 1] => PASS\nCompleted loops: 1\n'); self.write(p/'config.json',dict(Machine=n))
        self.assertEqual({h.report(e)['machine'] for e in self.entries()},{'a','b'}); self.assertTrue(all(h.report(e)['status']=='PASS' for e in self.entries()))
    def test_unfinalized_and_interrupted(self):
        p=self.manual(); data=h.read_json(p/'progress.json'); data.update(status='RUNNING',current_item='RTC'); self.write(p/'progress.json',data); self.write(p/'run.json',dict(status='INTERRUPTED')); r=h.report(self.entries()[0]); self.assertEqual(r['status'],'INTERRUPTED'); self.assertEqual(r['items']['RTC']['interrupted'],1); self.assertEqual(r['items']['RTC']['failed'],1)
    def test_power_reset_aggregate_and_current_isolation(self):
        a=self.base/'archive'/'archive-a'; self.write(a/'state.json',dict(count=2,passed=1,failed=1,interrupted=0,enabled=False)); self.write(a/'config.json',dict(Machine='old')); self.write(a/'logs/cycle_000001/result.json',dict(number=1,result='FAIL',items={'RTC':dict(result='FAIL',exit_code=124)})); self.write(a/'logs/cycle_000002/result.json',dict(number=2,result='PASS',items={'RTC':dict(result='PASS',exit_code=0)})); self.write(self.base/'state.json',dict(count=1,passed=0,failed=0,interrupted=1,enabled=False)); self.write(self.base/'logs/cycle_000001/result.json',dict(number=1,result='INTERRUPTED',current_item='LAN',items={})); records={e['label']:h.report(e) for e in self.entries()}; old=records['Reset archive archive-']; cur=records['Current counters']; self.assertEqual((old['total'],old['failed'],old['items']['RTC']['failed']),(2,1,1)); self.assertEqual(cur['items']['LAN']['interrupted'],1); self.assertNotIn('RTC',cur['items']); self.assertEqual(len(old['cycles']),2)
    def test_power_missing_cycle_warning(self):
        self.write(self.base/'state.json',dict(count=2,passed=2,failed=0,interrupted=0)); self.write(self.base/'logs/cycle_000001/result.json',dict(number=1,result='PASS',items={'LAN':dict(result='PASS',exit_code=0)})); r=h.report(self.entries()[0]); self.assertEqual(r['passed'],2); self.assertEqual(r['items']['LAN']['passed'],1); self.assertTrue(any('differ' in w for w in r['warnings']))
    def test_corrupt_progress_fallback(self):
        p=self.manual(); self.write(p/'progress.json','{'); self.write(p/'console.log','LOOP_TIME: 1\n[LAN] PASS\n[LOOP 1] => PASS\n'); r=h.report(self.entries()[0]); self.assertEqual(r['source'],'Legacy log'); self.assertEqual(r['passed'],1); self.assertTrue(any('progress.json' in w for w in r['warnings']))
    def test_read_only_and_tail(self):
        p=self.manual(); f=p/'item-logs/2_RTC.log'; self.write(f,'a'*70000+'\x1b[31mFAIL\x1b[0m'); before={str(x):x.read_bytes() for x in self.root.rglob('*') if x.is_file()}; e=self.entries()[0]; h.report(e); self.assertIn('FAIL',h.tail(f)); self.assertIn('Showing last',h.tail(f)); self.assertEqual(before,{str(x):x.read_bytes() for x in self.root.rglob('*') if x.is_file()})

if __name__=='__main__': unittest.main(verbosity=2)
