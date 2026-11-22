#!/bin/sh
# shellcheck disable=SC2329
set -u

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
PATH="$PATH:$(go env GOPATH 2>/dev/null)/bin"
export PATH
LOG_DIR="${GATE_LOG_DIR:-$ROOT/.status/gate}"
mkdir -p "$LOG_DIR"
FAILED=0

run_check() {
  name="$1"
  shift
  log="$LOG_DIR/$name.log"
  if "$@" >"$log" 2>&1; then
    printf 'ok    %s\n' "$name"
  else
    FAILED=1
    printf 'FAIL  %s  (%s)\n' "$name" "$log"
    tail -n 15 "$log"
  fi
}

check_gofmt() {
  out="$(gofmt -l "$ROOT/go")"
  [ -z "$out" ] || { printf '%s\n' "$out"; return 1; }
}

check_swift_verify() {
  bin="$LOG_DIR/tessera_verify"
  swiftc -O "$ROOT"/swift/Sources/TesseraCore/*.swift "$ROOT"/swift/Tools/verify/*.swift -o "$bin" &&
    "$bin" "$ROOT/spec" "$ROOT/go/internal/importers/testdata"
}

check_govuln() {
  dir="$LOG_DIR/vuln"
  mkdir -p "$dir"
  for os in darwin linux windows; do
    GOOS="$os" GOARCH=arm64 CGO_ENABLED=0 go -C "$ROOT/go" build -o "$dir/tess-$os" ./cmd/tess || return 1
    govulncheck -mode=binary "$dir/tess-$os" || return 1
  done
}

# Derived data sits outside the repository: a failing hosted test opens its object files, which never returns under a privacy-protected folder.
derived_data() {
  dd="${GATE_DD_DIR:-$HOME/Library/Caches/tessera-gate/$(printf '%s' "$ROOT" | shasum | cut -c1-12)}"
  mkdir -p "$dd" || return 1
  if [ ! -L "$LOG_DIR/dd" ]; then
    rm -rf "$LOG_DIR/dd"
    ln -s "$dd" "$LOG_DIR/dd"
  fi
  printf '%s' "$dd"
}

AD_HOC_ENTITLEMENTS=App/Resources/Tessera-AdHoc.entitlements
KEYCHAIN_GROUPS="[\"\$(AppIdentifierPrefix)\$(PRODUCT_BUNDLE_IDENTIFIER)\"]"

check_entitlements() {
  dir="$LOG_DIR/entitlements"
  main="$ROOT/swift/App/Resources/Tessera.entitlements"
  mkdir -p "$dir" || return 1
  groups="$(plutil -extract keychain-access-groups json -o - "$main")" || return 1
  [ "$groups" = "$KEYCHAIN_GROUPS" ] || { printf 'keychain-access-groups: %s\n' "$groups"; return 1; }
  cp "$main" "$dir/main-without-groups.plist" &&
    plutil -remove keychain-access-groups "$dir/main-without-groups.plist" &&
    plutil -convert json -r -o "$dir/main.json" "$dir/main-without-groups.plist" &&
    plutil -convert json -r -o "$dir/adhoc.json" "$ROOT/swift/$AD_HOC_ENTITLEMENTS" || return 1
  diff "$dir/main.json" "$dir/adhoc.json"
}

check_app_build() {
  build_log="$LOG_DIR/xcodebuild.log"
  dd="$(derived_data)" || return 1
  cd "$ROOT/swift" && xcodegen generate || return 1
  xcodebuild -project Tessera.xcodeproj -scheme Tessera -configuration Debug \
    -derivedDataPath "$dd" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_ENTITLEMENTS="$AD_HOC_ENTITLEMENTS" \
    DEVELOPMENT_TEAM= SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
    build-for-testing >"$build_log" 2>&1 || {
    grep -E "\.swift:[0-9]+:[0-9]+: (error|warning)" "$build_log" | sort -u | head -n 40
    tail -n 5 "$build_log"
    return 1
  }
}

check_linux() {
  "$ROOT/test/linux/run.sh" --go-test
}

check_go_test_time() {
  env XDG_DATA_HOME="$LOG_DIR/xdg" TESSERA_VAULT= go -C "$ROOT/go" test -count=1 ./internal/detect ./internal/importers ./internal/timetest &&
    env XDG_DATA_HOME="$LOG_DIR/xdg" TESSERA_VAULT= go -C "$ROOT/go" test -count=1 -run 'TimeGrowsLinearly$' ./cmd/tess
}

# The CLI links no HTTP, TLS or other network client code on any platform it ships for.
check_go_no_network() {
  for target_os in darwin linux windows; do
    found="$(GOOS="$target_os" go -C "$ROOT/go" list -deps ./cmd/tess |
      grep -E '^(net/http|net/rpc|net/smtp|net/mail|net/textproto|crypto/tls|golang\.org/x/net)(/|$)')"
    [ -z "$found" ] || { printf '%s links:\n%s\n' "$target_os" "$found"; return 1; }
  done
}

gate_go() {
  run_check go-build go -C "$ROOT/go" build ./...
  run_check go-no-network check_go_no_network
  run_check go-vet go -C "$ROOT/go" vet ./...
  run_check go-vet-debug go -C "$ROOT/go" vet -tags tess_debug ./...
  run_check go-fmt check_gofmt
  run_check go-vet-gendocs go -C "$ROOT/go" vet -tags gendocs ./cmd/tess
  run_check go-test-gendocs env XDG_DATA_HOME="$LOG_DIR/xdg" TESSERA_VAULT= go -C "$ROOT/go" test -race -tags gendocs ./cmd/tess
  run_check go-test env XDG_DATA_HOME="$LOG_DIR/xdg" TESSERA_VAULT= go -C "$ROOT/go" test -race ./...
  run_check go-test-time check_go_test_time
  if command -v govulncheck >/dev/null 2>&1; then
    run_check go-vuln check_govuln
  fi
  if command -v staticcheck >/dev/null 2>&1; then
    run_check go-staticcheck sh -c "cd '$ROOT/go' && staticcheck ./..."
  fi
  for target_os in linux windows; do
    run_check "go-vet-$target_os" env GOOS="$target_os" GOARCH=amd64 go -C "$ROOT/go" vet ./...
    run_check "go-staticcheck-$target_os" sh -c "cd '$ROOT/go' && GOOS=$target_os GOARCH=amd64 staticcheck ./..."
  done
  for target in linux/amd64 linux/arm64 windows/amd64 windows/arm64 darwin/amd64; do
    run_check "go-cross-$(printf '%s' "$target" | tr / -)" \
      env GOOS="${target%/*}" GOARCH="${target#*/}" CGO_ENABLED=0 go -C "$ROOT/go" build -o /dev/null ./cmd/tess
  done
}

