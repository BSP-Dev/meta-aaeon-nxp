#!/usr/bin/env python3
"""Exercise LED test retries and cleanup using a mock MCU command."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest


SCRIPT = Path(__file__).resolve().parents[1] / 'test_scripts' / 'LED-test.sh'
MCU = '''#!/usr/bin/env python3
import json, os, sys
from pathlib import Path

state = Path(os.environ['MOCK_STATE'])
calls = json.loads(state.read_text())
args = sys.argv[1:]
calls.append(args)
state.write_text(json.dumps(calls))
mode = os.environ['MOCK_MODE']
firmware = args == ['-f']
if firmware:
    if mode == 'firmware_persistent' or (mode == 'firmware_once' and calls.count(args) == 1):
        print('get firmware version\\nError : Output Error\\nFAIL')
        sys.exit(1)
    print('firmware version: 5.2')
else:
    assert args[:3] == ['-c', '0', '-i'] and args[4] == '-v'
    if args[-1] == '1' and args[3] == '1':
        if mode == 'control_persistent' or (mode == 'control_once' and calls.count(args) == 1):
            print('Error : Input Error\\nFAIL')
            sys.exit(0 if mode == 'control_once' else 1)
    if mode == 'invalid_command' and args[-1] == '1':
        print('Invalid command\\nFAIL')
        sys.exit(1)
    if mode == 'timeout_once' and args[-1] == '1' and calls.count(args) == 1 and args[3] == '1':
        sys.exit(124)
'''


class LEDTest(unittest.TestCase):
    def run_case(self, mode, result):
        with tempfile.TemporaryDirectory() as tmp:
            directory = Path(tmp)
            state = directory / 'calls.json'
            state.write_text('[]')
            config = directory / 'defconfig.json'
            config.write_text(json.dumps({'Test_items': {'LED': {'controller': 'm0cli'}}}))
            for name, body in [('m0cli', MCU), ('sleep', '#!/bin/sh\nexit 0\n')]:
                path = directory / name
                path.write_text(body)
                path.chmod(0o755)
            env = dict(os.environ, PATH=f'{tmp}:{os.environ["PATH"]}',
                       MOCK_STATE=str(state), MOCK_MODE=mode)
            run = subprocess.run(['bash', str(SCRIPT), '1', str(config)],
                                 cwd=tmp, env=env, text=True, capture_output=True, timeout=30)
            self.assertEqual(run.returncode, result, run.stdout + run.stderr)
            log = (directory / 'output/led/loop_1_led.log').read_text()
            self.assertIn('LED [PASS]' if result == 0 else 'LED [FAIL]', log)
            return json.loads(state.read_text()), log

    def test_normal(self):
        calls, log = self.run_case('normal', 0)
        self.assertEqual(len(calls), 37)
        self.assertNotIn('[WARN]', log)

    def test_firmware_recovers(self):
        calls, log = self.run_case('firmware_once', 0)
        self.assertEqual(calls.count(['-f']), 2)
        self.assertIn('retry 1/2', log)

    def test_firmware_persistent_failure(self):
        calls, log = self.run_case('firmware_persistent', 1)
        self.assertEqual(calls, [['-f']] * 3)
        self.assertIn('Could not read MCU firmware', log)

    def test_control_recovers_even_if_cli_returns_zero(self):
        calls, log = self.run_case('control_once', 0)
        self.assertEqual(len(calls), 38)
        self.assertIn('retry 1/2', log)

    def test_control_timeout_recovers(self):
        calls, log = self.run_case('timeout_once', 0)
        self.assertEqual(len(calls), 38)
        self.assertIn('exit=124', log)

    def test_persistent_control_failure_cleans_up(self):
        calls, log = self.run_case('control_persistent', 1)
        self.assertEqual(calls.count(['-c', '0', '-i', '1', '-v', '1']), 3)
        self.assertEqual([call[3] for call in calls if call[-1] == '0'],
                         ['1', '2', '3', '4', '5', '6'])
        self.assertIn('MCU LED 1 could not be set', log)

    def test_invalid_command_fails_without_retry(self):
        calls, log = self.run_case('invalid_command', 1)
        self.assertEqual(calls.count(['-c', '0', '-i', '1', '-v', '1']), 1)
        self.assertNotIn('retry', log)


if __name__ == '__main__':
    unittest.main(verbosity=2)
