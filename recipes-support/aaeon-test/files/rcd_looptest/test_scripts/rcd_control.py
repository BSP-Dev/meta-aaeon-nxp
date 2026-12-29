#!/usr/bin/env python3
"""Shared manual test controller and configuration handling (root only)."""
import shutil
import argparse, datetime, importlib.util, json, os, re, subprocess, sys, tempfile, uuid
from pathlib import Path
HERE=Path(__file__).resolve().parent
spec=importlib.util.spec_from_file_location('power',HERE/'powercycle-test.py'); power=importlib.util.module_from_spec(spec); spec.loader.exec_module(power)
BASE=power.STATE_DIR
CONFIG=HERE/'defconfig.json'
SERVICE='rcd-manual.service'
def scripts():
    return sorted(p.name[:-8] for p in HERE.glob('*-test.sh') if re.fullmatch(r'[A-Za-z0-9_]+-test\.sh',p.name) and p.name!='powercycle-test.sh')
def validate(data):
    if not isinstance(data,dict) or not isinstance(data.get('Machine'),str) or not isinstance(data.get('Test_items'),dict): raise ValueError('Machine (string) and Test_items (object) required')
    order=data.get('Order'); items=data['Test_items']
    if not isinstance(order,list) or not order or any(not isinstance(n,str) or n not in scripts() or n not in items for n in order) or len(order)!=len(set(order)): raise ValueError('Order must contain unique available tests with Test_items entries')
    # Preserve original schema, and reject wrong types for fields read by legacy scripts.
    for n,t in {'CPU':int,'RAM':int,'EMMC':str,'SDCARD':str,'LAN':int,'RTC':int,'USB':dict,'HDMI':str,'UART':dict,'CAN':int,'TPM':int,'GPIO':list,'LED':(list,dict),'MiniCard':str}.items():
        if n in items and (not isinstance(items[n],t) or isinstance(items[n],bool)): raise ValueError(f'Invalid type: Test_items.{n}')
    for n in ('EMMC','SDCARD'):
        if n in items and not re.fullmatch(r'/dev/mmcblk\d+(?:p\d+)?',items[n]): raise ValueError(f'Invalid storage device: {n}')
    if 'USB' in items:
        for k in ('U2','U3','speed_u2','speed_u3'):
            v=items['USB'].get(k)
            if type(v) not in (int,float) or v<0 or (k in ('U2','U3') and type(v)!=int): raise ValueError(f'Invalid USB.{k}')
    if 'UART' in items:
        u=items['UART']; ds=u.get('devices'); ts=u.get('test')
        if not isinstance(ds,list) or not isinstance(ts,list) or any(not isinstance(d,dict) or not isinstance(d.get('name'),str) for d in ds) or any(not isinstance(t,dict) or not all(isinstance(t.get(k),str) for k in ('dev1','dev2','mode')) or ('wires' in t and t['wires'] not in (2,4)) for t in ts): raise ValueError('Invalid UART devices/test configuration')
    # Structural checks mirror script-level configuration constraints without opening devices.
    for n in ('LAN','RTC'):
        if n in items and items[n]<0: raise ValueError(f'{n} must be nonnegative')
    for n in ('GPIO','LED'):
        if n in items:
            pins=items[n]
            if n=='LED' and isinstance(pins,dict):
                if pins!={'controller':'m0cli'}: raise ValueError('LED: invalid controller configuration')
                continue
            if any(not isinstance(x,str) or not re.fullmatch(r'gpio(?:chip)?[0-9]+\s+[0-9]+',x) for x in pins): raise ValueError(f'{n}: invalid GPIO chip/offset format')
            if n=='GPIO' and n in order and len(pins)%2: raise ValueError('GPIO must contain pairs (even count)')
            if n in order and not pins: raise ValueError(f'{n}: no configured pins')
    if 'UART' in items:
        u=items['UART']; ds=u['devices']; ts=u['test']; by_name={d['name']:d for d in ds}
        if len(by_name)!=len(ds): raise ValueError('UART: duplicate device names')
        if 'UART' in order and (not ds or not ts): raise ValueError('UART: devices and tests required')
        for d in ds:
            if not re.fullmatch(r'(/dev/[^\s]+|auto)',d['name']): raise ValueError('UART: invalid device path')
            switch=d.get('support_f81439','n')
            if switch not in ('y','n'): raise ValueError('UART: support_f81439 must be y/n')
            if 'interface' in d and d['interface'] not in ('232','422','485','uart','switchable'): raise ValueError('UART: invalid interface')
            if d.get('interface')=='switchable' and d['name']=='auto': raise ValueError('UART: switchable interface requires a named device')
            if switch=='y':
                pins=d.get('gpio'); match=[re.fullmatch(r'gpio(?:chip)?([0-9]+)\s+([0-9]+)',x) if isinstance(x,str) else None for x in pins] if isinstance(pins,list) else []
                if len(match)!=3 or not all(match) or len({tuple(map(int,m.groups())) for m in match})!=3 or d['name']=='auto' or d.get('interface','switchable')!='switchable': raise ValueError('UART: F81439 requires 3 distinct GPIOs, named device and switchable interface')
        for t in ts:
            mode=t['mode']; wires=t.get('wires',4 if mode=='422' else 2)
            if mode not in ('232','422','485','uart') or type(wires)!=int or wires not in (2,4) or (mode=='422' and wires!=4): raise ValueError('UART: invalid mode/wires combination')
            if mode=='485' and wires==2 and t['dev1']==t['dev2']: raise ValueError('UART: RS485 2-wire requires two devices')
            if 'mode_gpio' in t:
                pins=t['mode_gpio']
                if mode=='uart' or not isinstance(pins,dict) or not pins or any(
                    not re.fullmatch(r'gpiochip(0|[1-9][0-9]*) (0|[1-9][0-9]*)', pin)
                    or type(value) is not int or value not in (0,1) for pin,value in pins.items()
                ):
                    raise ValueError('UART: invalid board mode GPIO assignments')
            for name in (t['dev1'],t['dev2']):
                d=by_name.get(name)
                if not d: raise ValueError(f'UART: undefined device {name}')
                if d.get('support_f81439')=='y':
                    if 'mode_gpio' in t: raise ValueError('UART: board mode GPIOs cannot be combined with F81439')
                    if mode=='uart' or (mode=='485' and wires!=2): raise ValueError('UART: unsupported F81439 test mode/wires')
                elif d.get('interface')=='switchable':
                    if 'mode_gpio' not in t: raise ValueError(f'UART: missing board mode GPIOs for {name}')
                elif d.get('interface',mode)!=mode: raise ValueError(f'UART: interface mismatch for {name}')
    from stress_config import settings
    settings(data)
    from onoff_config import settings as onoff_settings
    onoff=onoff_settings(data)
    if any(n not in scripts() for n in onoff["Items"]): raise ValueError("OnOff.Items: missing test script")
    return data