gate_swift() {
  run_check swift-verify check_swift_verify
  run_check swift-test sh -c "cd '$ROOT/swift' && swift test"
}

check_app_unit() {
  unit_log="$LOG_DIR/xcodebuild-unit.log"
  dd="$(derived_data)" || return 1
  cd "$ROOT/swift" || return 1
  xcodebuild -project Tessera.xcodeproj -scheme Tessera -configuration Debug \
    -derivedDataPath "$dd" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_ENTITLEMENTS="$AD_HOC_ENTITLEMENTS" \
    DEVELOPMENT_TEAM= SWIFT_TREAT_WARNINGS_AS_ERRORS=YES \
    -test-timeouts-enabled YES -default-test-execution-time-allowance 60 \
    -maximum-test-execution-time-allowance 120 \
    test -only-testing:TesseraAppTests >"$unit_log" 2>&1 || {
    grep -E "error:|failed|\.swift:[0-9]+: " "$unit_log" | sort -u | head -n 40
    tail -n 5 "$unit_log"
    return 1
  }
  grep -E "Executed [0-9]+ tests" "$unit_log" | tail -n 1
}

# The Release configuration is compiled under the development bundle id, so the system never registers a second copy of the shipping id. Never launched.
check_app_release_build() {
  build_log="$LOG_DIR/xcodebuild-release.log"
  dd="$(derived_data)-release" || return 1
  mkdir -p "$dd" || return 1
  cd "$ROOT/swift" || return 1
  xcodebuild -project Tessera.xcodeproj -scheme Tessera -configuration Release \
    -derivedDataPath "$dd" CODE_SIGN_STYLE=Manual CODE_SIGN_IDENTITY="-" \
    CODE_SIGN_ENTITLEMENTS="$AD_HOC_ENTITLEMENTS" DEVELOPMENT_TEAM= \
    PRODUCT_BUNDLE_IDENTIFIER=com.ibrahemid.tessera.dev ONLY_ACTIVE_ARCH=YES \
    SWIFT_TREAT_WARNINGS_AS_ERRORS=YES build >"$build_log" 2>&1 || {
    grep -E "\.swift:[0-9]+:[0-9]+: (error|warning)" "$build_log" | sort -u | head -n 40
    tail -n 5 "$build_log"
    return 1
  }
}

