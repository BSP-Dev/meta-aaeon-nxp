#!/bin/bash
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")" && pwd)
[[ $EUID -eq 0 ]] || { echo 'Run as root' >&2; exit 1; }
[[ $ROOT =~ ^/[a-zA-Z0-9_./-]+$ ]] || { echo 'Unsupported installation path' >&2; exit 1; }
for c in python3 systemctl sed install; do command -v "$c" >/dev/null || { echo "Missing: $c" >&2; exit 1; }; done
if systemctl is-active --quiet rcd-powercycle.service || systemctl is-active --quiet rcd-manual.service || systemctl is-active --quiet rcd-stress.service; then echo 'Stop active tests before installation'; exit 1; fi
python3 - "$ROOT" <<'PY'
import json,sys
from pathlib import Path
p=Path('/var/lib/rcd-powercycle/state.json')
if p.exists() and json.loads(p.read_text()).get('enabled'): sys.exit('Disarm power-cycle test before installation')
PY
chmod +x "$ROOT"/*.sh "$ROOT"/test_scripts/*.sh "$ROOT"/test_scripts/*.py
install -d -m 0700 /var/lib/rcd-powercycle
for unit in rcd-powercycle.service rcd-manual.service rcd-stress.service; do
 sed "s|@RCD_ROOT@|$ROOT|g" "$ROOT/systemd/$unit" > "/etc/systemd/system/$unit"
done
systemctl daemon-reload
systemctl enable rcd-powercycle.service
# Manual tests only start on explicit request, never on boot.
echo 'Installed all three services. No tests armed or started.'
