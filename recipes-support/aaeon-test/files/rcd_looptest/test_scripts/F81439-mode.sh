#!/bin/bash
# Hold the GPIOs that select the UART mode while a test command runs.
# Without -- COMMAND, hold in foreground until Ctrl+C. GPIO state after release is not guaranteed.
# Usage: F81439-mode.sh DEV MODE [CONFIG.json] [--peer DEV] [-- COMMAND ...]
#        F81439-mode.sh --test-index INDEX MODE CONFIG.json -- COMMAND ...
# Requires Python 3 and libgpiod CLI tools (v1 or v2).
exec python3 - "$@" <<'PY'
import json
import os
import re
import shutil
import signal
import subprocess
import sys
import time

# Preserve original board mapping, including RS485 mode 6 (not mode 3).
MODES = {'232': (0, 0, 1), '422': (0, 0, 0), '485': (1, 1, 0)}
MODE_NUM = {'232': 1, '422': 0, '485': 6}
USAGE = ('Usage: F81439-mode.sh DEV MODE [CONFIG.json] [--peer DEV] [-- COMMAND ...]\n'
         '       F81439-mode.sh --test-index INDEX MODE CONFIG.json -- COMMAND ...')
SET_FAIL = 70
HOLD_FAIL = 71

class Interrupted(Exception):
    def __init__(self, sig):
        self.sig = sig


def on_signal(sig, frame):
    raise Interrupted(sig)


def log(msg):
    print(msg, flush=True)


def stop(proc):
    if proc is None or proc.poll() is not None:
        return
    try:
        os.killpg(proc.pid, signal.SIGTERM)
        proc.wait(timeout=2)
    except subprocess.TimeoutExpired:
        os.killpg(proc.pid, signal.SIGKILL)
        proc.wait()
    except ProcessLookupError:
        proc.wait()


def parse_args(args):
    test_index = None
    if args[:1] == ['--test-index']:
        if len(args) < 6 or not args[1].isdigit() or args[4] != '--':
            raise ValueError(USAGE)
        test_index = int(args[1])
        args = [None, *args[2:]]
    if len(args) < 2:
        raise ValueError(USAGE)
    dev, mode = args[:2]
    mode = mode.lower().removeprefix('rs') if hasattr(str, 'removeprefix') else re.sub(r'^rs', '', mode.lower())
    if mode not in MODES:
        raise ValueError('Unsupported mode: ' + mode)
    args = args[2:]
    config = 'defconfig.json'
    if args and not args[0].startswith('--'):
        config, args = args[0], args[1:]
    devices = [] if test_index is not None else [dev]
    while args and args[0] == '--peer':
        if len(args) < 2:
            raise ValueError('--peer requires a device')
        devices.append(args[1])
        args = args[2:]
    if args and (args[0] != '--' or len(args) < 2):
        raise ValueError('Expected -- COMMAND ...')
    return list(dict.fromkeys(devices)), mode, config, args[1:], test_index


def read_gpio_config(devices, mode, config):
    with open(config, encoding='utf-8') as stream:
        entries = json.load(stream)['Test_items']['UART']['devices']
    groups = {}
    claimed = set()
    for dev in devices:
        import stat
        if not stat.S_ISCHR(os.stat(dev).st_mode):
            raise ValueError('Not a character device: ' + dev)
        matches = [d for d in entries if d['name'] == dev]
        if len(matches) != 1 or matches[0].get('support_f81439') != 'y':
            raise ValueError('Expected one F81439 device definition: ' + dev)
        pins = matches[0].get('gpio')
        if not isinstance(pins, list) or len(pins) != 3:
            raise ValueError(dev + ': exactly 3 GPIOs required, ordered MODE_0, MODE_1, MODE_2')
        for idx, (pin, value) in enumerate(zip(pins, MODES[mode])):
            match = re.fullmatch(r'gpio(?:chip)?([0-9]+)\s+([0-9]+)', pin) if isinstance(pin, str) else None
            if not match:
                raise ValueError('Invalid GPIO: ' + repr(pin))
            chip, offset = map(int, match.groups())
            key = (chip, offset)
            if key in claimed:
                raise ValueError('Duplicate/shared F81439 GPIO in selected endpoints: ' + str(key))
            claimed.add(key)
            groups.setdefault(chip, {})[offset] = value
            log(f'[INFO] {dev} MODE_{idx}: gpiochip{chip} {offset}={value}')
    return groups


def read_test_gpio_config(test_index, mode, config):
    with open(config, encoding='utf-8') as stream:
        tests = json.load(stream)['Test_items']['UART']['test']
    if test_index >= len(tests) or tests[test_index]['mode'] != mode:
        raise ValueError(f'UART test {test_index} does not select RS{mode}')
    assignments = tests[test_index]['mode_gpio']
    if not isinstance(assignments, dict) or not assignments:
        raise ValueError('mode_gpio must contain at least one GPIO assignment')
    groups = {}
    for pin, value in assignments.items():
        match = re.fullmatch(r'gpiochip(0|[1-9][0-9]*) (0|[1-9][0-9]*)', pin)
        if not match or type(value) is not int or value not in (0, 1):
            raise ValueError(f'Invalid mode GPIO assignment: {pin}={value}')
        chip, offset = map(int, match.groups())
        groups.setdefault(chip, {})[offset] = value
        log(f'[INFO] RS{mode}: gpiochip{chip} {offset}={value}')
    return groups


