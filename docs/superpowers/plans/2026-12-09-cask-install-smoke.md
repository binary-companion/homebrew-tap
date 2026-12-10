# Published Cask Install Smoke Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A workflow that installs the published TimeTug cask exactly as the README says, on a fresh GitHub-hosted macOS runner, and proves the installed app is the cask's version (issue binary-companion/homebrew-tap#16).

**Architecture:** One new workflow, `.github/workflows/install-smoke.yml`, triggered only by a push to `main` that changes `Casks/timetug.rb` or by manual dispatch. Its checks (clean baseline, tap contains the triggering commit, installed bundle matches the cask) live in `scripts/smoke-cask.sh`, unit-tested with stubbed `brew`/`codesign`/`xcrun` by `scripts/tests/test-smoke-cask.sh`. Existing workflows are not touched.

**Tech Stack:** GitHub Actions (`macos-latest`), Homebrew (`brew tap`, `brew trust`, `brew install --cask`), bash, jq, PlistBuddy, codesign, stapler, shellcheck, actionlint 1.7.x.

**Spec:** `docs/superpowers/specs/2026-12-09-cask-install-smoke-design.md`

## Global Constraints

- Work only in the worktree `/Users/scottobryan/Source/binary-companion/homebrew-tap-16` on branch `claude/16-cask-install-smoke` (created from `origin/main` at `b02d221`, no upstream). Never touch the original checkout `/Users/scottobryan/Source/binary-companion/homebrew-tap` (branch `claude/trust-tap`).
- Trigger is exactly `push` on `main` with `paths: [Casks/timetug.rb]`, plus `workflow_dispatch`. No `pull_request`, `pull_request_target`, `workflow_run`, `schedule` or `issue*` triggers. Not a required check.
- `permissions: contents: read` only. No secrets, `vars.`, environments, `HOMEBREW_GITHUB_API_TOKEN`, or edits to `.github/actionlint.yaml`.
- Only `uses:` is `actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1` (the pin `ci.yml` uses; the repo enforces SHA pins and GitHub-owned actions) with `persist-credentials: false`.
- No `${{ }}` inside `run:` scripts.
- Do not change `ci.yml`, `bump.yml`, `pr-check.yml`, `track.yml`, `Casks/` or the README install commands.
- Tests are written first. Commit only on the branch. Push, PR, merge, dispatch and settings changes happen only when Scott (or the coordinator on his behalf) authorizes them, at the gates marked **GATE**.
- The PR body closes a deployment-only issue (created and linked separately) with `Fixes #<that issue>` and mentions this one only as `Part of #16`. #16 stays open until the first hosted run passes (Task 5 Step 4) — never auto-closed by the merge. The `PR issue link` check requires a closing keyword when a body mentions an issue, which the deployment issue provides.

## Security

**Security-sensitive: Task 3** (the workflow: trigger scope, token permissions, action pin, expression use). It goes through the security review stage (C-3PO) and the independent review the issue requires. Tasks 1–2 are test and helper code that runs only inside that workflow; review them with Task 3. Task 5 (hosted run) is an outbound action and needs explicit authorization.

## Review Focus

- A dirty runner (tap present, any `binary-companion/` trust entry, cask or app present) fails before `brew tap`. (Task 2)
- A similar tap name (`binary-companion/tap-other`) is not mistaken for the tap. (Task 2)
- A missing `brew trust` command fails loudly, not silently passes. (Task 2)
- Cask version and app version are compared from the tapped `main`, and pre-release versions fail. (Task 2)
- Workflow cannot run PR code and its token cannot write. (Task 3)

---

### Task 1: Failing tests for the smoke checks

**Files:**
- Create: `scripts/tests/test-smoke-cask.sh`

- [ ] **Step 1: Write the test script**

Create `scripts/tests/test-smoke-cask.sh` with exactly:

