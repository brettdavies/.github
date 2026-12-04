#!/usr/bin/env bash
# cargo-binstall guard.
#
# Fails when a workflow in `.github/workflows/` has:
#
#   - a `cargo-bins/cargo-binstall` use whose `# vX.Y.Z` comment names a release
#     older than v1.29.0, or that is given a `with: version:`;
#   - a step that runs `cargo binstall`, or the `cargo-binstall` binary, with no
#     `GITHUB_TOKEN` in its own `env:` or its job's, or with one that is not the
#     job token, `${{ github.token }}` or `${{ secrets.GITHUB_TOKEN }}`;
#   - a job that runs `cargo binstall` with that token and declares no read-only
#     permissions: its own `permissions:`, or without one the workflow's, must be
#     `read-all` or hold only `read` and `none`.
#
# Why the rule exists: from v1.29.0 the action installs the release its SHA pin
# names when it is given no `version`; before it, the script takes the newest
# release whatever the pin. A `version` input repeats the pin's tag, and
# Dependabot moves the pin and its comment but never the input, so every bump
# would leave the two disagreeing. When the pinned release cannot be
# downloaded, the v1.29.0 script installs the newest release instead, which is
# the one case the pin does not hold. binstall reads `GITHUB_TOKEN` for its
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
    if [ "$(printf '%s\n' 1.29.0 "$pin" | sort -V | head -n 1)" != 1.29.0 ]; then
      fail "$wf:$line job $job: cargo-binstall is pinned at v$pin, which installs the newest release; pin v1.29.0 or later"
    fi
    if [ -n "$version" ]; then
      fail "$wf:$line job $job: cargo-binstall is given version '$version', which Dependabot never moves with the pin; remove \`with: version:\`"
    fi
  done <<<"$rows"

  # A comment line inside `run:` names the command without running it.
  rows=$(yq -r "$each_step"'
    | select((.run // "") | split("\n") | map(select(test("^\s*#") | not)) | join("\n")
        | test("(^|[^\w-])cargo(-binstall|(\s+\+\S+)?\s+binstall)(\s|$)"))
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

Pin each cargo-binstall use at v1.29.0 or later with no `with: version:`,
give each step that runs cargo binstall
`GITHUB_TOKEN: ${{ github.token }}` in its `env:`, and give its job a
`permissions:` block that only reads, such as `contents: read`.
EOF
  exit 1
fi

echo "OK: $uses cargo-binstall uses install the release their pin names, and $runs cargo binstall steps get a read-only job token"
