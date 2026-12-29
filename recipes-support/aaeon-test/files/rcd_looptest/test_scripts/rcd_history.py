#!/usr/bin/env python3
"""Read-only historical reports for RCD. No hardware or controller actions."""
import datetime
import json
import re
from pathlib import Path

BASE = Path('/var/lib/rcd-powercycle')
HERE = Path(__file__).resolve().parent
ANSI = re.compile(r'\x1b\[[0-?]*[ -/]*[@-~]')
ITEM = r'[A-Za-z0-9_]+'
BUSY = {'RUNNING', 'QUEUED', 'STOPPING'}


def read_json(path, warnings=None):
    try:
        data = json.loads(path.read_text())
        if not isinstance(data, dict):
            raise ValueError('expected JSON object')
        return data
    except FileNotFoundError:
        return {}
    except (OSError, ValueError) as e:
        if warnings is not None:
            warnings.append(f'{path.name}: {e}')
        return {}


def stamp(path):
    try:
        return path.stat().st_mtime
    except OSError:
        return 0


def timestamp(value):
    try:
        return datetime.datetime.fromisoformat(value).timestamp()
    except (ValueError, TypeError, OverflowError):
        return 0


def display_time(value):
    return datetime.datetime.fromtimestamp(value).astimezone().strftime('%Y-%m-%d %H:%M:%S') if value else 'Unknown'


def reference(path):
    """Only use a recorded Config line for matching manual and CLI copies."""
    try:
        with path.open(errors='replace') as f:
            for line in f.read(8192).splitlines():
                if line.startswith('Config: '):
                    return line[8:].strip()
    except OSError:
        pass
    return ''


def get_dirs(path, pattern):
    return sorted(p for p in path.glob(pattern) if p.is_dir() and not p.is_symlink())


def entry(kind, path, label, when, **extra):
    return dict(key=f'{kind}:{path}', kind=kind, path=path, label=label,
                when=when, **extra)


def catalog(base=BASE, here=HERE):
    base, here = Path(base), Path(here)
    entries = []
    manual = read_json(base/'manual.json')
    manual_runs = get_dirs(base/'manual-runs', '*')
    known = {str(p/'config.json'): p for p in manual_runs}
    copies = {}
    outputs = [here/'output'] + [p/'output' for p in get_dirs(here/'output_history','*')]
    for p in outputs:
        ref = reference(p/'LoopTest.txt')
        if ref in known:
            copies.setdefault(known[ref], p)
            continue
        if (p/'progress.json').is_file() or (p/'LoopTest.txt').is_file():
            entries.append(entry('CLI Loop',p,'Current output' if p==here/'output' else p.parent.name,
                                 stamp(p/'progress.json') or stamp(p/'LoopTest.txt'), current=p==here/'output'))
        elif any(p.glob('*/*.log')):
            entries.append(entry('CLI Loop',p,('Current output' if p==here/'output' else p.parent.name)+' (raw logs)',stamp(p),current=p==here/'output'))
    for p in manual_runs:
        meta = read_json(p/'run.json')
        if str(p)==manual.get('run'):
            meta = manual
        when = timestamp(meta.get('start')) or stamp(p/'config.json') or stamp(p)
        entries.append(entry('I/O Loop',p,p.name[:12],when,meta=meta,copy=copies.get(p)))
    current_stress=read_json(base/'stress.json')
    for p in get_dirs(base/'stress-runs','*'):
        meta=read_json(p/'run.json')
        if str(p)==current_stress.get('run'): meta=current_stress
        entries.append(entry('Stress Test',p,p.name[:12],timestamp(meta.get('start')) or stamp(p),meta=meta))
    for p in [base] + get_dirs(base/'archive','*'):
        state = read_json(p/'state.json')
        if not (p/'logs').is_dir() and not state.get('count'):
            continue
        current = p==base
        when = timestamp((state.get('last') or {}).get('end')) or timestamp((state.get('last') or {}).get('start')) or stamp(p/'state.json') or stamp(p/'logs')
        entries.append(entry('Power Cycle',p,'Current counters' if current else 'Reset archive '+p.name[:8],when,current=current))
    return sorted(entries,key=lambda e:(e['when'],e['key']),reverse=True)


