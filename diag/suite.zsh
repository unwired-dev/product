# usage: suite.zsh medium|broad
set -x
here=${0:A:h} out=${0:A:h}/out; mkdir -p $out
cp $here/$1-labels.txt $here/../native/private-inbox/integration/unused-simulator-jobs.txt
gem install xcodeproj --version 1.28.1 --no-document --install-dir "$RUNNER_TEMP/native-gems"
export GEM_PATH="$RUNNER_TEMP/native-gems:$(ruby -e 'puts Gem.path.join(":")')" RUBY=$(command -v ruby)
# Force a capture during a healthy run to check that sampling works here.
export UNWIRED_STORAGE_QUIET_SECONDS=5
zsh $here/../native/private-inbox/integration/test.zsh ios
print "$(date -u +%H:%M:%S) suite exit $?" >> $out/cycles.log
touch $out/done