def manual_state():
    p=BASE/'manual.json'
    if not p.exists(): return {'status':'IDLE'}
    s=json.loads(p.read_text())
    if s.get('status') in ('QUEUED','RUNNING','STOPPING') and s.get('boot_id')!=power.boot_id(): s['status']='INTERRUPTED'
    return s
def manual_progress(m):
    """Snapshot for a single run. Old v1.0 records without progress remain readable."""
    if not m.get('run'): return {}
    p=Path(m['run'])/'progress.json'
    if not p.exists(): return {}
    data=json.loads(p.read_text())
    if data.get('version')!=1: raise ValueError('Unsupported manual progress version')
    if m.get('status') in ('INTERRUPTED','ERROR') and data.get('status')=='RUNNING':
        item=data.get('current_item')
        if item in data['items']: data['items'][item]['status']=m['status']
        data.update(status=m['status'],current_item=None)
    return data

def busy(): return manual_state().get('status') in ('QUEUED','RUNNING','STOPPING')
def save(s):
    if s.get('run'):
        power.write_json(Path(s['run'])/'run.json',s)
    power.write_json(BASE/'manual.json',s)
def idle(s):
    if s['enabled'] or busy() or power.stress_busy(): raise ValueError('Stop active Power Cycle / Loop / Stress Test first')
_NO_EXPECTATION=object()
def save_config(text, expected=_NO_EXPECTATION):
    """Validate and atomically replace the canonical active profile under the state lock."""
    data=validate(json.loads(text))
    with power.locked() as s:
        idle(s)
        current=CONFIG.read_text() if CONFIG.exists() else None
        if expected is not _NO_EXPECTATION and current!=expected:
            raise ValueError('Active configuration changed externally. Reload before applying.')
        if current is not None:
            shutil.copy2(CONFIG,CONFIG.with_suffix('.json.bak'))
        power.write_json(CONFIG,data)
    return data

def read_profile(path):
    """Return the exact reviewed text and validated data; never write to the source."""
    text=Path(path).read_text(encoding='utf-8-sig')
    return text,validate(json.loads(text))

