#!/bin/bash
# v0.3: retain original CLI and per-item scripts, reliable exit status and logs.
set -u
cd -- "$(dirname -- "$0")" || exit 2
if [[ ${1:-} == -h || ${1:-} == --help ]]; then
  echo 'Usage: ./looptest.sh <loops (0=infinite)> [config.json]'; exit 0
fi
[[ ${1:-} =~ ^[0-9]{1,7}$ ]] || { echo 'Invalid loop count'; exit 2; }
loops=$((10#$1)); config=$(realpath -- "${2:-defconfig.json}") || exit 2
[[ -f $config ]] || { echo 'Missing configuration'; exit 2; }
# The controller also takes this lock during power-cycle runs.
mkdir -p /run/lock
exec 9>/run/lock/rcd-hardware.lock
flock -n 9 || { echo '[ERROR] Another RCD hardware test is active'; exit 2; }
jq -e '.Order | type=="array" and length>0 and all(.[]; type=="string" and test("^[A-Za-z0-9_]+$")) and (length==(unique|length))' "$config" >/dev/null || exit 2
mapfile -t items < <(jq -r '.Order[]' "$config")
for item in "${items[@]}"; do [[ -f $item-test.sh ]] || { echo "Missing $item-test.sh"; exit 2; }; done
# Preserve previous output for legacy gen_result.sh users; current run still uses output/.
if [[ -e output ]]; then
  mkdir -p output_history || exit 2
  dest=$(mktemp -d output_history/run-XXXXXXXX) || exit 2
  mv -- output "$dest/output" || exit 2
fi
mkdir output || exit 2
# Capture original configuration for history; do not overwrite the user file.
cp -- "$config" output/config.json || exit 2
export DEBUG=${DEBUG:-1} TERM=${TERM:-dumb}
# Existing scripts call sudo even as root. A root-only shell function avoids requiring sudo on Yocto.
if [[ $EUID == 0 ]]; then sudo() { "$@"; }; export -f sudo; fi
# Structured, atomic status for GUI. Manual controller provides a unique run path.
progress=${RCD_PROGRESS_FILE:-output/progress.json}
progress_tmp=''
progress_update() {
  progress_tmp=$(mktemp -- "${progress}.tmp.XXXXXX") || exit 2
  if ! jq "$@" "$progress" > "$progress_tmp" || ! mv -f -- "$progress_tmp" "$progress"; then
    rm -f -- "$progress_tmp"; echo '[ERROR] Cannot update progress'; exit 2
  fi
  progress_tmp=''
}
progress_tmp=$(mktemp -- "${progress}.tmp.XXXXXX") || exit 2
if ! jq --argjson loops "$loops" '{version:1,status:"RUNNING",target_loops:$loops,current_loop:0,completed_loops:0,passed_loops:0,failed_loops:0,current_item:null,items:(.Order|map({key:.,value:{status:"PENDING",passed:0,failed:0,last_loop:null,exit_code:null,last_result:null}})|from_entries)}' "$config" > "$progress_tmp" || ! mv -f -- "$progress_tmp" "$progress"; then
  rm -f -- "$progress_tmp"; exit 2
fi
progress_tmp=''
loop=1; total_fail=0; completed=0; child=''

declare -A fails
for item in "${items[@]}"; do fails[$item]=0; done
log() { printf '%s\n' "$*" | tee -a output/LoopTest.txt; }
summary() { for item in "${items[@]}"; do printf '%s: %s\n' "$item" "${fails[$item]}"; done; printf 'total: %s\n' "$total_fail"; }
interrupt() { trap '' INT TERM; [[ -z $child ]] || { kill -TERM "$child" 2>/dev/null || :; wait "$child" 2>/dev/null || :; }; [[ -z $progress_tmp ]] || rm -f -- "$progress_tmp"; progress_update 'if .current_item != null then .items[.current_item].status="INTERRUPTED" else . end | .status="INTERRUPTED" | .current_item=null'; log '[STOPPED] Test interrupted'; summary | tee output/fail_counter.log; exit 130; }
trap interrupt INT TERM
log "Machine: $(jq -r '.Machine' "$config")"
log "Config: $config"
while (( loops == 0 || loop <= loops )); do
  progress_update --argjson loop "$loop" '.current_loop=$loop | .items |= with_entries(.value.status="PENDING")'
  log "LOOP_TIME: $loop"; bad=0
  for item in "${items[@]}"; do
    progress_update --arg item "$item" '.current_item=$item | .items[$item].status="RUNNING"'
    log "Current test item: $item"
    mkdir -p output/console
    # First argument is the loop index, NOT a repeat count in most original scripts.
    timeout --kill-after=5s "${RCD_ITEM_TIMEOUT:-300}" bash "$item-test.sh" "$loop" "$config" >"output/console/${loop}_${item}.log" 2>&1 &
    child=$!; wait "$child"; rc=$?; child=''
    if (( rc == 0 )) && ! grep -qiE "^${item}[[:space:]]*\[(FAIL|FAILED)\]" "output/console/${loop}_${item}.log"; then
      result=PASS; log "[$item] PASS"
    else
      result=FAIL; (( rc != 124 )) || result=TIMEOUT; ((fails[$item]+=1)); bad=1; log "* [$item] FAIL: cnt=${fails[$item]} errno:$rc"
    fi
    progress_update --arg item "$item" --arg result "$result" --argjson rc "$rc" --argjson loop "$loop" '.current_item=null | .items[$item] |= (.status=$result | .last_result=$result | .exit_code=$rc | .last_loop=$loop | if $result=="PASS" then .passed+=1 else .failed+=1 end)'
  done
  if (( bad )); then ((total_fail+=1)); log "[LOOP $loop] => FAIL"; else log "[LOOP $loop] => PASS"; fi
  ((completed+=1)); summary > output/fail_counter.log
  progress_update --argjson completed "$completed" --argjson fails "$total_fail" '.completed_loops=$completed | .failed_loops=$fails | .passed_loops=($completed-$fails)' 
  log "total FAIL times: $total_fail"; ((loop+=1))
  if (( loops == 0 || loop <= loops )); then sleep 1; fi
done
progress_update --argjson fails "$total_fail" '.status=(if $fails==0 then "PASS" else "FAIL" end)'
summary; log "Completed loops: $completed"
(( total_fail == 0 )) || exit 1
exit 0
