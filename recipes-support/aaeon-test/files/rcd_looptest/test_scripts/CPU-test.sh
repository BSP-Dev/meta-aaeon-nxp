#!/bin/bash

# --------------------------------------
# CPU test
# --------------------------------------
#return case list
loop=${1:-1}
CPU_TEST_PASS=0
CPU_TEST_FAIL=1

CPU_TEST_RESULT=$CPU_TEST_PASS

return_msg_str_list=\
"CPU_TEST_PASS \
CPU_TEST_FAIL \
"

return_msg_str_list=($return_msg_str_list)

function save_error_num_log()
{
  [ $1 != 0 ] && CPU_TEST_RESULT=$CPU_TEST_FAIL
  echo "$1" >> output/cpu/loop_${loop}_cpu.log
}

function save_text_log()
{
  echo "$@" >> output/cpu/loop_${loop}_cpu.log
}

function CPU_TEST_main()
{
  mkdir -p output/cpu
  local threads=$(nproc)
  local max_time=5
  local max_prime=20000
  
  echo "Starting CPU test with $threads threads, max time ${max_time}s, max prime $max_prime."
  save_text_log "Starting CPU test with $threads threads, max time ${max_time}s, max prime $max_prime."
  
  local sum=0
  local count=3
  local values=()
  echo "Total test time: $count"
  for(( i=1; i<=count; i++)); do
    echo "test time $i"
    local cpu_log
    cpu_log=$(sysbench cpu --threads=$threads --time=$max_time --cpu-max-prime=$max_prime run 2>&1)
    local events
    events=$(echo "$cpu_log" | grep "events per second:" | awk '{print $4}')

    if [[ -z "$events" ]]; then
      save_text_log "Failed to parse events per second on run #$i."
      save_error_num_log $CPU_TEST_FAIL
      CPU_TEST_RESULT=$CPU_TEST_FAIL
      return $CPU_TEST_RESULT
    fi

    values+=("$events")
    sum=$(echo "$sum + $events" | bc -l)
  done

  local avg=$(echo "scale=2; $sum / $count" | bc -l)

  # Get minimum
  local min=${values[0]}
  for val in "${values[@]}"; do
    if (( $(echo "$val < $min" | bc -l) )); then
      min=$val
    fi
  done

  save_text_log "Average events per second: $avg"
  save_text_log "Minimum events per second: $min"
  local tolerance=0.1
  local diff=$(echo "scale=2; ($avg - $min) / $avg" | bc -l)

  if (( $(echo "$diff > $tolerance" | bc -l) )); then
    save_text_log "CPU test failed: average and minimum differ by more than 10%."
    save_error_num_log $CPU_TEST_FAIL
    CPU_TEST_RESULT=$CPU_TEST_FAIL
  else
    clear -x
    echo "CPU [PASS]"
    CPU_TEST_RESULT=$CPU_TEST_PASS
  fi

  return $CPU_TEST_RESULT
}

CPU_TEST_main
RET_VALUE=$?
save_text_log "[CPU_test.sh] ${return_msg_str_list[$RET_VALUE]}"

exit $RET_VALUE
