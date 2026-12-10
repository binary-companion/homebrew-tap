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
  if grep -qxF "${tap}" <<< "${taps}"; then
    fail "baseline: ${tap} is already tapped"
  fi
  trust=$(brew trust --json=v1) || fail "baseline: 'brew trust --json=v1' failed; this Homebrew may predate brew trust"
  jq -e 'type == "object"' <<< "${trust}" > /dev/null 2>&1 ||
    fail "baseline: 'brew trust --json=v1' printed no JSON; cannot prove the trust list is clean"
  if jq -e --arg p "${owner}" '[.. | strings | select(startswith($p))] | length > 0' <<< "${trust}" > /dev/null; then
    fail "baseline: Homebrew already trusts entries under ${owner}: ${trust}"
  fi
  casks=$(brew list --cask -1)
  if grep -qxF "${cask}" <<< "${casks}"; then
    fail "baseline: cask ${cask} is already installed"
  fi
  [[ ! -e "${apps}/${app}" ]] || fail "baseline: ${apps}/${app} already exists"
  echo "baseline clean: ${tap} not tapped, no trust under ${owner}, ${cask} not installed, no ${apps}/${app}"
}

contains() {
  local tap="$1" sha="$2" repo top physical head
  repo=$(brew --repository "${tap}")
  top=$(git -C "${repo}" rev-parse --show-toplevel 2> /dev/null) ||
    fail "tap ${tap} at ${repo} is not a git clone"
  physical=$(cd "${repo}" && pwd -P) || fail "cannot resolve tap directory ${repo}"
  [[ "${top}" == "${physical}" ]] || fail "tap ${tap} at ${repo} is not a git clone"
  head=$(git -C "${repo}" rev-parse HEAD) || fail "cannot read HEAD for tap ${tap} at ${repo}"
  git -C "${repo}" merge-base --is-ancestor "${sha}" "${head}" ||
    fail "tap ${tap} at ${head} does not contain ${sha}"
  echo "tap ${tap} at ${head} contains ${sha}"
}

verify() {
  local tap="$1" cask="$2" app="$3" bundle_id="$4" info version installed plist id short out
  info=$(brew info --cask --json=v2 "${tap}/${cask}")
  version=$(jq -r '.casks[0].version // ""' <<< "${info}")
  installed=$(jq -r '.casks[0].installed // ""' <<< "${info}")
  [[ "${version}" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ ]] || fail "cask version '${version}' is not a stable x.y.z"
  [[ "${installed}" == "${version}" ]] || fail "installed version '${installed}' is not the cask version ${version}"
  plist="${apps}/${app}/Contents/Info.plist"
  [[ -f "${plist}" ]] || fail "${apps}/${app} is not installed"
  id=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "${plist}")
  short=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "${plist}")
  [[ "${id}" == "${bundle_id}" ]] || fail "bundle identifier is '${id}', expected ${bundle_id}"
  [[ "${short}" == "${version}" ]] || fail "app version is '${short}', cask version is ${version}"
  if ! out=$(codesign --verify --deep --strict "${apps}/${app}" 2>&1); then
    warn "codesign --verify --deep --strict failed for ${apps}/${app}: ${out}"
  fi
  if ! out=$(xcrun stapler validate "${apps}/${app}" 2>&1); then
    warn "no stapled notarization ticket on ${apps}/${app}: ${out}"
  fi
  echo "verified ${tap}/${cask} ${version}: ${apps}/${app} is ${id} ${short}"
}

cmd="${1:-}"
shift || true
case "${cmd}" in
  baseline)
    [[ $# -eq 3 ]] || fail "usage: $0 baseline <tap> <cask> <app>"
    baseline "$@"
    ;;
  contains)
    [[ $# -eq 2 ]] || fail "usage: $0 contains <tap> <sha>"
    contains "$@"
    ;;
  verify)
    [[ $# -eq 4 ]] || fail "usage: $0 verify <tap> <cask> <app> <bundle-id>"
    verify "$@"
    ;;
  *) fail "usage: $0 baseline|contains|verify ..." ;;
esac