# Swift source lines under swift/App/Sources that match the pattern $1 outside a region compiled only with DEBUG.
# Text that matches $2 is ignored.
debug_only_violations() {
  # shellcheck disable=SC2016
  find "$ROOT/swift/App/Sources" -name '*.swift' -print0 | xargs -0 awk -v names="$1" -v allow="$2" '
    function cond_state(c) {
      gsub(/[ \t]/, "", c)
      if (c == "DEBUG") return "debug"
      if (c == "!DEBUG") return "release"
      if (c !~ /\|\|/ && (c ~ /^DEBUG&&/ || c ~ /&&DEBUG$/ || c ~ /&&DEBUG&&/)) return "debug"
      return "other"
    }
    FNR == 1 { depth = 0 }
    /^[ \t]*#if[ \t]/ {
      c = $0; sub(/^[ \t]*#if[ \t]+/, "", c); sub(/[ \t]*\/\/.*$/, "", c)
      depth++; state[depth] = cond_state(c); first[depth] = state[depth]; next
    }
    /^[ \t]*#elseif[ \t]/ { if (depth > 0) state[depth] = "other"; next }
    /^[ \t]*#else([ \t]|$)/ {
      if (depth > 0) {
        if (first[depth] == "debug") state[depth] = "release"
        else if (first[depth] == "release") state[depth] = "debug"
        else state[depth] = "other"
      }
      next
    }
    /^[ \t]*#endif/ { if (depth > 0) depth--; next }
    {
      line = $0
      if (allow != "") gsub(allow, "", line)
      if (line !~ names) next
      for (i = 1; i <= depth; i++) if (state[i] == "debug") next
      printf "%s:%d: %s\n", FILENAME, FNR, $0
    }
  ' | sed "s#^$ROOT/##"
}

# Launch switches, environment names, test doubles and harness types exist only in DEBUG builds, `--selftest` aside.
# The source is the proof: an optimized build keeps a string of 15 bytes or fewer in registers, where strings(1)
# cannot see it, and a type with no stored state leaves no name behind.
check_app_debug_only() {
  types="InMemoryKeyItemStore SoftwareEnclaveKey UITestOwnerAuthenticator SelfTestSE MarketingShot Screenshots ProcessSlot ProcessSlotError"
  rc=0
  found="$(debug_only_violations '"(--[a-z][a-z-]*|-uitest[a-z-]*|TESSERA_[A-Z_]+)"' '"--selftest"' | head -n 20)"
  [ -z "$found" ] || { printf 'launch switches or environment names outside #if DEBUG:\n%s\n' "$found"; rc=1; }
  for type_name in $types; do
    declared="(class|struct|enum|actor)[ \t]+$type_name([^A-Za-z0-9_]|\$)"
    grep -rqE --include='*.swift' "$declared" "$ROOT/swift/App/Sources" ||
      { printf '%s is not declared under swift/App/Sources: update the list in this check\n' "$type_name"; rc=1; }
    found="$(debug_only_violations "$declared" '')"
    [ -z "$found" ] || { printf 'declared outside #if DEBUG:\n%s\n' "$found"; rc=1; }
  done
  return "$rc"
}

