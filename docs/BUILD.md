# Building and testing Tessera

## Toolchains

| Tool | Version | Where it is set |
|------|---------|-----------------|
| Go | 1.27.5 | `go/go.mod` (CI's setup-go reads it) |
| Go in the Linux containers | `golang:1.27` image | `test/linux/run.sh` |
| staticcheck | 2026.2.2 | `.github/workflows/ci.yml` |
| govulncheck | v1.10.0 | `.github/workflows/ci.yml` |
| goreleaser | v2.20.2 | `.github/workflows/release.yml`, `scripts/release-check.sh` |
| cosign | v3.1.4 | `.github/workflows/release.yml` |
| Swift | tools 6.0, language mode 6.0 | `swift/Package.swift`, `swift/project.yml` |
| Xcode | 26.6 on CI (`macos-26`) | `.github/workflows/ci.yml` |
| xcodegen | 2.45.4 on CI | `.github/workflows/ci.yml` |
| Node | 26 on CI; the site needs 22.23.4 or later | `.github/workflows/ci.yml`, `.github/workflows/site.yml`; the `astro` engine range in `site/package-lock.json` |

The app targets macOS 14.0.

## Go CLI

```sh
go -C go build ./...
go -C go vet ./...
go -C go test -race ./...
go -C go build -o tess ./cmd/tess
```

## The gate script

`scripts/gate.sh [target...]` runs every check for the named targets and prints
one `ok` or `FAIL` line per check. With no target it runs `go swift app shell`;
`all` runs every target. Each check writes its output to
`.status/gate/<check>.log` (`GATE_LOG_DIR` moves the folder), and the script
exits non-zero when any check failed. It adds `$(go env GOPATH)/bin` to `PATH`.

| Target | Checks | Needs |
|--------|--------|-------|
| `go` | `go-build`; `go-no-network`: `tess` links none of `net/http`, `net/rpc`, `net/smtp`, `net/mail`, `net/textproto`, `crypto/tls` and `golang.org/x/net` for darwin, linux or windows; vet, `go-vet-debug` (vet with the `tess_debug` tag, the build that allows a debugger on macOS), gofmt, the `gendocs` build tag's vet and tests, `go test -race ./...`; `go-test-time`: the packages with parse-time growth tests and the `tess` growth tests (`TimeGrowsLinearly`), which build only without `-race`, tested without it; vet and staticcheck for linux and windows (amd64); cross builds for linux and windows (amd64, arm64) and darwin/amd64. When installed: `go-vuln`, `govulncheck -mode=binary` on darwin, linux and windows arm64 builds, and `go-staticcheck` on the host | Go, staticcheck; govulncheck optional |
| `swift` | `swift-verify`: the interop verifier against `spec/` and the importer fixtures; `swift-test`: `swift test` | swiftc; full Xcode for `swift test` |
| `app` | `app-entitlements`: `keychain-access-groups` in `Tessera.entitlements` is a one-entry array holding `$(AppIdentifierPrefix)$(PRODUCT_BUNDLE_IDENTIFIER)`, and without it the file equals `Tessera-AdHoc.entitlements`; `app-ellipsis`: no Swift string literal in `App/Sources` ends with a letter, digit or space followed by three periods; `app-debug-only`: in `App/Sources`, every string literal that is a launch switch (`--name`, `-uitest`) or a `TESSERA_` environment name sits inside `#if DEBUG`, `--selftest` aside, and so do the declarations of the test doubles `InMemoryKeyItemStore`, `SoftwareEnclaveKey` and `UITestOwnerAuthenticator` and of `SelfTestSE`, `MarketingShot`, `Screenshots`, `ProcessSlot` and `ProcessSlotError`; `app-test-defaults`: under `App/UnitTests`, only `Support/TestDefaultsPool.swift` calls `UserDefaults(suiteName:)` or spells a `tessera.tests.` name; tests take suites from its pool through `makeThrowawayDefaults()` or `makeSuiteName()`, named `tessera.tests.<slot>.<n>` after the process's slot and the lowest index the test does not hold, and emptied when handed out and at teardown, so a run reuses the same preference files; `app-build`: Debug build for testing, signed ad hoc with `App/Resources/Tessera-AdHoc.entitlements`, warnings as errors; `app-unit`: the `TesseraAppTests` unit tests, 60 seconds per test by default and 120 at most; `app-release-build`: a Release build, signed ad hoc, warnings as errors; `app-release-symbols`: `strings` finds none of `InMemoryKeyItemStore`, `SoftwareEnclaveKey`, `UITestOwnerAuthenticator`, `com.ibrahemid.tessera.selftest`, `TESSERA_SHOT_CAPTURES` and `TESSERA_ALLOW_CAPTURE` in the Release binary and each of them in the Debug build (an optimized build keeps a literal of 15 bytes or fewer out of reach of `strings`, so `app-debug-only` covers the short switches); `app-release-settings`: the Release configuration compiles without `DEBUG` and signs with `App/Resources/Tessera.entitlements`, which carries `keychain-access-groups`; `app-warnings`: no Swift compiler warning in the Debug build, test and Release logs | full Xcode, xcodegen |
| `shell` | shellcheck on `install.sh`, `test/install_test.sh`, `scripts/gate.sh`, `scripts/release-check.sh`, `test/linux/run.sh`, `test/linux/digest.sh`, `test/linux/fake-slurp` and `integrations/alfred/build.sh`, then `test/install_test.sh` | shellcheck |
| `site` | `site-test`: `node --test scripts/release-model.test.mjs scripts/cli-docs.test.mjs`; `site-cli-docs`: `scripts/cli-docs.mjs --check`, which builds `tess` from `go/` and fails when `src/data/cli.json` differs from what it prints; `site-build`: `npm run build`; `site-dist`: `scripts/check-dist.mjs` on `dist/`, which checks one `h1` per page, a meta description of at most 160 characters, that root-relative links and anchors resolve, and that each `og:image` exists | Node 22.23.4 or later, Go, `npm ci` in `site/` first |
| `integrations` | Raycast build, eslint, prettier, tsc and vitest; Alfred tests, plist lint and build; both launchers' tests against a real `tess` and a scratch vault, which fail when any test is skipped | Node, Go; runs `npm ci` in `integrations/raycast` when `node_modules` is missing |
| `release` | `scripts/release-check.sh` (below) | Docker, a `vX.Y.Z` tag |
| `linux` | `linux-test`: `test/linux/run.sh --go-test`, `go vet` and `go test` in the `golang:1.27` container; then `test/linux/run.sh` with every suite (below), against the release check's packages when `.status/gate/release/tree-a/go/dist` exists | Docker |

The Go tests run with `XDG_DATA_HOME` set to `.status/gate/xdg` and
`TESSERA_VAULT` empty, so they never reach a real vault.

`app-unit` passes when tests are skipped or log expected failures, and the
gate then prints `note  app-unit skipped N tests` or
`note  app-unit logged N expected failure lines`. With `GATE_STRICT=1` each of
those lines is a `FAIL` and the gate exits non-zero.

### App build output

`app-build` runs `xcodegen generate` in `swift/` and builds into derived data
at `~/Library/Caches/tessera-gate/<id>`, where `<id>` is the first 12 hex
digits of the SHA-1 of the checkout path; `GATE_DD_DIR` overrides it.
`.status/gate/dd` links to it. It stays outside the checkout because a failing
hosted test opens its object files, and that never returns under a
privacy-protected folder such as `~/Desktop`. The xcodebuild output is
in `.status/gate/xcodebuild.log` and `.status/gate/xcodebuild-unit.log`.

`app-release-build` builds into the same path with `-release` appended and
logs to `.status/gate/xcodebuild-release.log`. It sets the bundle id to
`com.ibrahemid.tessera.dev`, builds only the active architecture, and the gate
never launches it.

The Debug app has the bundle id `com.ibrahemid.tessera.dev`; Release is
`com.ibrahemid.tessera`. A Debug build launched as `Tessera --shoot [outdir]`
renders every screen in light and dark to `<screen>-<variant>-<light|dark>.png`
and quits. Without `outdir` the files go to the app's temporary folder,
`~/Library/Containers/com.ibrahemid.tessera.dev/Data/tmp/tessera_shots/`. It
prints each file's path and needs macOS 14.4 or later.

## Swift core without Xcode

The interop verifier compiles `TesseraCore` with `swiftc` and checks it against
every shared vector and the importer fixtures:

```sh
swiftc -O swift/Sources/TesseraCore/*.swift swift/Tools/verify/*.swift -o /tmp/v
/tmp/v "$(pwd)/spec" "$(pwd)/go/internal/importers/testdata"
```

Expected: `ALL SWIFT INTEROP CHECKS PASSED`.

`argon2id` is the one primitive CryptoKit lacks. Tessera vendors the PHC
reference argon2 (portable `ref.c`, no SIMD, threads off) as the `CArgon2`
target, wrapped by `TesseraArgon2`. The passphrase wrap and the full Go to Swift
vault decrypt run under `swift test` in `swift/`, which needs full Xcode: the
Command Line Tools ship a broken SwiftPM.

## The macOS app

```sh
cd swift
xcodegen generate              # Tessera.xcodeproj from project.yml
open Tessera.xcodeproj
```

Set `DEVELOPMENT_TEAM` in the target's signing settings to build signed. See
`docs/APP_STORE.md` for distribution.

`Tessera.app/Contents/MacOS/Tessera --selftest` seals a throwaway vault, writes it
to the sandbox's temporary folder, reads it back and opens it, prints
`SELFTEST PASS` or `SELFTEST FAIL` and exits. It never opens a vault that holds
accounts. It is the one launch switch a Release build honours; the others compile
only with `DEBUG`.

## Linux container suites

`test/linux/run.sh [suite...]` builds static `tess` binaries and Go test
binaries into `.status/gate/linux/bin/<arch>`, then runs each suite in each
distro's container: `debian`, `ubuntu`, `fedora`, `alpine` and `arch`
(`GATE_LINUX_DISTROS` picks a subset). The Docker server's architecture,
amd64 or arm64, sets the architecture of the binaries and images; Arch always
runs as amd64. Suite containers run with `--rm --init --network none` and the
checkout mounted read-only at `/src`. Every suite runs as uid 1000 except
`package`, which runs as root; `keyctl` runs with seccomp unconfined and the
two Wayland suites with `SYS_NICE`. Logs go to
`.status/gate/linux/<distro>-<suite>.log`.

Every Docker step after the daemon check has a time bound, so an engine that
hangs fails the step:

| Step | Bound | On failure |
|------|-------|------------|
| Docker check | none | `FAIL  docker: the daemon is not reachable` or `FAIL  docker: unsupported server architecture <arch>`; the run stops |
| Binary build, per architecture | none | `FAIL  build <arch>`; the run stops |
| Image build, per distro | 1200 s | `FAIL  <distro> image`, with `timed out after 1200s` when the bound ends it; that distro's suites are skipped |
| Mount check, once, in the first image (`golang:1.27` for `--go-test`); pulling the image counts against the bound | 120 s | `FAIL  mount: container ... did not start with ... mounted within 120s`, or `FAIL  mount: ... is not readable inside a container, exit N`; the engine cannot serve the checkout, and the run stops |
| Suite | 600 s inside the container, 660 s outside | `FAIL  <distro> <suite>: <reason>`, where the reason is the suite's last `FAIL:` line, `timed out after 600s` or `exit N` |
| `--go-test` | 1800 s | `FAIL: timed out after 1800s`, or the `go vet` or `go test` failure |

`test/linux/digest.sh` prints one SHA-256 over file names and contents: `tree`
covers `go`, `spec` and `test/linux` without `go/dist`, and `dir` covers one
directory. The runner takes the digests on the host, and each container
recomputes them for the tree, the binaries and, in `package`, the packages;
`--go-test` compares the tree. A mismatch fails with
`<path> in the container differs from the host`: the files changed during the
run, or the container engine serves stale files.

| Suite | Checks |
|-------|--------|
| `smoke` | version, the default vault path, `TESSERA_VAULT`, `vault`, `add`, `code` and `list` |
| `static` | the binaries are static and match the architecture |
| `secret-service` | `vault remember` and `forget` against a Secret Service on a D-Bus session |
| `no-secret-service` | the kernel keyring fallback and `TESSERA_PASSPHRASE` without a Secret Service |
| `keyctl` | the kernel keyring store: round trip, expiry, permissions, a second process |
| `keyctl-blocked` | a kernel keyring that the system refuses |
| `x11` | clipboard copy and timed clear through xclip and xsel under Xvfb |
| `wayland` | clipboard copy and timed clear through wl-clipboard under sway |
| `portal` | screen capture through a stand-in desktop screenshot portal |
| `screen-wayland` | `tess add --screen` on Wayland |
| `package` | installs the release packages with each distro's package manager |

`package` reads packages from `go/dist` (`GATE_LINUX_DIST` overrides it; the
`linux` gate target points it at the release check's output when that exists)
and prints a `skip` line when there are none. Each distro needs exactly one
package of its format for its architecture. The suite installs it offline with
`apk add --no-network --allow-untrusted`, `pacman -U`, `dpkg -i`, or
`dnf install --nogpgcheck --disablerepo='*'` (`rpm -i --nosignature` without
dnf), since the packages carry no package-manager signature. It checks that
`tess --version` runs, that the binary, the bash, zsh and fish completions, the
man page and the license are installed, and that the man page is valid gzip,
then removes the package and checks that those files are gone.

## The install script test

`test/install_test.sh` runs `install.sh` against releases it builds locally,
served over `file://`, with stand-ins for `curl`, `cosign` and `uname`. It
needs no network.

## The release check

`scripts/release-check.sh` needs Docker and a `vX.Y.Z` tag reachable from
`HEAD`. It clones the checkout into `.status/gate/release/tree-a` and
`.status/gate/release/second-tree-b`, copying modified and untracked files
from the working tree, and runs goreleaser v2.20.2, pinned by digest, with the
Go toolchain `go/go.mod` names (`GOTOOLCHAIN`, as CI's setup-go does), and an
inspection image built from alpine 3.24.4, pinned by digest, with dpkg, rpm,
tar, zstd and unzip from the alpine repositories. Then:

1. `goreleaser-check`: `goreleaser check`.
2. `snapshot-a`, `snapshot-b`: a snapshot release in each tree, unsigned and unpublished.
3. `reproducible`: the two `checksums.txt` files are identical.
4. `dist-files`: four `.tar.gz`, two `.zip`, two of each Linux package and one `checksums.txt` that lists exactly those files; the only other files allowed at the top of `dist` are `artifacts.json`, `metadata.json` and `config.yaml`, and directories are not checked.
5. `inspect-image`, then `contents-archive`, `contents-deb`, `contents-rpm`, `contents-apk` and `contents-archlinux`. Archives hold only `tess` or `tess.exe`, the linux binary for the Docker server's architecture prints the version, and `checksums.txt` verifies. Packages hold the expected files, `/usr/bin/tess` at 0755 and the rest at 0644, under the name `tessera`; deb, rpm and Arch packages suggest wl-clipboard, xclip, xsel, grim and slurp, and the deb man page carries the version. No `.tar.gz` or package entry, and no rpm or Arch package build time, is later than the commit; `.zip` entry times are not checked.

Steps 1 and 2 and `inspect-image` stop the script when they fail; the other
checks report and the script continues.

## Continuous integration

`.github/workflows/ci.yml` runs on pushes to `main` and on pull requests.
Every job except `windows` prints the gate logs when it fails.

| Job | Runs |
|-----|------|
| `go` | `go mod verify`, then `scripts/gate.sh go` with staticcheck and govulncheck installed, then vet and staticcheck for darwin |
| `linux-integration` | `test/linux/run.sh` |
| `release-check` | `scripts/release-check.sh`, then the `static` and `package` suites against its packages, failing when a package format is missing |
| `windows` | build, vet and tests on `windows-2025` (with `-race`) and `windows-11-arm`; the Credential Manager and clipboard tests run under `TESSERA_WINCRED_TEST=1` and `TESSERA_WINCLIP_TEST=1` and fail the job when skipped; then a CLI smoke test |
| `macos` | `scripts/gate.sh swift app` |
| `integrations` | `scripts/gate.sh integrations` |
| `shell` | `scripts/gate.sh shell` |

`.github/workflows/site.yml` runs for changes under `site/` and `go/` (except
`_test.go` files), to `README.md` and to itself: `npm ci`, the release model and CLI
docs tests, `scripts/cli-docs.mjs --check`, `npm run build` and
`scripts/check-dist.mjs`.

## Releases

Pushing a `vX.Y.Z` tag starts the release workflow. It runs goreleaser, which
builds `tess` with `CGO_ENABLED=0` for darwin, linux and windows on amd64 and
arm64, generates man pages and shell completions from the commands, and
produces:

- `tess_<version>_<os>_<arch>.tar.gz` for darwin and linux, `.zip` for windows
- a `tessera` package in deb, rpm, apk and Arch formats for linux
- `checksums.txt` (SHA-256), signed with keyless cosign into `checksums.txt.sigstore.json`

The workflow also records a build provenance attestation for every file in
`checksums.txt`. goreleaser creates the GitHub release as a draft with no
changelog. The `go/vX.Y.Z` module tag and the Homebrew formula
(`ibrahemid/homebrew-tap`, `Formula/tess.rb`: version and the SHA-256 of both
darwin and both linux archives from `checksums.txt`) are updated by hand.

Once the release is published, `site/src/data/versions.json` takes its version,
date, platforms, archive names with their SHA-256 from `checksums.txt`, package
names and signature file; the site build fails when those disagree. The
changelog entry in `site/src/pages/changelog.astro` and the version in the
`install.sh` hint for an unresolved latest release change in the same commit.

`install.sh` and the release download URL are covered in the
[README](../README.md#install-the-cli).

## Regenerating interop vectors

`go/internal/vectorgen` generates every non-RFC vector; the RFC vectors in
`spec/testvectors.json` are hand-authored. Its tests fail when a spec file and
the generator disagree.

```sh
go -C go run ./internal/vectorgen                 # version 1 sets (Steam, argon2id, AEAD, HChaCha20, handles, vault): snippets to paste
go -C go run ./internal/vectorgen v2 < spec/testvectors.json > /tmp/testvectors.json \
  && mv /tmp/testvectors.json spec/testvectors.json   # version 2 sets, merge and exports, respliced
go -C go run ./internal/vectorgen edge > spec/canonical_edge.json
go -C go run ./internal/vectorgen edge2 > spec/canonical_edge_v2.json
```

The `v2` mode rewrites `vault_v2`, `envelope_strict`, `payload_strict`,
`text_clean`, `otpauth_strict`, `migration_strict`, `hotp_counter_range`,
`display_order`, `rotation`, `rotation_extra_passphrase`, `exports` and
`merge`, and keeps every other key. Run the Go tests and the Swift verifier
after any change.
