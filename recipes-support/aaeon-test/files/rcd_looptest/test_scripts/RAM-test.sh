#!/bin/bash

# --------------------------------------
# RAM test
# --------------------------------------

#########
# DEBUG (if define to enabled DEBUG mode)
# DEBUG=1
#########

loop=${1:-1}
OUTPUT_DIR="output/ram"

#return case list
RAM_TEST_PASS=0
RAM_TEST_READ_FAIL=1
RAM_TEST_WRITE_FAIL=2
RAM_TEST_FAIL=3

RAM_TEST_RESULT=$RAM_TEST_PASS

return_msg_str_list=\
"RAM_TEST_PASS \
RAM_TEST_READ_FAIL \
RAM_TEST_WRITE_FAIL \
RAM_TEST_FAIL \
"

return_msg_str_list=($return_msg_str_list)

function save_error_num_log()
{
  [ $1 != 0 ] && RAM_TEST_RESULT=$RAM_TEST_FAIL
  ts=$(date +"%Y-%m-%d_%H-%M-%S")
  msg="[ERROR] $ts: RAM_FAIL - ${return_msg_str_list[$1]}"
  echo "$msg"
  echo "$msg" >> $OUTPUT_DIR/loop_${loop}_ram.log
}

function save_text_log()
{
  echo $@
  echo "$@" >> $OUTPUT_DIR/loop_${loop}_ram.log
}

# Convert size like "8K","8KiB","856M","856MiB","1G" -> bytes (base 1024)
__to_bytes() {
  local s="${1^^}"  # upper
  s="${s/B/}"       # drop trailing 'B' if present (KiB/MiB/GiB)
  local num unit
  if [[ "$s" =~ ^([0-9]+)([KMG]?I?)$ ]]; then
    num="${BASH_REMATCH[1]}"
    unit="${BASH_REMATCH[2]}"
  elif [[ "$s" =~ ^([0-9]+)$ ]]; then
    num="${BASH_REMATCH[1]}"
    unit=""
  else
    echo 0; return 1
  fi
  case "$unit" in
    K|KI) echo $(( num * 1024 ));;
    M|MI) echo $(( num * 1024 * 1024 ));;
    G|GI) echo $(( num * 1024 * 1024 * 1024 ));;
    *)    echo $num;;
  esac
}

# Parse "total number of events:" from sysbench output (fallback to "Operations performed:")
__parse_events() {
  local log="$1" ev
  ev=$(awk -F': *' '/^[[:space:]]*total number of events:/ {gsub(/[^0-9]/,"",$2); print $2; found=1; exit} END{if(!found) exit 1}' <<<"$log" 2>/dev/null) || true
  if ! [[ "$ev" =~ ^[0-9]+$ ]]; then
    ev=$(awk '/^Operations performed:/ {gsub(/[()]/,""); print $3; exit}' <<<"$log") || true
  fi
  echo "${ev:-0}"
}

# Parse MiB/sec for info logging
__parse_mibps() {
  local log="$1"
  awk -F'[()]' '/MiB transferred \(/ {for(i=1;i<=NF;i++) if ($i ~ /MiB\/sec/) { split($i,a," "); print a[1]; exit }}' <<<"$log"
}

function RAM_TEST_main()
{
  mkdir -p $OUTPUT_DIR
  local ram_event=0

  # Use 80% of *available* RAM (MB)
  local avail_mb
  avail_mb=$(free -m | awk '/^Mem:/ {print $7}')
  if ! [[ "$avail_mb" =~ ^[0-9]+$ ]]; then
    # fallback: 80% of total
    avail_mb=$(free -m | awk '/^Mem:/ {print int($2*0.8)}')
  fi

  local TOTAL_SIZE="${TOTAL_SIZE_OVERRIDE:-$(( avail_mb * 80 / 100 ))M}"
  local BLOCK_SIZE="8K"
  local TIME=10

  local total_bytes block_bytes expected_events
  total_bytes=$(__to_bytes "$TOTAL_SIZE") || total_bytes=0
  block_bytes=$(__to_bytes "$BLOCK_SIZE") || block_bytes=0
  if [[ $total_bytes -le 0 || $block_bytes -le 0 ]]; then
    save_text_log "[ERROR] size parsing failed: total='$TOTAL_SIZE' block='$BLOCK_SIZE'"
    save_error_num_log "$RAM_TEST_READ_FAIL"
    RAM_TEST_RESULT=$RAM_TEST_FAIL
    return "$RAM_TEST_RESULT"
  fi
  expected_events=$(( total_bytes / block_bytes ))
  local min_ratio=${RAM_MIN_RATIO:-90}   # pass if >= 90% of expected (tunable)
  local ram_log

  # ---- Read ----
  save_text_log "[INFO] RAM test read: total=${TOTAL_SIZE}, block=${BLOCK_SIZE}, time=${TIME}s (expected events=${expected_events})"
  ram_log=$(sysbench memory \
              --memory-oper=read \
              --memory-block-size="$BLOCK_SIZE" \
              --memory-total-size="$TOTAL_SIZE" \
              --time="$TIME" run 2>&1)
  
  ram_event=$(__parse_events "$ram_log")
  mibps=$(__parse_mibps "$ram_log")
  save_text_log "[INFO] READ: events=${ram_event}, throughput=${mibps:-N/A} MiB/s"
  
  if ! [[ "$ram_event" =~ ^[0-9]+$ ]] || \
     (( ram_event * 100 < expected_events * min_ratio )); then
    save_text_log "$ram_log"
    save_error_num_log "$RAM_TEST_READ_FAIL"
    RAM_TEST_RESULT=$RAM_TEST_FAIL
    return "$RAM_TEST_RESULT"
  fi
  
  # ---- Write ----
  save_text_log "[INFO] RAM test write: total=${TOTAL_SIZE}, block=${BLOCK_SIZE}, time=${TIME}s (expected events=${expected_events})"
  ram_log=$(sysbench memory \
              --memory-oper=write \
              --memory-block-size="$BLOCK_SIZE" \
              --memory-total-size="$TOTAL_SIZE" \
              --time="$TIME" run 2>&1)

  ram_event=$(__parse_events "$ram_log")
  mibps=$(__parse_mibps "$ram_log")
  save_text_log "[INFO] WRITE: events=${ram_event}, throughput=${mibps:-N/A} MiB/s"

  if ! [[ "$ram_event" =~ ^[0-9]+$ ]] || \
     (( ram_event * 100 < expected_events * min_ratio )); then
    save_text_log "$ram_log"
    save_error_num_log "$RAM_TEST_WRITE_FAIL"
    RAM_TEST_RESULT=$RAM_TEST_FAIL
    return "$RAM_TEST_RESULT"
  fi
  
  return $RAM_TEST_RESULT
}

RAM_TEST_main
RET_VALUE=$?

if ! [[ -n "$DEBUG" ]]; then
  clear -x
fi

if [ "$RET_VALUE" -eq "0" ]; then
  save_text_log "RAM [PASS]"
else
  save_text_log "RAM [Fail]"
fi

exit $RET_VALUE