```bash
#!/usr/bin/env bash
# shellcheck disable=SC2016 # the stub scripts written below expand their variables when they run
# Tests for scripts/smoke-cask.sh with stub brew, codesign and xcrun. Runs on macOS (uses PlistBuddy).
# Usage: scripts/tests/test-smoke-cask.sh   (prints "PASS: n tests" and exits 0, or names each failure)
set -uo pipefail
root="$(cd "$(dirname "$0")/../.." && pwd)"
smoke="${root}/scripts/smoke-cask.sh"
work=$(mktemp -d)
trap 'rm -rf "${work}"' EXIT
mkdir -p "${work}/bin" "${work}/apps"

# Stub brew: answers come from STUB_* variables.
cat >"${work}/bin/brew" <<'STUB'
#!/usr/bin/env bash
case "$1 ${2:-}" in
  "tap ") printf '%s' "${STUB_TAPS:-}" ;;
  "trust --json=v1") [[ "${STUB_TRUST_RC:-0}" -eq 0 ]] || exit "${STUB_TRUST_RC}"; printf '%s' "${STUB_TRUST:-}" ;;
  "list --cask") printf '%s' "${STUB_CASKS:-}" ;;
  "info --cask") printf '%s' "${STUB_INFO:-}" ;;
  "--repository "*) printf '%s\n' "${STUB_REPO:-}" ;;
  *) echo "stub brew: unexpected $*" >&2; exit 99 ;;
esac
STUB
printf '#!/usr/bin/env bash\nexit "${STUB_CODESIGN_RC:-0}"\n' >"${work}/bin/codesign"
printf '#!/usr/bin/env bash\nexit "${STUB_STAPLER_RC:-0}"\n' >"${work}/bin/xcrun"
chmod +x "${work}/bin/"*
export PATH="${work}/bin:${PATH}" SMOKE_APPS_DIR="${work}/apps"

empty_trust='{"taps":[],"formulae":[],"casks":[],"commands":[]}'
info_ok='{"casks":[{"version":"3.1.0","installed":"3.1.0"}]}'
make_app() { # make_app <bundle-id> <short-version>
  rm -rf "${work}/apps/TimeTug.app"
  mkdir -p "${work}/apps/TimeTug.app/Contents"
  /usr/libexec/PlistBuddy -c "Add :CFBundleIdentifier string $1" \
    -c "Add :CFBundleShortVersionString string $2" "${work}/apps/TimeTug.app/Contents/Info.plist" >/dev/null
}

passed=0 failed=0
# check <name> <expected exit> <expected output substring> -- <smoke args...>  (environment set by caller via env)
check() {
  local name="$1" want_rc="$2" want_out="$3" out rc
  shift 4
  out=$("${smoke}" "$@" 2>&1)
  rc=$?
  if [[ ${rc} -eq ${want_rc} && "${out}" == *"${want_out}"* ]]
  then
    passed=$((passed + 1))
  else
    failed=$((failed + 1))
    echo "FAIL: ${name}: exit ${rc} (want ${want_rc}), output: ${out}"
  fi
}
reset() {
  export STUB_TAPS=$'homebrew/cask\n' STUB_TRUST="${empty_trust}" STUB_TRUST_RC=0 STUB_CASKS=$'other\n' \
    STUB_INFO="${info_ok}" STUB_REPO="" STUB_CODESIGN_RC=0 STUB_STAPLER_RC=0
  rm -rf "${work}/apps/TimeTug.app"
}
B=(baseline binary-companion/tap timetug TimeTug.app)
V=(verify binary-companion/tap timetug TimeTug.app com.timetug.app)

reset; check "baseline clean" 0 "baseline clean" -- "${B[@]}"
reset; STUB_TAPS=$'binary-companion/tap\n'; check "baseline: already tapped" 1 "already tapped" -- "${B[@]}"
reset; STUB_TAPS=$'binary-companion/tap-other\n'; check "baseline: similar tap name is not a hit" 0 "baseline clean" -- "${B[@]}"
reset; STUB_TRUST='{"taps":["binary-companion/tap"],"formulae":[],"casks":[],"commands":[]}'
check "baseline: tap trusted" 1 "already trusts" -- "${B[@]}"
reset; STUB_TRUST='{"taps":[],"formulae":[],"casks":["binary-companion/tap/timetug"],"commands":[]}'
check "baseline: cask trusted" 1 "already trusts" -- "${B[@]}"
reset; STUB_TRUST_RC=1; check "baseline: no brew trust" 1 "predate brew trust" -- "${B[@]}"
reset; STUB_TRUST=''; check "baseline: brew trust prints no JSON" 1 "no JSON" -- "${B[@]}"
reset; STUB_TRUST='not json'; check "baseline: brew trust prints garbage" 1 "no JSON" -- "${B[@]}"
reset; STUB_CASKS=$'timetug\n'; check "baseline: cask installed" 1 "already installed" -- "${B[@]}"
reset; make_app com.timetug.app 3.1.0; check "baseline: app present" 1 "already exists" -- "${B[@]}"

reset; git init -q "${work}/tap"; git -C "${work}/tap" -c user.name=t -c user.email=t@t commit -q --allow-empty -m one
first=$(git -C "${work}/tap" rev-parse HEAD)
git -C "${work}/tap" -c user.name=t -c user.email=t@t commit -q --allow-empty -m two
STUB_REPO="${work}/tap"
check "contains: ancestor" 0 "contains ${first}" -- contains binary-companion/tap "${first}"
check "contains: missing commit" 1 "does not contain" -- contains binary-companion/tap 0123456789abcdef0123456789abcdef01234567
mkdir -p "${work}/notgit"
STUB_REPO="${work}/notgit"
check "contains: tap is not a git clone" 1 "is not a git clone" -- contains binary-companion/tap 0123456789abcdef0123456789abcdef01234567
mkdir -p "${work}/outer/inner"
git init -q "${work}/outer"
STUB_REPO="${work}/outer/inner"
check "contains: plain dir inside another repo" 1 "is not a git clone" -- contains binary-companion/tap 0123456789abcdef0123456789abcdef01234567
STUB_REPO="${work}/tap"

reset; make_app com.timetug.app 3.1.0; check "verify ok" 0 "verified binary-companion/tap/timetug 3.1.0" -- "${V[@]}"
reset; check "verify: app missing" 1 "is not installed" -- "${V[@]}"
reset; make_app com.example.other 3.1.0; check "verify: wrong bundle id" 1 "bundle identifier" -- "${V[@]}"
reset; make_app com.timetug.app 3.0.0; check "verify: app version differs" 1 "app version is '3.0.0'" -- "${V[@]}"
reset; make_app com.timetug.app 3.1.0; STUB_INFO='{"casks":[{"version":"3.1.0","installed":null}]}'
check "verify: cask not installed" 1 "installed version ''" -- "${V[@]}"
reset; make_app com.timetug.app 3.1.0-beta.1; STUB_INFO='{"casks":[{"version":"3.1.0-beta.1","installed":"3.1.0-beta.1"}]}'
check "verify: pre-release version" 1 "not a stable" -- "${V[@]}"
# Signature and notarization are diagnostics: they warn, they do not fail the smoke.
reset; make_app com.timetug.app 3.1.0; STUB_CODESIGN_RC=1
check "verify: bad signature warns" 0 "::warning::codesign --verify --deep --strict failed" -- "${V[@]}"
reset; make_app com.timetug.app 3.1.0; STUB_STAPLER_RC=65
check "verify: no ticket warns" 0 "::warning::no stapled notarization ticket" -- "${V[@]}"
reset; check "usage" 1 "usage:" -- bogus

if [[ ${failed} -ne 0 ]]
then
  echo "FAILED: ${failed} of $((passed + failed)) tests"
  exit 1
fi
echo "PASS: ${passed} tests"
```

