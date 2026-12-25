# usage: seed.zsh flag|learn — find how to disable simulator jobs before they start.
set -x
variant=$1 here=${0:A:h} out=${0:A:h}/out; mkdir -p $out
note() { print "$(date -u +%H:%M:%S) $variant $* load $(sysctl -n vm.loadavg)" >> $out/cycles.log; }
t=$SECONDS
jobs=(${(f)"$(<$here/broad-labels.txt)"})
root=$(xcrun simctl list runtimes -j | jq -r '.runtimes[]|select(.identifier=="com.apple.CoreSimulator.SimRuntime.iOS-27-0")|.runtimeRoot')
id=$(xcrun simctl create "Diag" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0) || exit 1
data=~/Library/Developer/CoreSimulator/Devices/$id/data
state() {
  { find $data /private/tmp /private/var/tmp $TMPDIR \( -iname '*disabled*' -o -ipath '*xpc.launchd*' -o -path "*$id*disabled*" \) -not -path '*/Containers/*' 2>/dev/null
    ls -la /private/tmp /private/tmp/*$id* 2>/dev/null
    for f in $(find $data/var /private/tmp /private/var/tmp $TMPDIR -iname '*disabled*.plist' 2>/dev/null); do print "## $f"; plutil -p $f | head -20; done
  } > $out/state-$1.log 2>&1
  for d in system user/foreground user/501; do xcrun simctl spawn $id launchctl print-disabled $d 2>&1 | head -40; done > $out/disabled-$1.log
}
sample_sim() {
  sim=$(pgrep -f "launchd_sim .*/Devices/$id/")
  for i in {1..$2}; do
    ps -A -o ppid=,time=,comm= | awk -v l=$sim '$1==l{n=$0; sub(/.*\//,"",n); split($2,a,":"); print a[1]*60+a[2], n}' | sort -rn > $out/sim-procs-$1.txt
    note "$1 $(( SECONDS - t ))s simprocs $(wc -l < $out/sim-procs-$1.txt) cpu $(awk '{s+=$1}END{print int(s)}' $out/sim-procs-$1.txt)s apsd/chronod $(grep -cE ' (apsd|chronod)$' $out/sim-procs-$1.txt)"
    sleep 15
  done
}
if [[ $variant == flag ]]; then
  xcrun simctl boot $id --disabledJob=$^jobs; note "boot $? $(( SECONDS - t ))s"
  sample_sim flag 2; state flag; sample_sim flag 10
else
  xcrun simctl boot $id
  xcrun simctl spawn $id launchctl unload -w "$root/System/Library/LaunchDaemons/"$^jobs.plist > $out/unload.log 2>&1
  note "unload $(( SECONDS - t ))s"; state unloaded; sample_sim unloaded 2
  xcrun simctl shutdown $id; state shutdown
  xcrun simctl boot $id; note "rebooted $(( SECONDS - t ))s"; sample_sim rebooted 2; state rebooted; sample_sim rebooted 8
fi
xcrun simctl bootstatus $id > $out/bootstatus.log 2>&1; note "bootstatus $(( SECONDS - t ))s"
xcrun simctl shutdown $id; xcrun simctl delete $id; note disposed
touch $out/done