# Unit tests take defaults suites from one pool, which reuses a fixed set of names, so a run leaves no new preference files.
check_app_test_defaults() {
  pool="swift/App/UnitTests/Support/TestDefaultsPool.swift"
  grep -qF 'UserDefaults(suiteName:' "$ROOT/$pool" ||
    { printf '%s builds no suite: update the path in this check\n' "$pool"; return 1; }
  found="$(grep -rnE --include='*.swift' '(UserDefaults|\.init)[[:space:]]*\(suiteName:|tessera\.tests[."]' "$ROOT/swift/App/UnitTests" |
    grep -vF "$ROOT/$pool:" | sed "s#^$ROOT/##" | head -n 20)"
  [ -z "$found" ] ||
    { printf 'defaults suites outside %s, use makeThrowawayDefaults() or makeSuiteName():\n%s\n' "$pool" "$found"; return 1; }
}

# Names strings(1) can see in a Release build: types with stored state and literals over 15 bytes.
check_app_release_symbols() {
  bin="$(derived_data)-release/Build/Products/Release/Tessera.app/Contents/MacOS/Tessera"
  [ -f "$bin" ] || { printf 'no Release binary at %s\n' "$bin"; return 1; }
  debug="$(derived_data)/Build/Products/Debug/Tessera.app/Contents/MacOS"
  debug_strings="$LOG_DIR/app-debug.strings"
  release_strings="$LOG_DIR/app-release.strings"
  cat "$debug/Tessera" "$debug/Tessera.debug.dylib" 2>/dev/null | strings -a >"$debug_strings"
  strings -a "$bin" >"$release_strings"
  rc=0
  for symbol in InMemoryKeyItemStore SoftwareEnclaveKey UITestOwnerAuthenticator com.ibrahemid.tessera.selftest \
    TESSERA_SHOT_CAPTURES TESSERA_ALLOW_CAPTURE; do
    grep -qF -- "$symbol" "$debug_strings" ||
      { printf '%s is not in the Debug build in %s, so its absence from Release proves nothing\n' "$symbol" "$debug"; rc=1; }
    if grep -qF -- "$symbol" "$release_strings"; then
      printf '%s is in the Release binary\n' "$symbol"
      rc=1
    fi
  done
  rm -f "$debug_strings" "$release_strings"
  return "$rc"
}

check_app_release_settings() (
  cd "$ROOT/swift" || exit 1
  settings="$(xcodebuild -project Tessera.xcodeproj -scheme Tessera -configuration Release -showBuildSettings 2>/dev/null)"
  conditions="$(printf '%s\n' "$settings" | sed -n 's/^ *SWIFT_ACTIVE_COMPILATION_CONDITIONS = //p' | head -n 1)"
  entitlements="$(printf '%s\n' "$settings" | sed -n 's/^ *CODE_SIGN_ENTITLEMENTS = //p' | head -n 1)"
  case " $conditions " in
    *' DEBUG '*) printf 'Release compiles with DEBUG: %s\n' "$conditions"; exit 1 ;;
  esac
  [ "$entitlements" = "App/Resources/Tessera.entitlements" ] || { printf 'Release entitlements are %s\n' "${entitlements:-unset}"; exit 1; }
  grep -q 'keychain-access-groups' "$entitlements" || { printf '%s lacks keychain-access-groups\n' "$entitlements"; exit 1; }
)

