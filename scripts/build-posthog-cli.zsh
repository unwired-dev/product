#!/bin/zsh
# Build PostHog CLI 0.18.10 from the revision pinned in docs/telemetry.md.
# Published binaries ship their own telemetry, so this builds Release source
# with POSTHOG_API_TOKEN absent and a fresh target directory.
set -euo pipefail
destination=${1:?usage: scripts/build-posthog-cli.zsh <destination-binary>}
revision=e519ba6304903b31e5e3d74c6d1a5fe9a96c745e
expected=0.18.10
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
# Pinned rustup-init, checked against its published SHA-256, installs a pinned
# toolchain into the temporary directory.
rustup_version=1.29.3
toolchain=1.100.0
case $(uname -m) in
  arm64) target=aarch64-apple-darwin sha256=63752a1919a3a4793173ec70f8f212621a7ce38ba6a246095984482f4de20f9f ;;
  x86_64) target=x86_64-apple-darwin sha256=bc107f1fb0228de7fa32413c89c1b305cea9cd256e94b01150cd054128145429 ;;
  *) print -u2 "Unsupported machine: $(uname -m)"; exit 1 ;;
esac
curl --proto '=https' --tlsv1.2 -fsSL -o "$tmp/rustup-init" \
  "https://static.rust-lang.org/rustup/archive/$rustup_version/$target/rustup-init"
print -r -- "$sha256  $tmp/rustup-init" | shasum -a 256 -c - >/dev/null
chmod 755 "$tmp/rustup-init"
export RUSTUP_HOME=$tmp/rustup CARGO_HOME=$tmp/cargo
"$tmp/rustup-init" -y --quiet --no-modify-path --profile minimal --default-toolchain "$toolchain"
path=("$CARGO_HOME/bin" $path)
cli_source=$tmp/posthog
git clone --filter=blob:none --sparse --no-checkout https://github.com/PostHog/posthog.git "$cli_source"
git -C "$cli_source" sparse-checkout set cli
git -C "$cli_source" checkout --detach "$revision"
env -u POSTHOG_API_TOKEN -u POSTHOG_CLI_API_KEY \
  CARGO_TARGET_DIR="$cli_source/cli-target" CARGO_TERM_COLOR=never \
  cargo build --release --locked --manifest-path "$cli_source/cli/Cargo.toml"
built=$cli_source/cli-target/release/posthog-cli
version=$("$built" --version)
if [[ ! $version =~ '(^|[[:space:]])0\.18\.10($|[[:space:]])' ]]; then
  print -u2 "Expected posthog-cli $expected from $revision, got: $version"
  exit 1
fi
mkdir -p "${destination:h}"
cp "$built" "$destination"
chmod 755 "$destination"
print -r -- "$version"
