#!/usr/bin/env python3
"""Persistent, one-pass-per-boot runner for rcd_looptest (systemd)."""
import argparse
import contextlib
import datetime
import fcntl
import json
import os
from pathlib import Path
import re
import signal
import subprocess
import sys
import tempfile
import time
import shutil
import uuid

HERE = Path(__file__).resolve().parent
STATE_DIR = Path('/var/lib/rcd-powercycle')
BOOT_ID = Path('/proc/sys/kernel/random/boot_id')
SERVICE = 'rcd-powercycle.service'


def now():
    return datetime.datetime.now().astimezone().isoformat(timespec='seconds')


def fresh():
    return dict(version=1, enabled=False, count=0, passed=0, failed=0,
                interrupted=0, last=None, options=None, target=None)


def fsync_dir(path):
    fd = os.open(path, os.O_RDONLY | os.O_DIRECTORY)
    try:
        os.fsync(fd)
    finally:
        os.close(fd)


def write_json(path, data):
    fd, tmp = tempfile.mkstemp(prefix='.state-', dir=path.parent)
    try:
        with os.fdopen(fd, 'w') as f:
            json.dump(data, f, indent=2)
            f.write('\n')
            f.flush()
            os.fsync(f.fileno())
        os.replace(tmp, path)
        fsync_dir(path.parent)
    finally:
        if os.path.exists(tmp):
            os.unlink(tmp)


def save(s):
    write_json(STATE_DIR / "state.json", s)
    if s["last"]:
        logs = STATE_DIR / "logs" / f"cycle_{s['last']['number']:06d}"
        logs.mkdir(parents=True, exist_ok=True)
        write_json(logs / "result.json", s["last"])


@contextlib.contextmanager
def locked():
    STATE_DIR.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (STATE_DIR / 'lock').open('a') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        p = STATE_DIR / 'state.json'
        s = json.loads(p.read_text()) if p.exists() else fresh()
        if s.get('version') != 1:
            raise ValueError('Unsupported state version')
        yield s


def ctl(*args):
    subprocess.run(['systemctl', *args], check=True)


def boot_id():
    return BOOT_ID.read_text().strip()


def positive(v):
    n = int(v)
    if n <= 0:
        raise argparse.ArgumentTypeError('must be greater than zero')
    return n


def nonnegative(v):
    n = int(v)
    if n < 0:
        raise argparse.ArgumentTypeError('must be zero or greater')
    return n


def validate(config, items):
    data = json.loads(Path(config).read_text())
    order = data.get('Order')
    if not isinstance(order, list) or not all(isinstance(x, str) for x in order):
        raise ValueError('config Order must be an array of test names')
    if not isinstance(data.get('Test_items'), dict):
        raise ValueError('config Test_items must be an object')
    if not items or len(items) != len(set(items)):
        raise ValueError('No test items or duplicate test names')
    for item in items:
        if not re.fullmatch(r'[A-Za-z0-9_]+', item) or item not in order:
            raise ValueError(f'Invalid test item or absent from Order: {item}')
        if not (HERE / f'{item}-test.sh').is_file():
            raise ValueError(f'Missing test script: {item}-test.sh (adjust --items or install script)')


def finish(s, outcome, reason=''):
    r = s['last']
    if r and r['result'] == 'RUNNING':
        s[{'PASS':'passed','FAIL':'failed','INTERRUPTED':'interrupted'}[outcome]] += 1
        r.update(result=outcome, end=now(), reason=reason, current_item=None)


def stress_busy():
    p = STATE_DIR / "stress.json"
    if not p.exists(): return False
    m = json.loads(p.read_text())
    return m.get("boot_id") == boot_id() and m.get("status") in ("QUEUED", "RUNNING", "STOPPING")

def manual_busy():
    p = STATE_DIR / 'manual.json'
    if not p.exists(): return False
    m = json.loads(p.read_text())
    return m.get('boot_id') == boot_id() and m.get('status') in ('QUEUED','RUNNING','STOPPING')


def reset():
    with locked() as s:
        if s['enabled'] or manual_busy() or stress_busy(): raise ValueError('Stop active tests before reset')
        if subprocess.run(['systemctl','is-active','--quiet',SERVICE]).returncode == 0:
            raise ValueError('Power-cycle service still active; stop it first')
        if s['last'] and s['last'].get('result') == 'RUNNING': finish(s,'INTERRUPTED','Reset after interruption'); save(s)
        archive = STATE_DIR / 'archive' / uuid.uuid4().hex
        archive.mkdir(parents=True)
        write_json(archive / 'state.json',s)
        if (STATE_DIR/'logs').exists(): shutil.move(str(STATE_DIR/'logs'),str(archive/'logs'))
        if (STATE_DIR/'power-config.json').exists(): shutil.copy2(STATE_DIR/'power-config.json',archive/'config.json')
        write_json(STATE_DIR/'state.json',fresh()); os.sync()
    print(f'Counters reset; previous records archived: {archive}')
    status()