# A warning in the app's own Swift sources fails the gate: the three logs cover the Debug build, the tests and Release.
check_app_warnings() {
  found="$(cat "$LOG_DIR/xcodebuild.log" "$LOG_DIR/xcodebuild-unit.log" "$LOG_DIR/xcodebuild-release.log" 2>/dev/null |
    grep -E '\.swift:[0-9]+:[0-9]+: warning:' | sed "s#^$ROOT/##" | sort -u | head -n 20)"
  [ -z "$found" ] || { printf '%s\n' "$found"; return 1; }
}

# Text a person reads uses the ellipsis character; three dots closing a string literal are a typing slip.
check_app_ellipsis() {
  found="$(grep -rnE --include='*.swift' '[A-Za-z0-9 ]\.\.\."' "$ROOT/swift/App/Sources")"
  [ -z "$found" ] || { printf '%s\n' "$found"; return 1; }
}

# Skipped tests and expected failures pass the run but prove nothing. GATE_STRICT=1 turns either into a failure.
report_app_skips() {
  unit_log="$LOG_DIR/xcodebuild-unit.log"
  [ -f "$unit_log" ] || return 0
  skipped="$(grep -E 'Executed [0-9]+ tests?, with ' "$unit_log" | tail -n 1 |
    sed -n 's/.* \([0-9][0-9]*\) tests* skipped.*/\1/p')"
  expected_lines="$(grep -i 'expected failure' "$unit_log" | sort -u)"
  expected=0
  [ -z "$expected_lines" ] || expected="$(printf '%s\n' "$expected_lines" | wc -l | tr -d ' ')"
  for unproven in "skipped ${skipped:-0} tests" "logged $expected expected failure lines"; do
    case $unproven in
      *' 0 '*) continue ;;
    esac
    if [ "${GATE_STRICT:-0}" = 1 ]; then
      FAILED=1
      printf 'FAIL  app-unit %s  (%s)\n' "$unproven" "$unit_log"
    else
      printf 'note  app-unit %s  (%s)\n' "$unproven" "$unit_log"
    fi
  done
  [ -z "$expected_lines" ] || printf '%s\n' "$expected_lines" | head -n 12
}

gate_app() {
  run_check app-entitlements check_entitlements
  run_check app-ellipsis check_app_ellipsis
  run_check app-debug-only check_app_debug_only
  run_check app-test-defaults check_app_test_defaults
  run_check app-build check_app_build
  run_check app-unit check_app_unit
  report_app_skips
  run_check app-release-build check_app_release_build
  run_check app-release-symbols check_app_release_symbols
  run_check app-release-settings check_app_release_settings
  run_check app-warnings check_app_warnings
}

gate_shell() {
  run_check shellcheck shellcheck "$ROOT/install.sh" "$ROOT/test/install_test.sh" "$ROOT/scripts/gate.sh" \
    "$ROOT/scripts/release-check.sh" "$ROOT/test/linux/run.sh" "$ROOT/test/linux/digest.sh" \
    "$ROOT/test/linux/fake-slurp" \
    "$ROOT/integrations/alfred/build.sh"
  run_check install-test "$ROOT/test/install_test.sh"
}

gate_site() {
  run_check site-test sh -c "cd '$ROOT/site' && node --test scripts/release-model.test.mjs scripts/cli-docs.test.mjs"
  run_check site-cli-docs sh -c "cd '$ROOT/site' && node scripts/cli-docs.mjs --check"
  run_check site-build sh -c "cd '$ROOT/site' && npm run build --silent"
  run_check site-dist sh -c "cd '$ROOT/site' && node scripts/check-dist.mjs dist"
}

check_raycast_deps() (
  cd "$ROOT/integrations/raycast" || exit 1
  [ -d node_modules ] || npm ci --no-audit --no-fund
)

