#!/bin/bash
# Integrated installer: Debian packages or Yocto runtime verification.
set -euo pipefail
ROOT=$(cd -- "$(dirname -- "$0")" && pwd); cd "$ROOT"
mode=install; packages=auto; autolaunch=0; legacy=0; weston_ini=''
while (($#)); do case "$1" in
 --check) mode=check;; --legacy) legacy=1;; --no-packages) packages=no;; --autolaunch) autolaunch=1;;
 --weston-ini) shift; weston_ini=${1:?missing weston.ini path};;
 --help|-h) echo 'Usage: bash setup.sh [--check] [--legacy] [--no-packages] [--autolaunch] [--weston-ini /path/to/weston.ini]'; exit 0;;
 *) echo "Unknown option: $1" >&2; exit 2;; esac; shift; done
if [[ $mode == install && $EUID != 0 ]]; then echo 'Run as root'; exit 1; fi
if [[ $mode == install ]]; then
 for u in rcd-powercycle.service rcd-manual.service rcd-stress.service; do
   if systemctl is-active --quiet "$u"; then echo "Stop $u before setup"; exit 1; fi
 done
fi
if [[ $mode == install && $packages == auto ]]; then
 . /etc/os-release
 if [[ ${ID:-} == debian || ${ID:-} == ubuntu || ${ID_LIKE:-} == *debian* ]] && command -v apt-get >/dev/null; then
   mapfile -t pkgs < <(sed -e 's/#.*//' -e '/^[[:space:]]*$/d' package_requirements.txt | sort -u)
   apt-get update
   # hwclock and DHCP package names vary by Debian/Ubuntu release.
   if apt-cache show util-linux-extra 2>/dev/null | grep '^Package:' >/dev/null; then pkgs+=(util-linux-extra); fi
   if ! command -v dhclient >/dev/null && ! command -v dhcpcd >/dev/null && ! command -v udhcpc >/dev/null; then
     if apt-cache show isc-dhcp-client 2>/dev/null | grep '^Package:' >/dev/null; then pkgs+=(isc-dhcp-client)
     elif apt-cache show dhcpcd-base 2>/dev/null | grep '^Package:' >/dev/null; then pkgs+=(dhcpcd-base)
     else pkgs+=(dhcpcd5); fi
   fi
   DEBIAN_FRONTEND=noninteractive apt-get install -y "${pkgs[@]}"
 else
   echo '[INFO] Yocto/non-Debian: no runtime package installation attempted. Add missing packages to BSP.'
 fi
fi
if (( legacy )); then bash verify-rcd.sh --legacy; else bash verify-rcd.sh; fi
[[ $mode == install ]] || exit 0
bash install-powercycle.sh
if (( autolaunch )); then
 if [[ -z $weston_ini ]]; then
   for f in /etc/xdg/weston/weston.ini /etc/weston.ini; do [[ ! -f $f ]] || { weston_ini=$f; break; }; done
 fi
 [[ -n $weston_ini && -f $weston_ini ]] || { echo 'No Weston config found; specify --weston-ini'; exit 1; }
 python3 - "$weston_ini" "$ROOT/test_scripts/powercycle-gui.sh" <<'PY'
import sys,re,os,tempfile,shutil
from pathlib import Path
p=Path(sys.argv[1]).resolve(); path=sys.argv[2]; raw=p.read_text()
pat=r'(?m)^\s*\[autolaunch\]\s*$[^\S\n]*(?:\n(?!\s*\[)[^\n]*)*'
sections=list(re.finditer(pat,raw))
if sections:
 if len(sections)!=1 or not re.search(r'(?m)^\s*path\s*=\s*'+re.escape(path)+r'\s*$',sections[0].group()): sys.exit('Existing [autolaunch] belongs to another application; not overwritten. Configure manually.')
 a=sections[0]; new=raw[:a.start()]+'\n[autolaunch]\npath='+path+'\nwatch=false\n'+raw[a.end():]
else: new=raw.rstrip()+'\n\n[autolaunch]\npath='+path+'\nwatch=false\n'
if new!=raw:
 shutil.copy2(p,str(p)+'.rcd.bak'); fd,tmp=tempfile.mkstemp(dir=p.parent,prefix='.weston-')
 with os.fdopen(fd,'w') as f: f.write(new); f.flush(); os.fsync(f.fileno())
 shutil.copymode(p,tmp); os.chown(tmp,p.stat().st_uid,p.stat().st_gid); os.replace(tmp,p)
print('Configured:',p,'(effective at next Weston restart)')
PY
fi
printf '[OK] Setup complete; no test started.\n'