def start(a):
    config = Path(a.config).expanduser().resolve(strict=True)
    data = json.loads(config.read_text())
    order = data.get('Order')
    if not isinstance(order, list) or not all(isinstance(x, str) for x in order):
        raise ValueError('config Order must be an array of test names')
    if a.items:
        requested = [x.strip() for x in a.items.split(',')]
        if len(requested) != len(set(requested)) or any(x not in order for x in requested):
            raise ValueError('--items must contain unique names from Order')
        items = [x for x in order if x in requested]
    else:
        items = [x for x in order if x not in ('CPU', 'RAM')]
    validate(config, items)
    ctl('is-enabled', '--quiet', SERVICE)
    with locked() as s:
        if manual_busy() or stress_busy():
            raise ValueError('Manual or stress test active. Stop it first.')
        if s['enabled']:
            raise ValueError('Test already enabled. Stop it before changing settings.')
        if s['last'] and s['last']['result'] == 'RUNNING':
            finish(s, 'INTERRUPTED', 'Previous run did not complete')
            s['last']['action'] = 'INTERRUPTED'
        s['enabled'] = True
        s['target'] = s['count'] + a.cycles if a.cycles is not None else None
        snapshot = STATE_DIR / 'power-config.json'
        write_json(snapshot, data)
        s['options'] = dict(mode=a.mode, config=str(snapshot), items=items,
                            settle=a.settle, delay=a.delay, timeout=a.timeout,
                            stop_on_fail=a.stop_on_fail)
        save(s)
    try:
        ctl('start', '--no-block', SERVICE)
    except Exception:
        with locked() as s:
            s['enabled'] = False
            save(s)
        raise
    print('Power cycle test enabled. Current boot runs only if not already counted.')
    status()


def status():
    with locked() as s:
        r = s['last'] or {}
        o = s['options'] or {}
        running = int(r.get('result') == 'RUNNING')
        print('========== RCD Power Cycle Test ==========')
        print(f"Status          : {'ENABLED' if s['enabled'] else 'STOPPED'}")
        print(f"Mode            : {o.get('mode', '-').upper()}")
        print(f"Boot Count      : {s['count']}")
        print(f"PASS            : {s['passed']}")
        print(f"FAIL            : {s['failed']}")
        print(f"INTERRUPTED     : {s['interrupted']}")
        print(f"RUNNING         : {running}")
        print(f"Target Count    : {s['target'] if s['target'] is not None else 'Unlimited'}")
        print(f"Last Result     : {r.get('result', '-')}")
        print(f"Last Start      : {r.get('start', '-')}")
        print(f"Last End        : {r.get('end', '-')}")
        print(f"Last Action     : {r.get('action', '-')}")
        print(f"Reason          : {r.get('reason', '-') or '-'}")
        print(f"I/O Items       : {', '.join(o.get('items', [])) or '-'}")
        print(f"Log Directory   : {STATE_DIR / 'logs'}")
        for name, result in r.get('items', {}).items():
            print(f"  {name:12} : {result['result']} (rc={result['exit_code']})")
        print('==========================================')


def stop():
    # Disarm before stopping the process, so a subsequent boot cannot restart testing.
    with locked() as s:
        s['enabled'] = False
        if s['last'] and s['last']['action'] in ('WAITING', 'NONE'):
            s['last']['action'] = 'STOPPED'
        save(s)
    ctl('stop', SERVICE)
    with locked() as s:
        finish(s, 'INTERRUPTED', 'Stopped by user')
        save(s)
    status()


def active(number):
    with locked() as s:
        return s['enabled'] and s['last'] is not None and s['last']['number'] == number


def wait_active(seconds, number):
    deadline = time.monotonic() + seconds
    while True:
        if not active(number):
            return False
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            return True
        time.sleep(min(1, remaining))