- [ ] **Step 2: Make it executable and see it fail**

```bash
cd /Users/scottobryan/Source/binary-companion/homebrew-tap-16
chmod +x scripts/tests/test-smoke-cask.sh
scripts/tests/test-smoke-cask.sh | tail -1; echo "exit ${PIPESTATUS[0]}"
```

Expected: `FAILED: 23 of 23 tests` and `exit 1` (each failure says `scripts/smoke-cask.sh: No such file or directory`).

- [ ] **Step 3: Lint the test**

```bash
shellcheck scripts/tests/test-smoke-cask.sh && echo shellcheck-ok
```

Expected: `shellcheck-ok`.

- [ ] **Step 4: Commit**

```bash
git add scripts/tests/test-smoke-cask.sh
git commit -m "Add failing tests for the cask install smoke checks (#16)"
```

### Task 2: The smoke check script

**Files:**
- Create: `scripts/smoke-cask.sh`

- [ ] **Step 1: Write the script**

Create `scripts/smoke-cask.sh` with exactly:

```bash
#!/usr/bin/env bash
# Checks for .github/workflows/install-smoke.yml (issue #16). Each prints one line and exits 0, or prints
# a GitHub "::error::" line and exits 1.
#   scripts/smoke-cask.sh baseline <tap> <cask> <app>          nothing from the tap is present yet
#   scripts/smoke-cask.sh contains <tap> <sha>                 the tapped clone contains commit <sha>
#   scripts/smoke-cask.sh verify <tap> <cask> <app> <bundle-id> the installed app matches the tap's cask version
# Signature and notarization are diagnostics: each prints a "::warning::" line and the check still passes.
# SMOKE_APPS_DIR overrides /Applications (tests only).
set -euo pipefail
apps="${SMOKE_APPS_DIR:-/Applications}"

fail() {
  echo "::error::$*"
  exit 1
}

warn() {
  echo "::warning::$*"
}

baseline() {
  local tap="$1" cask="$2" app="$3" taps trust casks owner
  owner="${tap%%/*}/"
  taps=$(brew tap)
  if grep -qxF "${tap}" <<<"${taps}"
  then
    fail "baseline: ${tap} is already tapped"
  fi
  trust=$(brew trust --json=v1) || fail "baseline: 'brew trust --json=v1' failed; this Homebrew may predate brew trust"
  jq -e 'type == "object"' <<<"${trust}" >/dev/null 2>&1 ||
    fail "baseline: 'brew trust --json=v1' printed no JSON; cannot prove the trust list is clean"
  if jq -e --arg p "${owner}" '[.. | strings | select(startswith($p))] | length > 0' <<<"${trust}" >/dev/null
  then
    fail "baseline: Homebrew already trusts entries under ${owner}: ${trust}"
  fi
  casks=$(brew list --cask -1)
  if grep -qxF "${cask}" <<<"${casks}"
  then
    fail "baseline: cask ${cask} is already installed"
  fi
  [[ ! -e "${apps}/${app}" ]] || fail "baseline: ${apps}/${app} already exists"
  echo "baseline clean: ${tap} not tapped, no trust under ${owner}, ${cask} not installed, no ${apps}/${app}"
}

contains() {
  local tap="$1" sha="$2" repo
  repo=$(brew --repository "${tap}")
  [[ "$(git -C "${repo}" rev-parse --show-toplevel 2>/dev/null)" == "$(cd "${repo}" && pwd -P)" ]] ||
    fail "tap ${tap} at ${repo} is not a git clone"
  git -C "${repo}" merge-base --is-ancestor "${sha}" HEAD ||
    fail "tap ${tap} at $(git -C "${repo}" rev-parse HEAD) does not contain ${sha}"
  echo "tap ${tap} at $(git -C "${repo}" rev-parse HEAD) contains ${sha}"
}

verify() {
  local tap="$1" cask="$2" app="$3" bundle_id="$4" info version installed plist id short out
  info=$(brew info --cask --json=v2 "${tap}/${cask}")
  version=$(jq -r '.casks[0].version // ""' <<<"${info}")
  installed=$(jq -r '.casks[0].installed // ""' <<<"${info}")
  [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "cask version '${version}' is not a stable x.y.z"
  [[ "${installed}" == "${version}" ]] || fail "installed version '${installed}' is not the cask version ${version}"
  plist="${apps}/${app}/Contents/Info.plist"
  [[ -f "${plist}" ]] || fail "${apps}/${app} is not installed"
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${plist}")
  short=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${plist}")
  [[ "${id}" == "${bundle_id}" ]] || fail "bundle identifier is '${id}', expected ${bundle_id}"
  [[ "${short}" == "${version}" ]] || fail "app version is '${short}', cask version is ${version}"
  if ! out=$(codesign --verify --deep --strict "${apps}/${app}" 2>&1)
  then
    warn "codesign --verify --deep --strict failed for ${apps}/${app}: ${out}"
  fi
  if ! out=$(xcrun stapler validate "${apps}/${app}" 2>&1)
  then
    warn "no stapled notarization ticket on ${apps}/${app}: ${out}"
  fi
  echo "verified ${tap}/${cask} ${version}: ${apps}/${app} is ${id} ${short}"
}

cmd="${1:-}"
shift || true
case "${cmd}" in
  baseline) [[ $# -eq 3 ]] || fail "usage: $0 baseline <tap> <cask> <app>"; baseline "$@" ;;
  contains) [[ $# -eq 2 ]] || fail "usage: $0 contains <tap> <sha>"; contains "$@" ;;
  verify) [[ $# -eq 4 ]] || fail "usage: $0 verify <tap> <cask> <app> <bundle-id>"; verify "$@" ;;
  *) fail "usage: $0 baseline|contains|verify ..." ;;
esac
```