def row():
    return dict(passed=0,failed=0,interrupted=0,last_loop=None,last_result=None,exit_code=None)


def count(value):
    return value if type(value) is int and value>=0 else None


def record(rows, name, index, result, rc=None):
    r=rows.setdefault(name,row())
    if result=='PASS': r['passed']+=1
    elif result in ('FAIL','TIMEOUT'): r['failed']+=1
    elif result=='INTERRUPTED': r['interrupted']+=1
    if r['last_loop'] is None or index>=r['last_loop']:
        r.update(last_loop=index,last_result=result,exit_code=rc)


def legacy(path, warnings):
    """Parse only explicit item/loop result markers from original LoopTest.txt format."""
    rows={}; loops={}; seen=set(); current=None; completed_marker=None; stopped=False
    if not path or not path.is_file():
        warnings.append('No structured progress or recognized loop summary log.')
        return dict(items=rows,status='UNKNOWN',completed=None,passed=None,failed=None,target=None)
    with path.open(errors='replace') as f:
        for raw in f:
            line=ANSI.sub('',raw).strip()
            m=re.fullmatch(r'LOOP_TIME:\s*(\d+)',line)
            if m: current=int(m[1]); continue
            m=re.fullmatch(r'\[LOOP (\d+)\]\s*=>\s*(PASS|FAIL)',line,re.I)
            if m:
                loops[int(m[1])]=m[2].upper(); continue
            m=re.fullmatch(r'\[('+ITEM+r')\]\s+PASS',line,re.I)
            result='PASS'; rc=0
            if not m:
                m=re.fullmatch(r'\*\s*\[('+ITEM+r')\]\s+FAIL:\s*cnt=\d+\s+errno:(-?\d+)',line,re.I)
                if m:
                    rc=int(m[2]); result='TIMEOUT' if rc==124 else 'FAIL'
            if m and current is not None:
                key=(current,m[1])
                if key not in seen:
                    seen.add(key); record(rows,m[1],current,result,rc)
                else:
                    warnings.append('Duplicate item marker ignored.') if 'Duplicate item marker ignored.' not in warnings else None
                continue
            m=re.fullmatch(r'Completed loops:\s*(\d+)',line)
            if m: completed_marker=int(m[1])
            if line=='[STOPPED] Test interrupted': stopped=True
    done=len(loops); passed=sum(v=='PASS' for v in loops.values()); failed=done-passed
    if not loops: warnings.append('No explicit completed-loop result markers found.')
    status='INTERRUPTED' if stopped else ('FAIL' if failed else 'PASS') if completed_marker is not None and completed_marker==done and done else 'UNKNOWN'
    warnings.append('Legacy log: counts reflect explicit recorded results only; missing results are not counted as PASS.')
    return dict(items=rows,status=status,completed=done if loops else None,passed=passed if loops else None,failed=failed if loops else None,target=None)


def config_info(path, warnings):
    cfg=read_json(path,warnings)
    return cfg, cfg.get('Machine') if isinstance(cfg.get('Machine'),str) else 'Unknown'


