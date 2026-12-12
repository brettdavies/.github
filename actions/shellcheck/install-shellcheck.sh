#!/usr/bin/env bash
# Installs the pinned shellcheck release into DIR, checked against a SHA-256
# before it is unpacked. The checksum never comes from the release being
# downloaded: a checksums file published beside an archive changes with it.
#
# A finding depends on the shellcheck release, and hosted runner images ship
# 0.8.0 to 0.11.0, which miss checks 0.12.0 runs, such as SC2337.
#
# Usage: install-shellcheck.sh DIR
set -euo pipefail

dest=${1:?usage: install-shellcheck.sh DIR}

version=0.12.0

fail() {
  local message=${1//%/%25}
  message=${message//$'\r'/%0D}
  echo "::error title=shellcheck::${message//$'\n'/%0A}" >&2
  exit 1
}

platform="$(uname -s)-$(uname -m)"
case "$platform" in
  Linux-x86_64)
    archive_platform=linux.x86_64
    sha256=28827970d4166f58329182a0593f506ea54b40e34f18414ff43392baff9dc754
    ;;
  Linux-aarch64 | Linux-arm64)
    archive_platform=linux.aarch64
    sha256=ce1d8583a588c1065afc6808ee2d80746d463228323281e625300b3c5df35491
    ;;
  *)
    fail "shellcheck installs on Linux x86_64 and arm64 runners, not ${platform}; pass a Linux label as runs-on"
    ;;
esac

url="https://github.com/koalaman/shellcheck/releases/download/v${version}/shellcheck-v${version}.${archive_platform}.tar.xz"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
curl --proto '=https' --proto-redir '=https' --tlsv1.2 -fsSL --retry 3 \
  --connect-timeout 10 --max-time 120 -o "$work/shellcheck.tar.xz" "$url" \
  || fail "could not download ${url}; check that the release exists"
actual=$(sha256sum "$work/shellcheck.tar.xz" | cut -d' ' -f1)
if [ "$actual" != "$sha256" ]; then
  fail "${url} has sha256 ${actual}, expected ${sha256}; the download is not the pinned release"
fi

tar -xJf "$work/shellcheck.tar.xz" -C "$work" --strip-components=1 "shellcheck-v${version}/shellcheck"
mkdir -p "$dest"
install -m 0755 "$work/shellcheck" "$dest/"
"$dest/shellcheck" --version
