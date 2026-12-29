#!/usr/bin/env python3
"""Mock RTC functional test; never accesses hardware or changes host time."""
import concurrent.futures
import json
import os
from pathlib import Path
import subprocess
import sys
import shlex
import tempfile
import time
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / 'test_scripts' / 'RTC-test.sh'
MOCK = '''#!/usr/bin/env python3
import datetime as d, json, os, sys, time
from pathlib import Path
p=Path(os.environ['MOCK_STATE']); s=json.loads(p.read_text()); mode=os.environ['MOCK_MODE']; a=sys.argv[1:]
assert '--utc' in a and '--noadjfile' in a
op=next(x for x in ('--show','--set','--systohc') if x in a)
s['calls'].append(op)
rc=0
if op=='--show':
    if mode=='read_fail': rc=1
    elif mode=='read_eagain_always' or (mode=='read_eagain_once' and s['calls'].count('--show')==1):
        print('hwclock: ioctl(RTC_RD_TIME) failed: Resource temporarily unavailable', file=sys.stderr)
        rc=1
    else:
        if mode=='sync_during_tick' and s['calls'].count('--show')==3:
            s.update(epoch=int(time.time()),mono=time.monotonic())
        elapsed=0 if s.get('frozen') else int(time.monotonic()-s['mono'])
        print(d.datetime.fromtimestamp(s['epoch']+elapsed,d.timezone.utc).isoformat(sep=' '))
elif op=='--set':
    raise AssertionError('Legacy --set must not be used')
else:
    if mode=='restore_fail': rc=1
    else: s.update(epoch=int(time.time()),mono=time.monotonic(),frozen=False)
p.write_text(json.dumps(s)); sys.exit(rc)
'''

# Intercept only RTC_SET_TIME. The shell opens a /dev/null symlink in the
# temporary directory; no host RTC or system time is touched.
SITE = '''
import calendar, fcntl, json, os, struct, time
from pathlib import Path
original = fcntl.ioctl
def ioctl(fd, request, data=0, *args):
    if request != 0x4024700a:
        raise AssertionError(f"unexpected ioctl {request:#x}")
    assert os.path.realpath(f"/proc/self/fd/{fd}") == "/dev/null"
    assert len(data) == 36
    sec, minute, hour, day, month, year, wday, yday, dst = struct.unpack("=9i", data)
    target = calendar.timegm((year+1900, month+1, day, hour, minute, sec))
    tm = time.gmtime(target)
    assert wday == (tm.tm_wday+1)%7 and yday == tm.tm_yday-1 and dst == 0
    p=Path(os.environ["MOCK_STATE"]); s=json.loads(p.read_text()); mode=os.environ["MOCK_MODE"]
    s["calls"].append("RTC_SET_TIME")
    if mode not in ("ignored_write", "write_fail") and not (mode=="sync_after_write" and s["calls"].count("RTC_SET_TIME")==1):
        s.update(epoch=target, mono=time.monotonic(), frozen=mode=="stuck")
    p.write_text(json.dumps(s))
    if mode=="write_fail": raise OSError(22, "Invalid argument")
    return data
fcntl.ioctl = ioctl
'''

def run_case(mode, expected, config=0, device=True):
    with tempfile.TemporaryDirectory() as tmp:
        p=Path(tmp); (p/'bin').mkdir(); (p/'dev').mkdir()
        if device: (p/'dev'/'rtc0').symlink_to('/dev/null')
        (p/'defconfig.json').write_text(json.dumps({'Test_items':{'RTC':config}}))
        state=p/'state.json'; state.write_text(json.dumps({'epoch':int(time.time()),'mono':time.monotonic(),'calls':[]}))
        for name, body in [('hwclock',MOCK),('sudo','#!/bin/sh\nexec "$@"\n'),('systemctl','#!/bin/sh\necho "Unexpected systemctl" >&2\nexit 99\n'),('date','#!/bin/sh\ncase " $* " in *" -s "*|*" --set "*) echo "Unexpected system-time write" >&2; exit 99;; esac\nexec /usr/bin/date "$@"\n')]:
            f=p/'bin'/name; f.write_text(body); f.chmod(0o755)
        (p/'bin'/'rtc_ioctl_mock.py').write_text(SITE)
        # Explicitly load the mock; some Python builds override sitecustomize.
        py=shlex.quote(sys.executable)
        code=shlex.quote("import sys, runpy; runpy.run_path(sys.argv.pop(1)); sys.argv[0]='-'; exec(compile(sys.stdin.read(), '<RTC setter>', 'exec'))")
        mockpath=shlex.quote(str(p/'bin'/'rtc_ioctl_mock.py'))
        wrapper=p/'bin'/'python3'
        wrapper.write_text(f'#!/bin/sh\nif [ "$1" = "-" ]; then shift; exec {py} -c {code} {mockpath} "$@"; fi\nexec {py} "$@"\n')
        wrapper.chmod(0o755)
        env=dict(os.environ,PATH=str(p/'bin')+':'+os.environ['PATH'],RCD_RTC_DEV_DIR=str(p/'dev'),MOCK_STATE=str(state),MOCK_MODE=mode)
        result=subprocess.run(['bash',str(SCRIPT),'1'],cwd=p,env=env,text=True,capture_output=True,timeout=25)
        assert result.returncode==expected,(mode,result.returncode,result.stdout,result.stderr)
        calls=json.loads(state.read_text())['calls']
        if 'RTC_SET_TIME' in calls: assert '--systohc' in calls,(mode,calls)
        assert '--set' not in calls
        if mode == 'write_fail': assert 'RTC_SET_TIME' in result.stdout and 'Invalid argument' in result.stdout
        if mode == 'normal': assert calls.count('RTC_SET_TIME') == 1
        if mode in ('sync_after_write','sync_during_tick'):
            assert calls.count('RTC_SET_TIME') == 2 and 'possible kernel RTC synchronization' in result.stdout
        if mode == 'ignored_write': assert calls.count('RTC_SET_TIME') == 3
        if mode == 'read_eagain_once': assert calls.count('--show') == 5
        if mode == 'read_eagain_always': assert calls.count('--show') == 3 and 'RTC_SET_TIME' not in calls
        assert ('RTC [PASS]' in result.stdout)==(expected==0),result.stdout
        assert 'Unexpected' not in result.stdout+result.stderr
        return f'{mode}: PASS (expected exit {expected})'

if __name__=='__main__':
    cases=[('normal',0),('ignored_write',4),('write_fail',5),('read_fail',3),('stuck',8),('restore_fail',7),
           ('read_eagain_once',0),('read_eagain_always',3),('sync_after_write',0),('sync_during_tick',0)]
    with concurrent.futures.ThreadPoolExecutor(max_workers=6) as pool:
        for out in pool.map(lambda x:run_case(*x),cases): print(out)
    print(run_case('invalid_config',6,config='invalid'))
    print(run_case('missing_device',2,device=False))
    print('12/12 mock cases PASS')