def test_item(item, number, o, log):
    env = dict(os.environ, DEBUG='1', TERM=os.environ.get('TERM') or 'dumb')
    cmd = ['/bin/bash', str(HERE / f'{item}-test.sh'), str(number), o['config']]
    print(f'[TEST] {item} (cycle {number})', flush=True)
    with log.open('wb') as f:
        f.write(f'[{now()}] {cmd!r}\n'.encode())
        f.flush()
        try:
            p = subprocess.Popen(cmd, cwd=HERE, env=env, stdin=subprocess.DEVNULL,
                                 stdout=f, stderr=subprocess.STDOUT, start_new_session=True)
            try:
                rc = p.wait(timeout=o['timeout'])
            except subprocess.TimeoutExpired:
                try:
                    os.killpg(p.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
                p.wait()
                rc = 124
                f.write(b'\n[ERROR] Test timeout\n')
        except OSError as e:
            rc = 125
            f.write(f'\n[ERROR] {e}\n'.encode())
        f.write(f'\n[{now()}] Exit code: {rc}\n'.encode())
        f.flush()
        os.fsync(f.fileno())
    # Some older scripts print FAIL but still return 0. Check explicit item result lines too.
    reported_fail = False
    marker = re.compile(r'^\s*' + re.escape(item) + r'\s*\[\s*FAIL(?:ED)?\s*\]\s*$', re.I)
    with log.open('r', errors='replace') as f:
        for line in f:
            line = re.sub(r'\x1b\[[0-?]*[ -/]*[@-~]', '', line)
            if marker.match(line):
                reported_fail = True
    result = 'PASS' if rc == 0 and not reported_fail else 'FAIL'
    print(f'[{result}] {item} (rc={rc})', flush=True)
    return result, rc


def run():
    Path('/run/lock').mkdir(parents=True,exist_ok=True)
    with open('/run/lock/rcd-hardware.lock','a') as hw:
        try: fcntl.flock(hw,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            with locked() as s:
                if s['enabled']: s['enabled']=False; save(s)
            raise ValueError('Another RCD hardware test is active; power cycle disarmed')
        return run_locked()

def run_locked():
    bid = boot_id()
    with locked() as s:
        if not s['enabled']:
            print('Power cycle test disabled.')
            return
        last = s['last']
        if last and last['boot_id'] == bid:
            print('Current boot already counted. No duplicate I/O test.')
            return
        if last and last['result'] == 'RUNNING':
            finish(s, 'INTERRUPTED', 'Boot changed before previous test completed')
            last['action'] = 'INTERRUPTED'
            save(s)
        if s['target'] is not None and s['count'] >= s['target']:
            s['enabled'] = False
            save(s)
            return
        o = s['options']
        s['count'] += 1
        number = s['count']
        s['last'] = dict(number=number, boot_id=bid, start=now(), end=None,
                         result='RUNNING', action='NONE', reason='', items={}, current_item=None)
        save(s)
    print(f'[BOOT] Count={number}, boot_id={bid}', flush=True)
    logs = STATE_DIR / 'logs' / f'cycle_{number:06d}'
    logs.mkdir(parents=True, exist_ok=True)
    if not wait_active(o['settle'], number):
        return
    try:
        validate(o['config'], o['items'])
        for item in o['items']:
            if not active(number):
                return
            with locked() as s:
                if not s['enabled']:
                    return
                s['last']['current_item'] = item
                save(s)
            result, rc = test_item(item, number, o, logs / f'{item}.log')
            with locked() as s:
                s['last']['items'][item] = dict(result=result, exit_code=rc)
                s['last']['current_item'] = None
                save(s)
    except Exception as e:
        with locked() as s:
            finish(s, 'FAIL', f'Runner error: {e}')
            s['enabled'] = False
            s['last']['action'] = 'STOPPED'
            save(s)
        raise
    with locked() as s:
        if not s['enabled']:
            return
        failed = any(x['result'] == 'FAIL' for x in s['last']['items'].values())
        finish(s, 'FAIL' if failed else 'PASS')
        if s['target'] is not None and number >= s['target']:
            s['enabled'] = False
            s['last'].update(action='STOPPED', reason='Target count reached')
        elif failed and o['stop_on_fail']:
            s['enabled'] = False
            s['last'].update(action='STOPPED', reason='Stop on failure')
        else:
            s['last']['action'] = 'WAITING'
        save(s)
    status()
    if not wait_active(o['delay'], number):
        return
    # Flush I/O logs and persistent counter before asking PID 1 for shutdown.
    os.sync()
    with locked() as s:
        if not s['enabled'] or s['last']['number'] != number:
            return
        s['last']['action'] = o['mode'].upper() + '_REQUESTED'
        save(s)
        try:
            ctl(o['mode'], '--no-block')
        except Exception:
            s['enabled'] = False
            s['last'].update(action='REQUEST_FAILED', reason='systemctl shutdown request failed')
            save(s)
            raise


def main():
    p = argparse.ArgumentParser(description=__doc__)
    sub = p.add_subparsers(dest='cmd', required=True)
    a = sub.add_parser('start', help='arm test and run current boot if not yet counted')
    a.add_argument('--mode', choices=['poweroff','reboot'], default='poweroff')
    a.add_argument('--cycles', type=positive, help='additional counted boots; default unlimited')
    a.add_argument('--config', default=str(HERE / 'defconfig.json'))
    a.add_argument('--items', help='comma-separated selection from config Order; default excludes CPU/RAM')
    a.add_argument('--settle', type=nonnegative, default=15, help='seconds after service starts')
    a.add_argument('--delay', type=nonnegative, default=10, help='seconds before shutdown')
    a.add_argument('--timeout', type=positive, default=300, help='per-item timeout in seconds')
    a.add_argument('--stop-on-fail', action='store_true')
    sub.add_parser('status')
    sub.add_parser('reset', help='archive old logs and zero counters (when stopped)')
    sub.add_parser('stop')
    sub.add_parser('run', help='internal systemd entry point')
    args = p.parse_args()
    if os.geteuid() != 0:
        p.error('Run as root')
    try:
        if args.cmd == 'start':
            start(args)
        else:
            {'status':status, 'stop':stop, 'run':run, 'reset':reset}[args.cmd]()
    except Exception as e:
        print(f'ERROR: {e}', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
