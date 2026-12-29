#!/usr/bin/env python3
"""Stress-ng service controller with durable run metadata and sysfs telemetry."""
import argparse, csv, fcntl, json, os, shutil, signal, subprocess, sys, time, uuid
from pathlib import Path
import rcd_control as control
from stress_config import settings
power=control.power
SERVICE='rcd-stress.service'
ACTIVE=('QUEUED','RUNNING','STOPPING')
MIB=1024*1024

def base(): return power.STATE_DIR

def state():
    p=base()/'stress.json'
    s=json.loads(p.read_text()) if p.exists() else {'status':'IDLE'}
    if s.get('status') in ACTIVE and s.get('boot_id')!=power.boot_id(): s.update(status='INTERRUPTED',reason='Boot ID changed')
    return s

def save(s):
    if s.get('run'): power.write_json(Path(s['run'])/'run.json',s)
    power.write_json(base()/'stress.json',s)

def meminfo(proc=Path('/proc')):
    vals={}
    for line in (proc/'meminfo').read_text().splitlines():
        k,_,v=line.partition(':')
        if k in ('MemTotal','MemAvailable','SwapTotal','SwapFree'): vals[k]=int(v.split()[0])*1024
    if not vals.get('MemTotal') or 'MemAvailable' not in vals: raise ValueError('MemAvailable/MemTotal unavailable')
    return vals

