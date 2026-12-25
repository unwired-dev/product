# usage: boot.zsh none|narrow|broad  — boot one idle simulator, optionally unload jobs, record cost.
set -x
variant=$1 here=${0:A:h} out=${0:A:h}/out; mkdir -p $out
note() { print "$(date -u +%H:%M:%S) $variant $* load $(sysctl -n vm.loadavg)" >> $out/cycles.log; }
fail() { note "setup failed: $1"; exit 1; }
t=$SECONDS
id=$(xcrun simctl create "Diag" com.apple.CoreSimulator.SimDeviceType.iPhone-18-Pro com.apple.CoreSimulator.SimRuntime.iOS-27-0) || fail create
root=$(xcrun simctl list runtimes -j | jq -r '.runtimes[]|select(.identifier=="com.apple.CoreSimulator.SimRuntime.iOS-27-0")|.runtimeRoot')
xcrun simctl boot $id || fail boot
note "boot returned $(( SECONDS - t ))s"
if [[ $variant != none ]]; then
  jobs=(${(f)"$(<$here/$variant.txt)"})
  xcrun simctl spawn $id launchctl unload -w "$root"$^jobs > $out/unload.log 2>&1
  note "unload exit $? $(( SECONDS - t ))s"
fi
xcrun simctl bootstatus $id -b > $out/bootstatus.log 2>&1 || fail bootstatus
note "bootstatus $(( SECONDS - t ))s"
openssl req -x509 -newkey rsa:2048 -nodes -keyout $out/../k.pem -out $out/../c.pem -days 1 -subj /CN=probe 2>/dev/null
k=$SECONDS; xcrun simctl keychain $id add-root-cert $out/../c.pem || fail keychain
note "keychain $(( SECONDS - k ))s"
sim=$(pgrep -f "launchd_sim .*/Devices/$id/")
for i in {1..16}; do
  k=$SECONDS; xcrun simctl spawn $id /usr/bin/true > /dev/null 2>&1
  ps -A -o ppid=,time=,comm= | awk -v l=$sim '$1==l{n=$0; sub(/.*\//,"",n); split($2,a,":"); print a[1]*60+a[2], n}' | sort -rn > $out/sim-procs.txt
  note "spawn $(( SECONDS - k ))s simprocs $(wc -l < $out/sim-procs.txt) cpu $(awk '{s+=$1}END{print int(s)}' $out/sim-procs.txt)s"
  sleep 20
done
k=$SECONDS; xcrun simctl shutdown $id; xcrun simctl delete $id; note "disposed $(( SECONDS - k ))s"
touch $out/done
