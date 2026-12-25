#!/bin/zsh
# Sample host load every 15 s until killed.
out=${0:A:h}/out; mkdir -p $out
while [[ ! -e $out/done ]]; do
  {
    print "=== $(date -u +%H:%M:%S) load $(sysctl -n vm.loadavg) pressure $(sysctl -n kern.memorystatus_vm_pressure_level) swap $(sysctl -n vm.swapusage) procs $(ps ax | wc -l)"
    vm_stat | grep -E 'free|active|wired|compressor|Pageouts|Swapouts|Swapins|Pageins'
    df -k / | tail -1
    iostat -d -c 2 -w 2 | tail -1
    ps -Ao rss=,comm= | sort -rn | head -12
    top -l 2 -s 2 -n 22 -o cpu -stats pid,command,cpu,mem,state | tail -23
  } >> $out/samples.log 2>&1
  sleep 10
done