def gpio_lines(chip, v2):
    cmd = ['gpioinfo', '-c', str(chip)] if v2 else ['gpioinfo', f'gpiochip{chip}']
    result = subprocess.run(cmd, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                            text=True, timeout=3, check=True)
    lines = {}
    for line in result.stdout.splitlines():
        match = re.match(r'^\s*line\s+(\d+)\s*:\s*(.*)$', line)
        if match:
            lines[int(match[1])] = match[2]
    return lines


def owns_line(line, consumer, v2):
    # v2: consumer="name"; v1: "gpioset" output active-high [used].
    return (bool(re.search(r'\boutput\b', line)) and
            (f'consumer="{consumer}"' in line or
             (v2 and re.search(r'\bconsumer=' + re.escape(consumer) + r'(?:\s|$)', line)) or
             (not v2 and re.search(r'"' + re.escape(consumer) + r'"\s+output\b', line))))


def main(args):
    holders = []
    child = None
    phase = 'setup'
    try:
        devices, mode, config, command, test_index = parse_args(args)
        if test_index is None:
            groups = read_gpio_config(devices, mode, config)
            description = f'F81439 mode {MODE_NUM[mode]}'
        else:
            groups = read_test_gpio_config(test_index, mode, config)
            description = 'board mode GPIOs'
        for tool in ('gpioset', 'gpioinfo'):
            if not shutil.which(tool):
                raise ValueError('Missing tool: ' + tool)
        helptext = subprocess.run(['gpioset', '--help'], stdout=subprocess.PIPE,
                                  stderr=subprocess.STDOUT, text=True, timeout=3).stdout
        if '--chip' in helptext and '--consumer' in helptext:
            v2 = True
        elif '--mode' in helptext:
            v2 = False
        else:
            raise ValueError('Unsupported gpioset CLI version')
        consumer = f'f81439-{os.getpid()}' if v2 else 'gpioset'
        # Reject busy lines before touching any pins. Kernel still arbitrates races.
        for chip, pins in groups.items():
            lines = gpio_lines(chip, v2)
            for offset in pins:
                if offset not in lines:
                    raise ValueError(f'GPIO gpiochip{chip}:{offset} not found')
                info = lines[offset]
                if '[used]' in info or 'consumer=' in info:
                    raise ValueError(f'GPIO gpiochip{chip}:{offset} already in use: {info}')
        log(f'[INFO] RS{mode}, {description}, libgpiod v{2 if v2 else 1}')
        # Request all selected lines of a single chip together, not one process per pin.
        # Cross-chip changes cannot be atomic; UART command starts only after all requests succeed.
        for chip, pins in groups.items():
            cmd = (['gpioset', '-c', str(chip), '-C', consumer] if v2 else
                   ['gpioset', '--mode=signal', f'gpiochip{chip}'])
            cmd += [f'{offset}={value}' for offset, value in pins.items()]
            proc = subprocess.Popen(cmd, stdin=subprocess.DEVNULL, start_new_session=True)
            holders.append(proc)
            deadline = time.monotonic() + 3
            while True:
                if proc.poll() is not None:
                    raise ValueError(f'gpioset gpiochip{chip} exited: {proc.returncode}')
                lines = gpio_lines(chip, v2)
                if all(owns_line(lines.get(offset, ''), consumer, v2) for offset in pins):
                    break
                if time.monotonic() >= deadline:
                    raise ValueError(f'GPIO request not confirmed on gpiochip{chip}')
                time.sleep(0.05)
        time.sleep(0.1)
        if any(p.poll() is not None for p in holders):
            raise ValueError('GPIO holder exited during setup')
        log('[OK] GPIO requests active; UART mode held until test ends')
        phase = 'hold'
        if command:
            child = subprocess.Popen(command, stdin=subprocess.DEVNULL, start_new_session=True)
        else:
            log('[INFO] Foreground hold; press Ctrl+C to release GPIOs.')
        while True:
            if any(p.poll() is not None for p in holders):
                raise ValueError('GPIO holder exited during test')
            if child is not None and child.poll() is not None:
                if any(p.poll() is not None for p in holders):
                    raise ValueError('GPIO holder exited during test')
                return child.returncode if child.returncode >= 0 else 128 - child.returncode
            time.sleep(0.05)
    except Interrupted as exc:
        log('[INFO] Interrupted; stopping test and releasing GPIOs')
        return 128 + exc.sig
    except (ValueError, KeyError, TypeError, OSError, subprocess.SubprocessError) as exc:
        log(f'[ERROR] UART mode GPIO {phase}: {exc}')
        return SET_FAIL if phase == 'setup' else HOLD_FAIL
    finally:
        # Stop test before releasing pins; ignore repeated interrupts during cleanup.
        for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
            signal.signal(sig, signal.SIG_IGN)
        stop(child)
        for proc in reversed(holders):
            stop(proc)
        if holders:
            log('[INFO] UART mode GPIOs released; post-release pin state is board-dependent')


if __name__ == '__main__':
    if sys.argv[1:] in (['-h'], ['--help']):
        log(USAGE)
        sys.exit(0)
    for sig in (signal.SIGINT, signal.SIGTERM, signal.SIGHUP):
        signal.signal(sig, on_signal)
    sys.exit(main(sys.argv[1:]))
PY
