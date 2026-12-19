#!/usr/bin/env bash
# Runner-label guard.
#
# Fails when a macOS runner label in `.github/workflows/` or `README.md`
# differs from `MACOS_RUNNER` in `.github/runner-labels.env`, or an Ubuntu
# label differs from `UBUNTU_RUNNER` (with `-arm` kept on an arm label).
#
# Why the rule exists: GitHub Actions has no variable a reusable workflow can
# share across files for `runs-on`. `vars` resolves in the caller's repository,
# and `env` is not available to `runs-on`. So each shared workflow names its
# labels itself, and a label that moves in one file and not another splits CI,
# the release, and its pre-tag check across different images. One file holds
# each label; this guard holds every occurrence to it.
#
# Three kinds of Ubuntu line choose their image apart from the pin, so the
# guard skips them: matrix `os:` rows (the Linux release build rows), the
# actionlint-action leg on `runner: ubuntu-latest` (the image a caller gets by
# default), and `printf` lines (sample workflows the actionlint action lints).
#
# Usage: scripts/check-runner-labels.sh [--fix]
#   --fix rewrites every label it checks to the value in the source file.
#
# Exit codes: 0 = every label matches, 1 = one differs (each named),
# 2 = the source file is missing or holds no valid label.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

source_file=.github/runner-labels.env
macos=$(sed -n 's/^MACOS_RUNNER=//p' "$source_file" 2>/dev/null || true)
if [[ ! $macos =~ ^macos-[0-9a-z.-]+$ ]]; then
  echo "FAIL: $source_file must hold one MACOS_RUNNER=macos-<version> line" >&2
  exit 2
fi
ubuntu=$(sed -n 's/^UBUNTU_RUNNER=//p' "$source_file" 2>/dev/null || true)
if [[ ! $ubuntu =~ ^ubuntu-[0-9]+\.[0-9]+$ ]]; then
  echo "FAIL: $source_file must hold one UBUNTU_RUNNER=ubuntu-<version> line" >&2
  exit 2
fi

# A hosted macOS label: `macos-latest`, or a version with an optional size or
# architecture suffix. Build artifacts named `macos-objects.txt` and the like
# have no digit after the dash, so they never match.
label='macos-(latest|[0-9]+(\.[0-9]+)?(-(intel|large|xlarge))?)'
# A hosted Ubuntu label: `ubuntu-latest` or a version, with an optional `-arm`.
# `ubuntu-slim` and Docker tags such as `ubuntu:26.04` never match.
export UBUNTU_LABEL='\bubuntu-(latest|[0-9]+\.[0-9]+)(-arm)?\b'
export UBUNTU_SKIP='^\s*-?\s*os:|^\s*-?\s*runner:\s*ubuntu-latest\b|\bprintf\b'
export UBUNTU_RUNNER=$ubuntu
files=(.github/workflows/*.yml README.md)

if [ "${1:-}" = "--fix" ]; then
  perl -pi -e "s/\\b${label}\\b/${macos}/g" "${files[@]}"
  perl -pi -e 'next if /$ENV{UBUNTU_SKIP}/; s/$ENV{UBUNTU_LABEL}/$ENV{UBUNTU_RUNNER}$2/g' "${files[@]}"
fi

failures=0
while IFS=: read -r file line found; do
  if [ "$found" != "$macos" ]; then
    echo "FAIL: $file:$line names $found; $source_file sets $macos (run scripts/check-runner-labels.sh --fix)"
    failures=$((failures + 1))
  fi
done < <(grep -noE "$label" "${files[@]}" || true)

while IFS=: read -r file line found; do
  want=$ubuntu
  [[ $found == *-arm ]] && want=$ubuntu-arm
  if [ "$found" != "$want" ]; then
    echo "FAIL: $file:$line names $found; $source_file sets $ubuntu (run scripts/check-runner-labels.sh --fix)"
    failures=$((failures + 1))
  fi
done < <(perl -ne 'unless (/$ENV{UBUNTU_SKIP}/) { print "$ARGV:$.:$1\n" while /($ENV{UBUNTU_LABEL})/g } close ARGV if eof' "${files[@]}")

if [ "$failures" -gt 0 ]; then
  exit 1
fi
echo "OK: every macOS runner label is $macos and every Ubuntu label $ubuntu, from $source_file"
