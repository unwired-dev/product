out=${0:A:h}/out; mkdir -p $out
gem install xcodeproj --version 1.28.1 --no-document --install-dir "$RUNNER_TEMP/native-gems"
export GEM_PATH="$RUNNER_TEMP/native-gems:$(ruby -e 'puts Gem.path.join(":")')" RUBY=$(command -v ruby)
zsh ${0:A:h}/sample.zsh & sampler=$!
trap 'kill $sampler' EXIT
zsh native/private-inbox/integration/test.zsh ios