check_integrations_real_tess() (
  dir="$LOG_DIR/integrations-tess"
  rm -rf "$dir"
  mkdir -p "$dir/home" "$dir/xdg" || exit 1
  go -C "$ROOT/go" build -o "$dir/tess" ./cmd/tess || exit 1
  HOME="$dir/home"
  XDG_DATA_HOME="$dir/xdg"
  TESSERA_VAULT="$dir/vault.json"
  TESSERA_PASSPHRASE=test-passphrase-1
  TESS_TEST_BINARY="$dir/tess"
  export HOME XDG_DATA_HOME TESSERA_VAULT TESSERA_PASSPHRASE TESS_TEST_BINARY
  "$dir/tess" vault init </dev/null || exit 1
  printf '%s\n' \
    'otpauth://totp/GitHub:alice@example.com?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=GitHub' \
    'otpauth://hotp/Bank:bob?secret=GEZDGNBVGY3TQOJQGEZDGNBVGY3TQOJQ&issuer=Bank&counter=3' \
    'otpauth://totp/Steam:gamer?secret=JBSWY3DPEHPK3PXP&issuer=Steam&encoder=steam' |
    "$dir/tess" add - || exit 1
  (cd "$ROOT/integrations/raycast" && ./node_modules/.bin/vitest run test/real-tess.test.ts) >"$dir/raycast.out" 2>&1
  raycast_status=$?
  cat "$dir/raycast.out"
  [ "$raycast_status" -eq 0 ] || exit 1
  if grep -q skipped "$dir/raycast.out"; then exit 1; fi
  (cd "$ROOT/integrations/alfred" && node --test --test-reporter=tap test/real-tess.test.mjs) >"$dir/alfred.out" 2>&1
  alfred_status=$?
  cat "$dir/alfred.out"
  [ "$alfred_status" -eq 0 ] || exit 1
  grep -q '^# skipped 0$' "$dir/alfred.out"
)

gate_integrations() {
  raycast="$ROOT/integrations/raycast"
  alfred="$ROOT/integrations/alfred"
  unit_env="env -u TESS_TEST_BINARY -u TESSERA_VAULT -u TESSERA_PASSPHRASE"
  run_check raycast-deps check_raycast_deps
  run_check raycast-build sh -c "cd '$raycast' && ./node_modules/.bin/ray build --output dist"
  run_check raycast-eslint sh -c "cd '$raycast' && ./node_modules/.bin/eslint src test"
  run_check raycast-prettier sh -c "cd '$raycast' && ./node_modules/.bin/prettier --check src test package.json README.md"
  run_check raycast-tsc sh -c "cd '$raycast' && ./node_modules/.bin/tsc --noEmit"
  run_check raycast-vitest sh -c "cd '$raycast' && $unit_env ./node_modules/.bin/vitest run"
  run_check alfred-test sh -c "cd '$alfred' && $unit_env node --test 'test/*.test.mjs'"
  run_check alfred-plist plutil -lint "$alfred/workflow/info.plist"
  run_check alfred-build "$alfred/build.sh"
  run_check integrations-real-tess check_integrations_real_tess
}

gate_release() {
  "$ROOT/scripts/release-check.sh" || FAILED=1
}

gate_linux() {
  run_check linux-test check_linux
  dist="$LOG_DIR/release/tree-a/go/dist"
  if [ -d "$dist" ]; then
    GATE_LINUX_DIST="$dist" "$ROOT/test/linux/run.sh" || FAILED=1
  else
    "$ROOT/test/linux/run.sh" || FAILED=1
  fi
}

[ "$#" -gt 0 ] || set -- go swift app shell
for target in "$@"; do
  case "$target" in
    go) gate_go ;;
    swift) gate_swift ;;
    app) gate_app ;;
    shell) gate_shell ;;
    site) gate_site ;;
    integrations) gate_integrations ;;
    release) gate_release ;;
    linux) gate_linux ;;
    all) gate_go; gate_swift; gate_app; gate_shell; gate_site; gate_integrations; gate_release; gate_linux ;;
    *) printf 'unknown target: %s\n' "$target"; exit 2 ;;
  esac
done
exit "$FAILED"