def loop_report(e):
    p=e['path']; warnings=[]; meta=e.get('meta') or {}; copy=e.get('copy')
    cfg,machine=config_info(p/'config.json',warnings)
    progress=read_json(p/'progress.json',warnings)
    if progress.get('version')==1 and isinstance(progress.get('items'),dict):
        rows={}
        for name,r in progress['items'].items():
            if not isinstance(r,dict):
                warnings.append(f'{name}: invalid item record'); continue
            rows[name]=dict(passed=count(r.get('passed')),failed=count(r.get('failed')),interrupted=None,
                            last_loop=r.get('last_loop'),last_result=r.get('last_result'),exit_code=r.get('exit_code'))
            if r.get('status')=='INTERRUPTED': rows[name]['interrupted']=1
        result=dict(items=rows,status=progress.get('status','UNKNOWN'),completed=count(progress.get('completed_loops')),
                    passed=count(progress.get('passed_loops')),failed=count(progress.get('failed_loops')),target=count(progress.get('target_loops')))
        if result['status'] in BUSY:
            warnings.append('Saved progress was not finalized; recorded counts may be partial.')
            if meta.get('status') in ('INTERRUPTED','ERROR'):
                result['status']=meta['status']
                name=progress.get('current_item')
                if name in rows and meta['status']=='INTERRUPTED': rows[name]['interrupted']=1
            else: result['status']='UNFINALIZED'
    else:
        if progress: warnings.append('Unsupported progress format; trying legacy log.')
        source=p/'console.log' if (p/'console.log').is_file() else p/'LoopTest.txt'
        if not source.is_file() and copy: source=copy/'LoopTest.txt'
        result=legacy(source,warnings)
        if meta.get('status') in ('PASS','FAIL','ERROR','INTERRUPTED'): result['status']=meta['status']
        elif meta.get('status') in BUSY: result['status']='UNFINALIZED'
        if result['target'] is None: result['target']=count(meta.get('loops'))
    order=cfg.get('Order',[])
    if isinstance(order,list):
        for name in order:
            if isinstance(name,str) and name not in result['items']:
                result['items'][name]=dict(passed=None,failed=None,interrupted=None,last_loop=None,last_result=None,exit_code=None)
    if not cfg: warnings.append('Original configuration snapshot unavailable; current defconfig.json is not substituted.')
    result.update(machine=machine,warnings=warnings,config=cfg or None,started=meta.get('start'),ended=meta.get('end'),unit='Loops',source='progress.json' if progress.get('version')==1 and isinstance(progress.get('items'),dict) else 'Legacy log')
    return result


def power_report(e):
    p=e['path']; warnings=[]; state=read_json(p/'state.json',warnings); rows={}; cycles=[]; seen=set()
    for d in get_dirs(p/'logs','cycle_*'):
        r=read_json(d/'result.json',warnings)
        index=count(r.get('number'))
        if index is None or index in seen or d.name!=f'cycle_{index:06d}':
            warnings.append(f'{d.name}: missing or invalid result; not counted.'); continue
        seen.add(index); cycles.append(r)
        for name,v in (r.get('items') or {}).items() if isinstance(r.get('items'),dict) else []:
            if isinstance(v,dict):
                rc=v.get('exit_code'); res=v.get('result')
                if res=='FAIL' and rc==124: res='TIMEOUT'
                if res in ('PASS','FAIL','TIMEOUT','INTERRUPTED'): record(rows,name,index,res,rc)
        if r.get('result')=='INTERRUPTED' and isinstance(r.get('current_item'),str) and r['current_item'] not in (r.get('items') or {}):
            record(rows,r['current_item'],index,'INTERRUPTED')
    passed=sum(r.get('result')=='PASS' for r in cycles); failed=sum(r.get('result')=='FAIL' for r in cycles); interrupted=sum(r.get('result')=='INTERRUPTED' for r in cycles)
    # Counters are independent authoritative aggregates; per-item totals only use individual cycle records.
    total=count(state.get('count')); sp=count(state.get('passed')); sf=count(state.get('failed')); si=count(state.get('interrupted'))
    if total is not None and (total!=len(cycles) or (sp,sf,si)!=(passed,failed,interrupted)):
        warnings.append('State counters differ from available cycle files; item counts cover available files only.')
    if not cycles: warnings.append('No readable cycle result files; item totals unavailable.')
    status='ENABLED (saved)' if state.get('enabled') else 'STOPPED' if state else 'UNKNOWN'
    cfg,machine=config_info(p/('power-config.json' if e.get('current') else 'config.json'),warnings)
    if cfg: warnings.append('Power configuration is the last saved snapshot, not necessarily the configuration of every cycle.')
    else: warnings.append('Power configuration snapshot unavailable.')
    cycles.sort(key=lambda r:r['number'])
    return dict(items=rows,status=status,completed=(sp+sf if sp is not None and sf is not None else passed+failed if cycles else None),passed=sp if sp is not None else passed if cycles else None,failed=sf if sf is not None else failed if cycles else None,interrupted=si if si is not None else interrupted if cycles else None,total=total if total is not None else len(cycles) if cycles else None,target=count(state.get('target')),machine=machine,warnings=warnings,config=cfg or None,started=cycles[0].get('start') if cycles else None,ended=cycles[-1].get('end') if cycles else None,unit='Cycles',source='state.json + cycle result.json',cycles=cycles)