def ram_budget(available,percent):
    reserve=max(256*MIB,(available+19)//20)
    size=min(available*percent//100,available-reserve)//MIB*MIB
    if size<16*MIB: raise ValueError('Insufficient available RAM (minimum 16 MiB plus reserve)')
    return size

def command(cfg,mem,cores):
    args=['stress-ng','--timeout',f"{cfg['Duration']}s",'--verify','--metrics-brief','--oomable']
    if cfg['CPU']:
        workers=cfg['CPU_Workers'] or cores
        if workers>cores: raise ValueError(f'CPU workers exceed available cores ({cores})')
        args+=['--cpu',str(workers)]
    if cfg['RAM']: args+=['--vm','1','--vm-bytes',str(ram_budget(mem['MemAvailable'],cfg['RAM_Percent'])//MIB)+'M','--vm-keep']
    return args

def read_int(p):
    try: return int(p.read_text().strip())
    except (OSError,ValueError): return None

def sample(previous=None,proc=Path('/proc'),sysroot=Path('/sys')):
    mem=meminfo(proc); counters=None; usage=None; freqs={}; temps={}
    try:
        ticks=[int(x) for x in (proc/'stat').read_text().splitlines()[0].split()[1:9]]
        counters=(sum(ticks),ticks[3]+ticks[4]);
        if previous and counters[0]>previous[0]: usage=round(max(0,min(100,100*(1-(counters[1]-previous[1])/(counters[0]-previous[0])))),1)
    except (OSError,ValueError,IndexError): pass
    for p in sorted((sysroot/'devices/system/cpu/cpufreq').glob('policy*')):
        value=read_int(p/'cpuinfo_cur_freq'); source='cpuinfo_cur_freq'
        if value is None: value=read_int(p/'scaling_cur_freq'); source='scaling_cur_freq'
        if value is not None and value>0:
            try: cores=(p/'related_cpus').read_text().strip()
            except OSError: cores='?'
            maximum=read_int(p/'cpuinfo_max_freq') or read_int(p/'scaling_max_freq')
            freqs[p.name]={'mhz':round(value/1000,1),'max_mhz':round(maximum/1000,1) if maximum and maximum>0 else None,'cores':cores,'source':source}
    for p in sorted((sysroot/'class/thermal').glob('thermal_zone*')):
        v=read_int(p/'temp')
        try: name=(p/'type').read_text().strip()
        except OSError: name=p.name
        trips=[]
        for i in (0,1):
            limit=read_int(p/f'trip_point_{i}_temp')
            if limit is None or not 0<limit<=200000: continue
            try: kind=(p/f'trip_point_{i}_type').read_text().strip()
            except OSError: kind='unknown'
            trips.append(dict(index=i,type=kind,celsius=limit/1000))
        chosen=min(trips,key=lambda x:x['celsius']) if trips else None
        temps[p.name]={'type':name,'celsius':round(v/1000,3) if v is not None and -40000<=v<=200000 else None,'trips':trips,'limit_c':chosen['celsius'] if chosen else None,'limit_trip':chosen['index'] if chosen else None,'limit_type':chosen['type'] if chosen else None}
    oom=None
    try:
        for line in (proc/'vmstat').read_text().splitlines():
            if line.startswith('oom_kill '): oom=int(line.split()[1]); break
    except (OSError,ValueError): pass
    return dict(time=power.now(),cpu_percent=usage,ram_total_mib=round(mem['MemTotal']/MIB),ram_available_mib=round(mem['MemAvailable']/MIB),ram_used_percent=round(100*(1-mem['MemAvailable']/mem['MemTotal']),1),swap_used_mib=round((mem.get('SwapTotal',0)-mem.get('SwapFree',0))/MIB),frequencies=freqs,temperatures=temps,oom_kill=oom),counters

def thermal_guard(data,required=None):
    """Compare every guarded zone with its own lowest valid trip 0/1."""
    zones=data.get('temperatures',{})
    guarded={k for k,v in zones.items() if v.get('limit_c') is not None and v.get('celsius') is not None}
    if required is not None and required-guarded:
        return guarded,'Thermal monitoring lost: '+', '.join(sorted(required-guarded))
    if not guarded: return guarded,'Thermal guard unavailable: no readable zone with valid trip 0/1'
    unreadable=[k for k,v in zones.items() if v.get('limit_c') is not None and v.get('celsius') is None]
    if unreadable: return guarded,'Thermal monitoring unreadable: '+', '.join(sorted(unreadable))
    for k in sorted(guarded):
        v=zones[k]
        if v['celsius']>=v['limit_c']:
            return guarded,f"Thermal limit reached: {k} ({v['type']}) {v['celsius']:.1f} >= {v['limit_c']:.1f} °C (trip {v['limit_trip']}, {v['limit_type']})"
    return guarded,None

def start():
    with power.locked() as p:
        control.idle(p)
        cfg=settings(control.validate(json.loads(control.CONFIG.read_text())))
        if not shutil.which('stress-ng'): raise ValueError('stress-ng missing')
        command(cfg,meminfo(),len(os.sched_getaffinity(0)))
        previous=state()
        if previous.get('status')=='INTERRUPTED' and previous.get('reason')=='Boot ID changed' and previous.get('run'):
            previous['end']=None; save(previous)
        run=base()/'stress-runs'/uuid.uuid4().hex; run.mkdir(parents=True)
        power.write_json(run/'config.json',json.loads(control.CONFIG.read_text()))
        save(dict(status='QUEUED',boot_id=power.boot_id(),run=str(run),config=cfg,start=power.now(),elapsed=0))
    try: power.ctl('start','--no-block',SERVICE)
    except Exception:
        with power.locked(): s=state(); s.update(status='ERROR',reason='Service start failed',end=power.now()); save(s)
        raise

def stop():
    with power.locked():
        s=state()
        if s['status'] not in ACTIVE: return
        s['status']='STOPPING'; save(s)
    power.ctl('stop',SERVICE)
    reconcile()

def reconcile():
    with power.locked():
        s=state()
        if s['status'] in ACTIVE:
            s.update(status='INTERRUPTED',reason='Service stopped',end=power.now()); save(s)

def run():
    Path('/run/lock').mkdir(parents=True,exist_ok=True)
    with open('/run/lock/rcd-hardware.lock','a') as hw:
        try: fcntl.flock(hw,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            with power.locked():
                s=state()
                if s['status']=='QUEUED': s.update(status='ERROR',reason='Hardware lock busy',end=power.now()); save(s)
            return 2
        return run_locked()

def run_locked():
    with power.locked() as p:
        s=state()
        if s['status']!='QUEUED': return 0
        if p['enabled'] or control.busy(): s.update(status='ERROR',reason='Another test active',end=power.now()); save(s); return 2
        s['status']='RUNNING'; save(s)
    run=Path(s['run']); cfg=s['config']; child=None; stop_requested=False; outcome='ERROR'; reason=''; rc=None; elapsed=0; peak=None; prev=None; oom0=None
    def on_signal(*_):
        nonlocal stop_requested
        stop_requested=True
    old={sig:signal.signal(sig,on_signal) for sig in (signal.SIGTERM,signal.SIGINT)}
    t=time.monotonic()
    try:
        args=command(cfg,meminfo(),len(os.sched_getaffinity(0)))
        s['command']=args; s['ram_target_mib']=int(args[args.index('--vm-bytes')+1][:-1]) if cfg['RAM'] else 0
        initial,prev=sample(); oom0=initial['oom_kill']
        guarded,thermal_error=thermal_guard(initial)
        if thermal_error: raise ValueError(thermal_error)
        s['guarded_zones']=sorted(guarded)
        s['initial_thermal']=initial['temperatures']
        with power.locked():
            if state()['status']!='RUNNING' or stop_requested: raise InterruptedError('Stopped before launch')
            save(s)
        with (run/'stress.log').open('wb') as log, (run/'telemetry.csv').open('w',newline='') as f:
            w=csv.writer(f); w.writerow(['time','elapsed_s','cpu_percent','ram_used_percent','ram_available_mib','swap_used_mib','max_temp_c','frequencies_json','temperatures_json'])
            child=subprocess.Popen(args,stdout=log,stderr=subprocess.STDOUT,stdin=subprocess.DEVNULL,start_new_session=True)
            t=time.monotonic(); next_sample=t
            while True:
                elapsed=round(time.monotonic()-t,1); rc=child.poll()
                if stop_requested: outcome,reason='INTERRUPTED','User/service stop'; break
                if time.monotonic()>=next_sample or rc is not None:
                    v,prev=sample(prev); temps=[x['celsius'] for x in v['temperatures'].values() if x.get('celsius') is not None]; temp=max(temps) if temps else None
                    if temp is not None: peak=temp if peak is None else max(peak,temp)
                    v.update(elapsed=elapsed,peak_temp_c=peak)
                    power.write_json(run/'telemetry.json',v)
                    w.writerow([v['time'],elapsed,v['cpu_percent'],v['ram_used_percent'],v['ram_available_mib'],v['swap_used_mib'],temp,json.dumps(v['frequencies']),json.dumps(v['temperatures'])]); f.flush()
                    next_sample=time.monotonic()+cfg['Sample_Interval']
                    now_guarded,thermal_error=thermal_guard(v,guarded)
                    if thermal_error: outcome,reason='FAIL',thermal_error; break
                    guarded |= now_guarded
                    if v['ram_available_mib']<128: outcome,reason='FAIL','Low available RAM (<128 MiB)'; break
                    if oom0 is not None and v['oom_kill'] is not None and v['oom_kill']>oom0: outcome,reason='FAIL','System OOM kill observed'; break
                if rc is not None:
                    outcome='PASS' if rc==0 and elapsed>=cfg['Duration']-1 else 'FAIL'; reason='Completed' if outcome=='PASS' else f'Stress-ng exit {rc} / early termination'; break
                if elapsed>cfg['Duration']+30: outcome,reason='FAIL','Stress-ng termination timeout'; break
                time.sleep(.2)
    except InterruptedError as e: outcome,reason='INTERRUPTED',str(e)
    except Exception as e: outcome,reason='ERROR',str(e)
    finally:
        if child is not None:
            if child.poll() is None:
                try: os.killpg(child.pid,signal.SIGTERM)
                except ProcessLookupError: pass
                try: child.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    try: os.killpg(child.pid,signal.SIGKILL)
                    except ProcessLookupError: pass
                    child.wait()
            rc=child.returncode
        with power.locked():
            latest=state()
            if latest.get('run')==s['run']:
                if latest['status']=='STOPPING' or stop_requested: outcome,reason='INTERRUPTED','User/service stop'
                s.update(status=outcome,reason=reason,end=power.now(),elapsed=elapsed,exit_code=rc,peak_temp_c=peak); save(s)
        for sig,handler in old.items(): signal.signal(sig,handler)
    return 0 if outcome in ('PASS','INTERRUPTED') else 1

def main():
    p=argparse.ArgumentParser(); p.add_argument('command',choices=['start','stop','run','status','reconcile']); a=p.parse_args()
    if os.geteuid()!=0: p.error('Run as root')
    try:
        if a.command=='status': print(json.dumps(state(),indent=2)); return 0
        return globals()[a.command]() or 0
    except Exception as e: print('ERROR:',e,file=sys.stderr); return 1
if __name__=='__main__': sys.exit(main())