def start(items,loops,timeout):
    if loops<0 or loops>1000000 or not 1<=timeout<=86400: raise ValueError('Invalid count or timeout')
    with power.locked() as s:
        idle(s); data=validate(json.loads(CONFIG.read_text()))
        # Preserve the previous v1.1 run metadata before replacing the current pointer.
        previous=manual_state()
        if previous.get('run') and Path(previous['run']).is_dir() and not (Path(previous['run'])/'run.json').exists():
            power.write_json(Path(previous['run'])/'run.json',previous)
        if not items or len(set(items))!=len(items) or any(n not in scripts() or n not in data['Test_items'] for n in items): raise ValueError('Select valid tests')
        # OnOff settings apply only to the saved board config, not this manual run.
        # Validate the selected Order independently without altering the saved file.
        data['Order']=items; data.pop('OnOff',None); validate(data)
        run=BASE/'manual-runs'/uuid.uuid4().hex; run.mkdir(parents=True)
        power.write_json(run/'config.json',data)
        save(dict(status='QUEUED',boot_id=power.boot_id(),run=str(run),items=items,loops=loops,timeout=timeout,start=power.now()))
    try: power.ctl('start','--no-block',SERVICE)
    except Exception:
        with power.locked(): m=manual_state(); m['status']='ERROR'; save(m)
        raise
def run():
    with power.locked() as s:
        m=manual_state()
        if m['status']!='QUEUED': return
        if s['enabled'] or power.stress_busy(): m['status']='ERROR'; save(m); return
        m['status']='RUNNING'; save(m)
    p=Path(m['run']); rc=125
    try:
        with (p/'console.log').open('wb') as log:
            rc=subprocess.run(['/bin/bash',str(HERE/'looptest.sh'),str(m['loops']),str(p/'config.json')],cwd=HERE,env=dict(os.environ,RCD_ITEM_TIMEOUT=str(m['timeout']),RCD_PROGRESS_FILE=str(p/'progress.json'),DEBUG='1',TERM='dumb'),stdin=subprocess.DEVNULL,stdout=log,stderr=subprocess.STDOUT).returncode
    finally:
        with power.locked():
            x=manual_state()
            if x.get('run')==m['run'] and x['status']=='RUNNING':
                archive_item_logs(x)
                x.update(status={0:'PASS',1:'FAIL',130:'INTERRUPTED'}.get(rc,'ERROR'),exit_code=rc,end=power.now()); save(x)
    return rc
def stop():
    with power.locked():
        m=manual_state()
        if not busy(): return
        m['status']='STOPPING'; save(m)
    power.ctl('stop',SERVICE)
    with power.locked():
        m=manual_state(); archive_item_logs(m); m.update(status='INTERRUPTED',end=power.now()); save(m)
def archive_item_logs(m):
    if m.get('run') and (HERE/'output'/'console').is_dir():
        # copy only if this looptest actually initialized its output for this run
        p=HERE/'output'/'LoopTest.txt'
        if not p.exists(): return
        with p.open(errors='replace') as f: prefix=f.read(4096)
        if f"Config: {m['run']}/config.json" in prefix:
            shutil.copytree(HERE/'output'/'console',Path(m['run'])/'item-logs',dirs_exist_ok=True)

def reconcile():
    with power.locked():
        m=manual_state()
        if m.get('status') in ('QUEUED','RUNNING'):
            archive_item_logs(m); m.update(status='INTERRUPTED',end=power.now()); save(m)
def main():
    p=argparse.ArgumentParser(); sub=p.add_subparsers(dest='cmd',required=True)
    a=sub.add_parser('start'); a.add_argument('--items',required=True); a.add_argument('--loops',type=int,default=1); a.add_argument('--timeout',type=int,default=300)
    for n in ('run','stop','status','reconcile'): sub.add_parser(n)
    a=sub.add_parser('validate'); a.add_argument('--config',type=Path,default=CONFIG)
    a=p.parse_args()
    if os.geteuid()!=0: p.error('Run as root')
    try:
        if a.cmd=='start': start(a.items.split(','),a.loops,a.timeout)
        elif a.cmd=='run': return run() or 0
        elif a.cmd=='stop': stop()
        elif a.cmd=='reconcile': reconcile()
        elif a.cmd=='validate': validate(json.loads(a.config.read_text())); print(f'Configuration OK: {a.config}')
        else: print(json.dumps(manual_state(),indent=2))
    except Exception as e: print('ERROR:',e,file=sys.stderr); return 1
    return 0
if __name__=='__main__': sys.exit(main())
