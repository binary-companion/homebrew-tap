# Published cask install smoke: design

Issue: [binary-companion/homebrew-tap#16](https://github.com/binary-companion/homebrew-tap/issues/16) (follow-up to #7).
Status: approach approved by Scott on 2026-12-09 (trigger, runner, read-only permissions, no custom credentials, no
PR gate). Implementation plan: `docs/superpowers/plans/2026-12-09-cask-install-smoke.md`.

## Problem

`CI` (`.github/workflows/ci.yml`) runs `brew style` and `brew audit` against a symlinked checkout. It never runs
what a user runs, so it cannot catch the regressions #7 found: Homebrew refusing an untrusted tap, an install that
fails, or a cask whose `version` does not match the app in the DMG.

## Decision

Add `.github/workflows/install-smoke.yml` ("Install smoke"). On a fresh GitHub-hosted macOS runner it runs the
README's three commands, then checks the installed app. The checks live in `scripts/smoke-cask.sh` (with
`scripts/tests/test-smoke-cask.sh`) so they are tested before any hosted run. `ci.yml`, `bump.yml`, `pr-check.yml`,
`track.yml` and `.github/actionlint.yaml` stay unchanged.

### Trigger (approved; do not widen)

```yaml
on:
  push:
    branches: [main]
    paths: [Casks/timetug.rb]
  workflow_dispatch:
```

- `push` to `main` touching the cask: every merged bump PR. Bump PRs are merged by a person, so the push event
  fires. (Pushes made with `GITHUB_TOKEN` start no workflows; `bump.yml` only pushes `bump/*` branches.)
- `workflow_dispatch`: on demand, including the first run. GitHub offers it only once the file is on the default
  branch, and only to users with write access.
- No `pull_request`, `pull_request_target`, `workflow_run`, `schedule` or `issue*` triggers. Not a required check:
  the `Protect main` ruleset (PR required, no force push or deletion) has no required status checks, and nothing
  here adds one.
- Rejected: adding the workflow's own path to `paths` so it self-runs on merge. It widens the approved trigger; the
  first run is a manual dispatch instead.

### Runner and clean baseline

- `runs-on: macos-latest` (as `CI`), Homebrew as preinstalled. Do not update, pin or reinstall Homebrew and do not
  set `HOMEBREW_NO_AUTO_UPDATE`: users get Homebrew's normal behaviour, so the smoke does too. Log `sw_vers`,
  `uname -m`, `brew --version` and the image's `HOMEBREW_*` variables first, and `brew --version` again at the end
  (auto-update may move it), so failures can be tied to an image or Homebrew change.
- Runner VMs are fresh, but the image could ship taps, trust entries or apps. Assert, do not assume, before the
  first `brew tap` (`smoke-cask.sh baseline`):
  1. `binary-companion/tap` is not in `brew tap` (exact line match).
  2. `brew trust --json=v1` holds no string starting with `binary-companion/` (taps, casks, formulae, commands).
     If `brew trust` itself fails, fail with "this Homebrew may predate brew trust".
  3. `timetug` is not in `brew list --cask -1` and `/Applications/TimeTug.app` does not exist.

### Steps users run (verbatim from the README)

`brew tap binary-companion/tap`, `brew trust binary-companion/tap`, `brew install --cask timetug`: three separate
steps so the log shows which one broke; the install uses the unqualified token as the README does. Between tap and
trust, `smoke-cask.sh contains` asserts the tapped clone has the triggering commit (`git merge-base --is-ancestor
"$GITHUB_SHA" HEAD`), proving the run tested at least that commit. The app is never launched.

### Verification (`smoke-cask.sh verify`)

- Expected version = the tapped cask's `version` from `brew info --cask --json=v2 binary-companion/tap/timetug`; it
  must be stable `x.y.z` and equal the same JSON's `installed`. It comes from the tapped `main`, not `$GITHUB_SHA`,
  because a later merge may have moved `main` and the install follows `main`.
- `/Applications/TimeTug.app/Contents/Info.plist`: `CFBundleIdentifier` = `com.timetug.app` and
  `CFBundleShortVersionString` = expected version.
- `codesign --verify --deep --strict` and `xcrun stapler validate` are run as diagnostics: a failure prints a
  GitHub `::warning::` with the reason and the run continues. They are not new mandatory gates: the smoke proves
  the install and the version, not Apple's signing infrastructure. Both are offline checks of the bundle; neither
  launches it.