- [ ] **Step 2: Run the tests green**

```bash
chmod +x scripts/smoke-cask.sh
scripts/tests/test-smoke-cask.sh
```

Expected: `PASS: 23 tests`, exit 0.

- [ ] **Step 3: Lint**

```bash
shellcheck scripts/smoke-cask.sh scripts/tests/test-smoke-cask.sh && echo shellcheck-ok
```

Expected: `shellcheck-ok`.

- [ ] **Step 4: Real red on this Mac (read-only)**

Scott's Mac has the tap and trusts it, so a real baseline must fail; this proves the checks read real Homebrew state. It changes nothing.

```bash
scripts/smoke-cask.sh baseline binary-companion/tap timetug TimeTug.app; echo "exit $?"
scripts/smoke-cask.sh contains binary-companion/tap "$(git rev-parse origin/main)"; echo "exit $?"
```

Expected: `::error::baseline: binary-companion/tap is already tapped` with `exit 1`; then `tap binary-companion/tap at <sha> contains <sha>` with `exit 0` (if the local tap is older than `origin/main`, `does not contain` and `exit 1` is also a correct result; record which). Do not run `brew update`, `brew untap`, `brew install` or `verify` locally.

- [ ] **Step 5: Commit**

```bash
git add scripts/smoke-cask.sh
git commit -m "Add cask install smoke checks: baseline, tap commit, installed bundle (#16)"
```