def stress_report(e):
    p=e['path']; warnings=[]; cfg,machine=config_info(p/'config.json',warnings); meta=e.get('meta') or read_json(p/'run.json',warnings); telemetry=read_json(p/'telemetry.json',warnings)
    status=meta.get('status','UNKNOWN'); status='UNFINALIZED' if status in BUSY else status
    settings=meta.get('config') or {}; name=' + '.join(n for n in ('CPU','RAM') if settings.get(n)) or 'Stress'
    completed=1 if status in ('PASS','FAIL') else 0 if status=='INTERRUPTED' else None
    passed=1 if status=='PASS' else 0 if completed is not None else None
    failed=1 if status=='FAIL' else 0 if completed is not None else None
    interrupted=1 if status=='INTERRUPTED' else 0 if completed is not None else None
    warnings.append(f"Combined stress result; elapsed {meta.get('elapsed',telemetry.get('elapsed','Unknown'))} s / {settings.get('Duration','Unknown')} s; peak {meta.get('peak_temp_c',telemetry.get('peak_temp_c'))} °C; allocation {meta.get('ram_target_mib','Unknown')} MiB; {meta.get('reason','')}. CPU/RAM individual PASS counts are not inferred.")
    return dict(items={name:dict(passed=passed,failed=failed,interrupted=interrupted,last_loop=1 if completed else None,last_result=status,exit_code=meta.get('exit_code'))},status=status,completed=completed,passed=passed,failed=failed,interrupted=interrupted,target=1,machine=machine,warnings=warnings,config=cfg or None,started=meta.get('start'),ended=meta.get('end'),unit='Runs',source='run.json + telemetry.json')

def report(e):
    if e['kind']=='Stress Test': return stress_report(e)
    return power_report(e) if e['kind']=='Power Cycle' else loop_report(e)


def log_paths(e, item=None):
    p=e['path']; paths=[]
    if e['kind']=='Stress Test':
        for f in (p/'stress.log',p/'telemetry.csv',p/'telemetry.json',p/'run.json'):
            if f.is_file(): paths.append((f.name,f))
    elif e['kind']=='Power Cycle':
        for d in reversed(get_dirs(p/'logs','cycle_*')):
            for f in sorted(d.glob('*.log')):
                if not item or f.stem==item: paths.append((f'{d.name} / {f.name}',f))
            if not item and (d/'result.json').is_file(): paths.append((f'{d.name} / result.json',d/'result.json'))
    else:
        for f in (p/'console.log',p/'LoopTest.txt',p/'fail_counter.log'):
            if f.is_file(): paths.append((f.name,f))
        base=p/'item-logs' if e['kind']=='I/O Loop' else p/'console'
        if not base.is_dir() and e.get('copy'): base=e['copy']/'console'
        for f in sorted(base.glob('*.log'),key=lambda x:(int(x.name.split('_')[0]) if x.name.split('_')[0].isdigit() else 0,x.name),reverse=True):
            if not item or f.stem.split('_',1)[-1]==item: paths.append((f.name,f))
        # Original CLI output stored per-item logs in output/<item>/loop_N_*.log.
        if e['kind']=='CLI Loop':
            for d in get_dirs(p,'*'):
                if d.name=='console' or (item and d.name.lower()!=item.lower()): continue
                for f in sorted(d.glob('*.log'),reverse=True): paths.append((f'{d.name}/{f.name}',f))
    return [(n,f) for n,f in paths if not f.is_symlink()]


def tail(path, size=65536):
    with path.open('rb') as f:
        f.seek(0,2); length=f.tell(); f.seek(max(0,length-size)); raw=f.read(size)
    return ('[Showing last 64 KiB]\n' if length>size else '')+ANSI.sub('',raw.decode(errors='replace'))
