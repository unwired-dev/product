set -x
out=${0:A:h}/out; mkdir -p $out
{ sysctl hw machdep.cpu.brand_string vm.swapusage; df -h; mdutil -as; system_profiler SPHardwareDataType; xcrun simctl list devices; } > $out/host.log 2>&1 || true


cycle() {
  local name=$1 t=$SECONDS
  id=$(xcrun simctl create "Diag $name" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0) &&
    xcrun simctl boot $id && xcrun simctl bootstatus $id -b > $out/bootstatus-$name.log 2>&1 || {
    print "$(date -u +%H:%M:%S) $name setup failed after $(( SECONDS - t ))s" >> $out/cycles.log
    [[ -z "$id" ]] || xcrun simctl delete $id
    return 1
  }
  print "$(date -u +%H:%M:%S) $name booted $(( SECONDS - t ))s" >> $out/cycles.log
  for i in {1..12}; do
    t=$SECONDS
    xcrun simctl spawn $id launchctl print system > $out/launchd-$name.log 2>&1 || true
    print "$(date -u +%H:%M:%S) $name spawn-$i $(( SECONDS - t ))s load $(sysctl -n vm.loadavg)" >> $out/cycles.log
    sleep 15
  done
  xcrun simctl spawn $id log show --last 5m --style compact 2>/dev/null | awk '{print $4}' | sed 's/\[.*//' | sort | uniq -c | sort -rn | head -40 > $out/logs-$name.log || true
  t=$SECONDS; xcrun simctl shutdown $id; xcrun simctl delete $id
  print "$(date -u +%H:%M:%S) $name deleted $(( SECONDS - t ))s" >> $out/cycles.log
}
cycle first || failed=1
cycle second || failed=1
cat $out/cycles.log
exit ${failed:-0}