### Task 3: The workflow (security-sensitive)

**Files:**
- Create: `.github/workflows/install-smoke.yml`

- [ ] **Step 1: Red: actionlint rejects an unsafe draft**

Prove the lint gate catches the injection class this workflow must avoid:

```bash
cd /Users/scottobryan/Source/binary-companion/homebrew-tap-16
cat > .github/workflows/install-smoke.yml <<'EOF'
name: Install smoke
on: [workflow_dispatch]
jobs:
  timetug:
    runs-on: macos-latest
    steps:
      - run: echo "${{ github.event.head_commit.message }}"
EOF
actionlint .github/workflows/install-smoke.yml; echo "exit $?"
```

Expected: an `[expression]` error `"github.event.head_commit.message" is potentially untrusted` and `exit 1`.

- [ ] **Step 2: Write the workflow**

Replace `.github/workflows/install-smoke.yml` with exactly:

```yaml
# Installs the published TimeTug cask exactly as the README tells users to, on a fresh GitHub-hosted macOS runner,
# and checks the installed app (issue #16; design: docs/superpowers/specs/2026-12-09-cask-install-smoke-design.md).
# Trusted triggers only: a push to main that changes the cask (merged bump PRs) or a manual dispatch, never pull
# requests. The token has no permissions beyond reading this public repository; no secrets or variables are used.
# The checkout action is pinned to the same commit as ci.yml (the repository requires SHA pins).
name: Install smoke
on:
  push:
    branches: [main]
    paths: [Casks/timetug.rb]
  workflow_dispatch:
permissions:
  contents: read
defaults:
  run:
    shell: bash
env:
  TAP: binary-companion/tap
jobs:
  timetug:
    runs-on: macos-latest
    timeout-minutes: 30
    steps:
      - uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1
        with:
          persist-credentials: false
      - name: Record the runner and its Homebrew
        run: |
          sw_vers
          uname -m
          brew --version
          env | grep '^HOMEBREW_' | sort || true
      - name: Baseline is clean
        run: scripts/smoke-cask.sh baseline "$TAP" timetug TimeTug.app
      - name: brew tap binary-companion/tap
        run: brew tap binary-companion/tap
      - name: The tap contains the triggering commit
        run: scripts/smoke-cask.sh contains "$TAP" "$GITHUB_SHA"
      - name: brew trust binary-companion/tap
        run: brew trust binary-companion/tap
      - name: brew install --cask timetug
        run: brew install --cask timetug
      - name: Verify the installed app
        run: |
          scripts/smoke-cask.sh verify "$TAP" timetug TimeTug.app com.timetug.app
          brew --version
```

