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