- Pre-checked 2026-12-09 on the published `TimeTug-3.1.0.dmg` (sha256 matches the cask): `com.timetug.app`, short
  version `3.1.0`, strict codesign OK, ticket stapled. So the diagnostics are expected to be quiet today.

### Least privilege

- `permissions: contents: read` (only for the checkout; the repo is public). No secrets, variables, environments or
  `HOMEBREW_GITHUB_API_TOKEN`; nothing added to `actionlint.yaml`.
- One action: `actions/checkout` pinned to the commit `ci.yml` already uses (`3d3c42e…` v7.0.1) with
  `persist-credentials: false`. This satisfies the repo's `sha_pinning_required` and GitHub-owned-only policy.
- No `${{ }}` expressions in `run:` scripts; the only event datum used is `GITHUB_SHA` from the environment.
- `defaults.run.shell: bash` (adds `-eo pipefail`), `timeout-minutes: 30`.

## Threat model (security-sensitive: yes)

The workflow is a CI trust boundary (which events run code, with which token), so the workflow task is
security-sensitive and goes through the security review stage. The issue also requires an independent review of
trigger scope and least privilege.

| Boundary / asset | Threat | Mitigation |
| --- | --- | --- |
| Trigger → runner | Untrusted PR code (forks, branches) runs in the workflow | No PR-family or `workflow_run` triggers. `push` only on `main`, which needs a merged PR. Dispatch (any ref) needs write access, i.e. already-trusted people. |
| Token | A compromised step (brew, the DMG, an image tool) abuses `GITHUB_TOKEN` | Token can only read a public repo; `persist-credentials: false` keeps it out of `.git/config`. No secrets exist in the job. |
| Script injection | Event fields (branch names, commit messages) interpolated into shell | None used; `GITHUB_SHA` (hex, set by GitHub) is read from the environment. actionlint's `expression` rule gates this. |
| Third-party code | `brew` and the downloaded app run on the VM | Accepted: the same code users run, on an ephemeral VM that holds nothing. DMG integrity is enforced by the cask `sha256`. |
| Action supply chain | A `uses:` dependency is swapped | Only `actions/checkout`, SHA-pinned (repo policy enforces pins). |

Residual risk: low. Expected failure mode is noise (image or Homebrew drift), not leakage.

## Testing

- Unit: `scripts/tests/test-smoke-cask.sh` stubs `brew`, `codesign` and `xcrun` and builds fake bundles with
  `PlistBuddy`; red before `smoke-cask.sh` exists, green after (23 cases: a clean and each dirty baseline, missing
  or unparseable `brew trust`, commit contained or not or the tap not a clone, wrong id, wrong version, uninstalled
  cask, pre-release version, bad signature warning, no-ticket warning, usage). A real red: `smoke-cask.sh baseline`
  on a developer Mac that has the tap must fail.
- Static: `shellcheck` on both scripts; `actionlint` on the workflow (also run by `brew style` in `CI`), with a
  deliberate red (an untrusted `${{ }}` in `run:` is rejected) before green; grep gates for the trigger and
  permissions.
- Hosted: the first manual dispatch on `main` after merge. Its log is the acceptance evidence. The `push` path is
  observed on the next merged bump PR (record it on #16; not a blocker for closing).

## Not in scope

Launching the app, upgrades, `zap`, other casks, Intel runners, failure notifications beyond GitHub's default
email, and the one-time install proof for #7.

## Review gates

1. This design and the plan are reviewed before any workflow change.
2. Workflow PR that closes a deployment-only issue (`Fixes #<deployment issue>`) and mentions #16 only as
   `Part of #16`. #16 stays open until the first hosted run passes; the merge must not auto-close it. Local test,
   shellcheck and actionlint output in the PR body; `CI` and `PR issue link` green.
3. Independent security review of trigger scope and least privilege, before merge.
4. Scott merges (or approves the merge).
5. After merge, one dispatch on `main`. The green run must show baseline, tap, contains, trust, install and verify.
   Link it on #16 and make #16's body describe the final state, then close #16. A failed run leaves #16 open with
   the log link; a cancellation or missing run is not a pass.