- [ ] **Step 3: Green: actionlint and the policy greps**

```bash
actionlint .github/workflows/install-smoke.yml && echo actionlint-ok
f=.github/workflows/install-smoke.yml
! grep -nE 'pull_request|workflow_run|schedule|issues|secrets\.|vars\.|environment:|write' "$f" && echo no-forbidden
grep -c 'uses:' "$f"
grep -n 'uses:' "$f"
! awk '/run: \|/{r=1;next} /^      - /{r=0} r && /\$\{\{/' "$f" | grep . && ! grep -nE 'run: .*\$\{\{' "$f" && echo no-expr-in-run
git diff --stat origin/main -- .github/workflows/ci.yml .github/workflows/bump.yml .github/workflows/pr-check.yml .github/workflows/track.yml .github/actionlint.yaml Casks README.md
```

Expected: `actionlint-ok`, `no-forbidden`, `1`, the one line `uses: actions/checkout@3d3c42e5aac5ba805825da76410c181273ba90b1 # v7.0.1`, `no-expr-in-run`, and an empty diff stat.

- [ ] **Step 4: Run CI's own style gate locally (optional, read-only)**

`CI` runs `brew style --cask binary-companion/tap`, which lints the tap's workflows with actionlint and its `actionlint.yaml`. A local `brew style` would lint the installed tap, not this worktree, so do not redirect taps; `CI` on the PR is the authority (Task 4).

- [ ] **Step 5: Commit**

```bash
git add .github/workflows/install-smoke.yml
git commit -m "Add Install smoke workflow: install the published cask on fresh macOS (#16)"
```

- [ ] **Step 6: GATE — security review**

Request the security review stage on the diff `git diff origin/main...HEAD`. Reviewer checks, each with evidence: triggers are exactly push-to-main-on-cask plus dispatch; no PR-family triggers; `permissions` is `contents: read` only; no secrets/vars/environments; only the pinned checkout with `persist-credentials: false`; no `${{ }}` in `run:`; event data limited to `GITHUB_SHA` from the environment; existing workflows unchanged. Fix findings in the workflow, not the tests, and re-run Task 3 Step 3.

