#!/bin/bash
# Read-only dependency/config check for the full GUI suite, plus optional legacy workflow.
set -uo pipefail
cd -- "$(dirname -- "$0")/test_scripts" || exit 2
bad=0; legacy=0
case ${1:-} in --legacy) legacy=1;; '') ;; *) echo 'Usage: verify-rcd.sh [--legacy]'; exit 2;; esac
check() { local c; for c in "$@"; do if command -v "$c" >/dev/null; then printf '[OK] %s\n' "$c"; else printf '[MISSING] %s\n' "$c"; bad=1; fi; done; }
warn() { printf '[WARN] %s\n' "$*"; }
echo '--- Core, systemd, file and log tools ---'
check bash python3 systemctl flock jq timeout realpath readlink findmnt lsblk mount umount mountpoint mktemp awk grep sed tee date clear cat mkdir rm mv cp chmod install find xargs sort uniq wc cut tr head tail basename dirname sync stat sleep nproc free diff dd unzip
if [[ $EUID != 0 ]]; then warn 'GUI/controller need root; this check is read-only'; fi
if [[ -d /run/systemd/system ]]; then echo '[OK] systemd running'; else warn 'systemd not running; service execution not verified'; fi
if command -v python3 >/dev/null; then
 python3 - <<'PY' || bad=1
import sys, importlib
if sys.version_info<(3,9): raise SystemExit('[MISSING] Python 3.9 or newer')
print('[OK] Python',sys.version.split()[0])
failed=False
for n in ('fcntl','struct','termios','secrets','csv','json','subprocess','threading','argparse','pathlib','uuid','signal','datetime','shutil','tempfile','unittest','serial','gi','rcd_control','storage_test','rcd_history','history_gui','stress_config','onoff_config','rcd_stress','stress_gui','config_gui'):
 try: importlib.import_module(n); print('[OK] Python module',n)
 except Exception as e: print('[MISSING] Python module',n,':',e); failed=True
try:
 import gi
 gi.require_version('Gtk','3.0')
 from gi.repository import Gtk, Gdk, GLib, Pango
 print('[OK] GTK typelib',Gtk.get_major_version())
except Exception as e: print('[MISSING] GTK3 typelib:',e); failed=True
sys.exit(int(failed))
PY
 python3 - <<'PY' || bad=1
import json,rcd_control
try: rcd_control.validate(json.loads(rcd_control.CONFIG.read_text())); print('[OK] Configuration structure')
except Exception as e: raise SystemExit('[FAIL] Configuration: '+str(e))
PY
 python3 - <<'PY' || bad=1
from pathlib import Path
import ast
for p in Path('.').glob('*.py'): ast.parse(p.read_text(),filename=str(p))
print('[OK] Python syntax')
PY
fi
echo '--- All GUI-selectable I/O and Stress tools (not only Order) ---'
check sysbench bc ip ping ethtool hwclock fio aplay speaker-test stty cansend candump lspci tpm2_getrandom tpm2_selftest gpioinfo gpioset gpioget stress-ng
if command -v dhclient >/dev/null || command -v dhcpcd >/dev/null || command -v udhcpc >/dev/null; then echo '[OK] DHCP client'; else echo '[MISSING] dhclient/dhcpcd/udhcpc'; bad=1; fi
# Probe option support without starting workers or touching hardware.
if command -v stress-ng >/dev/null; then
 help=$(stress-ng --help 2>&1)
 for flag in --cpu --vm --vm-bytes --vm-keep --verify --timeout --metrics-brief --oomable; do
  if grep -q -- "$flag" <<< "$help"; then echo "[OK] stress-ng $flag"; else echo "[MISSING] stress-ng $flag"; bad=1; fi
 done
fi
if command -v date >/dev/null; then date -u -d '2026-01-01 00:00:00+00:00' +%s >/dev/null 2>&1 || { echo '[FAIL] date lacks required -d parsing'; bad=1; }; fi
if command -v hwclock >/dev/null; then h=$(hwclock --help 2>&1); for flag in --rtc --utc --noadjfile --show --systohc; do grep -q -- "$flag" <<< "$h" || { echo "[MISSING] hwclock $flag (util-linux hwclock required)"; bad=1; }; done; fi
if command -v timeout >/dev/null; then timeout --kill-after=1s 1s true >/dev/null 2>&1 || { echo "[FAIL] timeout lacks --kill-after"; bad=1; }; fi
if command -v lsblk >/dev/null; then lsblk -J --tree -o PATH,TYPE,FSTYPE,MAJ:MIN,RO >/dev/null 2>&1 || { echo '[FAIL] lsblk lacks JSON/required columns'; bad=1; }; fi
if [[ -r /proc/stat && -r /proc/meminfo ]] && grep -q '^MemAvailable:' /proc/meminfo; then echo '[OK] /proc CPU/memory telemetry'; else echo '[MISSING] /proc CPU/memory telemetry'; bad=1; fi
if compgen -G '/sys/devices/system/cpu/cpufreq/policy*/*cur_freq' >/dev/null; then echo '[OK] CPU frequency sysfs nodes'; else warn 'CPU frequency not exposed; displayed N/A'; fi
if command -v python3 >/dev/null; then
 python3 - <<'PYCHECK'
import rcd_stress
try:
 data,_=rcd_stress.sample()
 for key,v in data['temperatures'].items():
  print('[INFO]' if v['limit_c'] is not None and v['celsius'] is not None else '[WARN]',key,v['type'],'temperature',v['celsius'],'trip 0/1',v['trips'],'stop limit',v['limit_c'])
 guarded,error=rcd_stress.thermal_guard(data)
 if error: print('[WARN]',error,'(Stress start blocked until resolved)')
except Exception as e: print('[WARN] Thermal telemetry:',e)
PYCHECK
fi
for f in *.sh ../*.sh; do bash -n "$f" || bad=1; done
if [[ -n ${WAYLAND_DISPLAY:-} && -n ${XDG_RUNTIME_DIR:-} ]]; then
 GDK_BACKEND=wayland python3 -c 'import gi; gi.require_version("Gtk","3.0"); from gi.repository import Gtk; assert Gtk.init_check()[0],"Wayland connection failed"; print("[OK] Wayland display connection")' || bad=1
else warn 'No active Wayland environment in shell; GTK display not checked'; fi
# Legacy factory tools are separate, not needed to run GUI. Never call gen_result or flash here.
echo '--- Optional original factory / PE workflow ---'
for c in sudo tput gzip xz blockdev sgdisk blkdiscard; do if command -v "$c" >/dev/null; then echo "[OK] $c"; elif (( legacy )); then echo "[MISSING] $c"; bad=1; else warn "$c absent (legacy workflow)"; fi; done
if command -v jq >/dev/null; then eeprom=$(jq -r '.EEPROM // empty' defconfig.json 2>/dev/null); if [[ -n $eeprom ]] && command -v "$eeprom" >/dev/null; then echo "[OK] EEPROM command $eeprom"; elif (( legacy )); then echo '[MISSING] board-specific EEPROM command for gen_result.sh'; bad=1; else warn 'Board-specific EEPROM command unavailable (gen_result.sh only)'; fi; fi
if (( bad )); then echo '[FAIL] Missing dependencies or invalid configuration'; else echo '[OK] Runtime dependency check complete (not hardware verification)'; fi
exit "$bad"
