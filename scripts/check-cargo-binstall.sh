#!/usr/bin/env bash
# cargo-binstall guard.
#
# Fails when a workflow in `.github/workflows/` has:
#
#   - a `cargo-bins/cargo-binstall` use whose `with: version:` differs from the
#     `# vX.Y.Z` comment on its `uses:` line;
#   - such a use with no version while that comment is older than v1.29.0;
#   - a step that runs `cargo binstall` with no `GITHUB_TOKEN` in its own `env:`
#     or its job's, or with one that is not the job token, `${{ github.token }}`
#     or `${{ secrets.GITHUB_TOKEN }}`;
#   - a job that runs `cargo binstall` with that token and declares no read-only
#     permissions: its own `permissions:`, or without one the workflow's, must be
#     `read-all` or hold only `read` and `none`.
#
# Why the rule exists: before v1.29.0 the action downloads the newest binstall
# release unless `version` is set, so its SHA pin fixes the install script and
# not the binary the script installs. binstall reads `GITHUB_TOKEN` for its
# GitHub API lookups, and without it each lookup shares the runner's anonymous
# rate limit, where a 403 stalls the step. Both pass every run until a new
# release or a spent limit reaches a caller. binstall is a downloaded tool, and
# a job that declares no permissions takes its caller's grant, so a caller that
# grants write would hand binstall a write token with every step green. A job's
# permissions limit the job token alone, so any other secret reaches binstall
# with everything that secret grants.
#
# Exit codes: 0 = every use, step, and job holds the rule, 1 = one does not
# (each named), 2 = yq is missing, or a use's comment names no vX.Y.Z version.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

if ! command -v yq >/dev/null 2>&1; then
  echo "FAIL: yq is required to read the workflows" >&2
  exit 2
fi

# From this release the action installs its own version when none is named.
self_versioned=1.29.0

# True when version $1 is older than version $2.
older() {
  [ "$1" != "$2" ] && [ "$(printf '%s\n' "$1" "$2" | sort -V | sed -n 1p)" = "$1" ]
}

failures=0
fail() {
  echo "FAIL: $1" >&2
  failures=$((failures + 1))
}

# Aliases are exploded so a step or a `run:` shared through a YAML anchor is
# read wherever it runs.
each_step='explode(.) | .permissions as $wf_permissions
  | .jobs // {} | to_entries | .[] | .key as $job
  | (.value.env.GITHUB_TOKEN // "") as $job_token
  | ((.value.permissions // $wf_permissions // "undeclared")
      | ((. == "read-all") or ((tag == "!!map")
        and (([.[] | select((. != "read") and (. != "none"))] | length) == 0)))) as $read_only
  | (.value.steps // [])[]'

uses=0
runs=0
for wf in .github/workflows/*.yml .github/workflows/*.yaml; do
  [ -f "$wf" ] || continue

  rows=$(yq -r "$each_step"'
    | select((.uses // "") | test("(?i)^cargo-bins/cargo-binstall@"))
    | [$job, line, (.uses | line_comment | split(" ") | .[0]), .with.version // ""]
    | join("|")' "$wf")
  while IFS='|' read -r job line comment version; do
    [ -n "$job" ] || continue
    uses=$((uses + 1))
    if [[ ! "$comment" =~ ^v([0-9]+\.[0-9]+\.[0-9]+)$ ]]; then
      echo "FAIL: $wf:$line job $job: the cargo-binstall \`uses:\` line carries no \`# vX.Y.Z\` comment, so its pin's version is unknown" >&2
      exit 2
    fi
    pin=${BASH_REMATCH[1]}
    if [ -n "$version" ]; then
      if [ "${version#v}" != "$pin" ]; then
        fail "$wf:$line job $job: cargo-binstall is given version '$version', and its pin is v$pin"
      fi
    elif older "$pin" "$self_versioned"; then
      fail "$wf:$line job $job: cargo-binstall names no version, and the action pinned at v$pin then installs the newest release"
    fi
  done <<<"$rows"

  # A comment line inside `run:` names the command without running it.
  rows=$(yq -r "$each_step"'
    | select((.run // "") | split("\n") | map(select(test("^\s*#") | not)) | join("\n")
        | test("(^|[^\w-])cargo(\s+\+\S+)?\s+binstall(\s|$)"))
    | ((.env.GITHUB_TOKEN // $job_token) | tostring) as $token
    | [$job, line, $token != "",
        ($token | test("^\$\{\{\s*(github\.token|secrets\.GITHUB_TOKEN)\s*\}\}$")),
        $read_only, .name // "unnamed"]
    | join("|")' "$wf")
  reported=' '
  while IFS='|' read -r job line has_token is_job_token read_only name; do
    [ -n "$job" ] || continue
    runs=$((runs + 1))
    if [ "$has_token" != true ]; then
      fail "$wf:$line job $job: step '$name' runs cargo binstall with no GITHUB_TOKEN in its env or its job's"
      continue
    fi
    if [ "$is_job_token" != true ]; then
      fail "$wf:$line job $job: step '$name' runs cargo binstall with a GITHUB_TOKEN that is not the job token, so the job's permissions do not limit it"
    fi
    if [ "$read_only" != true ] && [[ "$reported" != *" $job "* ]]; then
      fail "$wf job $job: runs cargo binstall with a token and declares no read-only permissions, so a caller's write grant reaches binstall"
      reported+="$job "
    fi
  done <<<"$rows"
done

if [ "$failures" -gt 0 ]; then
  cat >&2 <<'EOF'

Set each cargo-binstall use's `with: version:` to the version in its pin's
comment (an action at v1.29.0 or later may name none), give each step that runs
cargo binstall `GITHUB_TOKEN: ${{ github.token }}` in its `env:`, and give its
job a `permissions:` block that only reads, such as `contents: read`.
EOF
  exit 1
fi

echo "OK: $uses cargo-binstall uses install the version their pin names, and $runs cargo binstall steps get a read-only job token"