### Task 4: Pull request

- [ ] **Step 1: Full local evidence**

```bash
cd /Users/scottobryan/Source/binary-companion/homebrew-tap-16
scripts/tests/test-smoke-cask.sh
shellcheck scripts/smoke-cask.sh scripts/tests/test-smoke-cask.sh && echo shellcheck-ok
actionlint && echo actionlint-ok
git log --oneline origin/main..HEAD
```

Expected: `PASS: 23 tests`, `shellcheck-ok`, `actionlint-ok` (all workflows), and the commits from this plan (docs commit plus Tasks 1–3).

- [ ] **Step 2: GATE — publish the branch as a PR (needs authorization)**

Only when authorized: push `claude/16-cask-install-smoke` and open a PR to `main` titled `Install smoke: install the published TimeTug cask on fresh macOS`, body: summary, `Fixes #<deployment issue>` (the deployment-only issue created and linked separately; needed because the body also says `Part of #16`, and the `PR issue link` check wants a closing keyword when any issue is mentioned), `Part of #16`, the trigger and permissions in one line each, the Step 1 output, the Task 3 Step 1 red, and "First hosted run: manual dispatch after merge (dispatch is only possible once the file is on main)." Do not write `Fixes #16`.

- [ ] **Step 3: PR checks**

```bash
gh pr checks <pr-number> --repo binary-companion/homebrew-tap --watch
```

Expected: `audit` (CI) and `pr-check` pass. Install smoke does **not** appear on the PR (it has no PR trigger); that is correct.

- [ ] **Step 4: GATE — Scott merges** (or explicitly approves a merge). Merging closes the deployment-only issue through `Fixes` and leaves #16 open.

### Task 5: First hosted run (acceptance)

- [ ] **Step 1: Confirm the workflow is on main**

```bash
gh workflow view install-smoke.yml --repo binary-companion/homebrew-tap
```

Expected: `Install smoke` with state `active`. (Merging this PR adds the workflow but does not change `Casks/timetug.rb`, so no push run starts by itself.)

- [ ] **Step 2: GATE — dispatch once (needs authorization)**

```bash
gh workflow run install-smoke.yml --repo binary-companion/homebrew-tap --ref main
sleep 10
gh run list --repo binary-companion/homebrew-tap --workflow install-smoke.yml --limit 1
gh run watch <run-id> --repo binary-companion/homebrew-tap --exit-status
```

Expected: the run concludes `success` in roughly 2–10 minutes.

- [ ] **Step 3: Read the log as evidence**

```bash
gh run view <run-id> --repo binary-companion/homebrew-tap --log | grep -E 'Homebrew [0-9]|baseline clean|contains|verified binary-companion/tap/timetug'
```

Expected lines: `Homebrew <version>` (twice), `baseline clean: binary-companion/tap not tapped, ...`, `tap binary-companion/tap at <sha> contains <sha>`, `verified binary-companion/tap/timetug 3.1.0: /Applications/TimeTug.app is com.timetug.app 3.1.0` (version is whatever `main`'s cask says), plus no `::warning::` lines from `verify` (signature and notarization are diagnostics: they warn, they do not fail the run).

If it fails: leave #16 open with the run link and the failing step. A baseline failure means the image changed (decide with Scott whether to clean up first or keep failing); a `brew trust` or `install` failure is the regression this workflow exists to catch, fix it in the tap or README, not by weakening the check.

- [ ] **Step 4: Close out #16 after the green run**

Comment on #16 with the run link and the four evidence lines, and edit its body to describe the final state (workflow, triggers, permissions, first green run), then close it as completed. Only an actual hosted pass closes #16; a failed run leaves it open. The `push` trigger is confirmed on the next merged bump PR; note that on #16 when it happens (not a blocker).
