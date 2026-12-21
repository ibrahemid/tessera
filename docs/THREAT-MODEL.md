# Threat model

This document covers the `tess` CLI on macOS, Linux and Windows and the Mac app
as this source builds them, the vault format in `spec/`, and the path from the
release workflow to an installed binary. For the app it covers the vault format
it reads and writes, its keys, its imports, exports and backups, its owner
checks and its sandbox entitlements. Paths are relative to the repository root.
To report a vulnerability, see [SECURITY.md](../SECURITY.md).

## Assets

| Asset | At rest | In memory and on screen | Elsewhere |
|-------|---------|-------------------------|-----------|
| OTP secrets | Raw bytes inside the sealed payload (`spec/vault-format.md` § File, § Canonical JSON) | Decrypted for the length of a command, while a `tess watch` view is unlocked, and while the app's vault is open | Base32 or otpauth only at import and export (`spec/otpauth.md` § base32). Cleartext in the output of `tess export --uri`, `--secret`, `--qr` and `--format` (`go/cmd/tess/cmd_export.go`) and of `tess show --secret`, `--uri` and `--qr` (`go/cmd/tess/cmd_show.go`). In the app: exports to other apps' formats and to plain text, transfer and setup QR codes on screen, and a setup key or link copied to the clipboard (`swift/App/Sources/Model/AppModel+OwnerCheck.swift` `SecretRelease`) |
| Vault key (DEK) | Only wrapped: by an argon2id key derived from the passphrase, or by a Secure Enclave key on the Mac that made the wrap (`spec/vault-format.md` § Passphrase wrap, § Secure Enclave wrap). The app's key wrap is a passphrase wrap whose secret is a random key in the Mac's Keychain (`spec/vault-format.md` § App key wrap; `swift/App/Sources/AppKey.swift`) | For the length of a command; `tess watch` clears it when the view locks (`go/cmd/tess/cmd_watch.go`); the app drops it on lock (`swift/App/Sources/Model/AppModel+Lock.swift` `clearSession`) | |
| Passphrase | Never in the vault file. In the system secret store after `tess vault remember` (`go/internal/secretstore`) | Read from `$TESSERA_PASSPHRASE`, the secret store or a no-echo prompt (`go/cmd/tess/common.go`) | In the environment of any shell that sets `TESSERA_PASSPHRASE`, `TESSERA_NEW_PASSPHRASE` (`tess vault passwd`) or `TESSERA_MERGE_PASSPHRASE` (`tess merge`) (`go/cmd/tess/cmd_vault_rotate.go`, `cmd_merge.go`) |
| Codes | | Printed to stdout and shown in the `tess watch` view | On the clipboard: `tess code` copies by default on a terminal (`go/cmd/tess/cmd_code.go`) |
| Account metadata: issuer, account name, folder, tags, note, handle | Inside the sealed payload, with the secrets (`spec/vault-format.md` § Account object) | Printed by `list`, `show`, `code` and `watch` | Handles, with each account's issuer and name, reach shell completion when the vault opens without a prompt (`go/cmd/tess/completion.go`) |

The envelope around the payload is cleartext: the version, each wrap's type,
KDF parameters, salt and nonce, and the payload's length, which grows with the
number and size of accounts (`spec/vault-format.md` § File). The vault path is
the account of the macOS keychain item, part of the Secret Service label and
its `vault` attribute, part of the kernel keyring key's description and part
of the Windows Credential Manager target name
(`go/internal/secretstore/keychain_darwin.go`, `secretservice_linux.go`,
`keyctl_linux.go`, `wincred_windows.go`).

Copies of the vault, each an envelope that opens with the passphrase it was
written under:

- `<vault>.bak`, the vault as it was before the last write
  (`spec/vault-format.md` § Writing the vault).
- Daily files in `$TESSERA_BACKUP_DIR`, keeping only passphrase wraps. `tess`
  keeps a wrap record per vault, outside the vault
  (`$XDG_STATE_HOME/tessera/backups/`), and deletes a backup only from what it
  recorded itself, a key test it ran with the vault key, or the person's choice
  (`spec/vault-format.md` § Automatic backups; `go/internal/store/backup.go`).
- Daily files in the backup folder chosen in the app's settings, keeping only
  passphrase wraps, without the app key wrap. The app keeps the same wrap
  record per vault location in its preferences and follows the same deletion
  rules (`swift/App/Sources/Vault/AutoBackupWriter.swift`,
  `swift/App/Sources/Model/BackupWrapRecord.swift`,
  `swift/App/Sources/Model/BackupSettings.swift`).
- Encrypted backups the app exports: a new envelope with one passphrase wrap
  under the password given at export (`swift/App/Sources/Model/AppModel+Backup.swift`
  `BackupExport`).
- `tess export --file`, the envelope as it is on disk with all its wraps
  (`go/cmd/tess/cmd_export.go`).

## Trust boundaries

- **The vault file.** Untrusted input until the payload authenticates
  (`spec/vault-format.md` § Envelope strictness). `--vault`, `$TESSERA_VAULT`
  and `$XDG_DATA_HOME`, which Linux and Windows use only when it is an
  absolute path, choose which file `tess` opens (`go/internal/store/store.go`
  `Resolve`, `path_darwin.go`, `path_xdg.go`, `path_windows.go`).
- **System secret stores.** The macOS login keychain through
  `/usr/bin/security`, the Secret Service or the kernel keyring on Linux, and
  Windows Credential Manager (`go/internal/secretstore`). Each store decides
  which processes may read an entry.
- **The clipboard.** Shared with every process in the user's session, and with
  clipboard managers and history (`go/internal/clipboard`).
- **Screen capture.** `tess add --screen` runs an external capture tool and
  reads the image it writes (`go/internal/screenshot`, `go/cmd/tess/screen.go`).
- **The terminal and child processes.** Output, scrollback and command lines
  belong to the terminal and the shell. `tess` starts clipboard tools,
  `security` on macOS, capture tools and its own clipboard-clear process
  (`go/internal/procenv/procenv.go`).
- **Input.** Files, `otpauth://` and `otpauth-migration://` links, other apps'
  exports and QR images (`spec/otpauth.md` § Input detection).
- **Release and install.** The release workflow, the GitHub release,
  `install.sh`, the Homebrew tap and `go install` (`.github/workflows/release.yml`,
  `go/.goreleaser.yaml`, `install.sh`).

## Controls

| Area | Control | Where |
|------|---------|-------|
| Format | Random 256-bit DEK; XChaCha20-Poly1305 payload with a fresh 24-byte nonce per seal | `spec/vault-format.md` § Load-bearing decision, § File; `go/internal/vault` |
| Format | argon2id passphrase wrap: 128 MiB, 3 passes, 4 lanes, 16-byte salt by default; a wrap below the default cost is re-wrapped at the default after an unlock and written back when the vault is writable | `spec/vault-format.md` § Passphrase wrap; `go/internal/vault/vault.go` `upgradeWrap`; `go/cmd/tess/common.go` `migrate` |
| Format | KDF cost checked before any derivation (at most 1 GiB, `m * t` at most about ten times the default); at most 4 passphrase wraps tried per unlock | `spec/vault-format.md` § Passphrase wrap; `go/internal/vault/vault.go` `maxPassphraseAttempts` |
| Format | Strict envelope parsing: exact-case keys, duplicate keys rejected, canonical base64, 24-byte nonces, 1 to 16 wraps, at most 64 nesting levels | `spec/vault-format.md` § Envelope strictness, § Failure modes |
| Format | A wrong passphrase and a wrap whose ciphertext or tag is damaged give the same error; a wrap that fails the structure checks is reported as a corrupt vault | `go/internal/vault/vault.go` `ErrWrongPassphrase`, `passphraseCheck` |
| Format | `tess vault passwd` and `tess vault rekey` rotate the DEK and leave one passphrase wrap, removing every other wrap, then delete `<vault>.bak` and the automatic backups that carry a passphrase wrap the rotation removed or one the rotating surface had replaced earlier under the old key; backups waiting for the person's choice stay | `spec/vault-format.md` § DEK rotation, § Writing the vault, § Automatic backups; `go/internal/vault/rotate.go`; `go/cmd/tess/vault_write.go` |
| Format | An account of a type this build does not know is kept byte for byte and gets no code, otpauth URI, QR code, transfer code or other app's export. A write that validates the account list is refused. The app refuses account changes and encrypted backup export while the vault holds one | `spec/vault-format.md` § Account object; `spec/otpauth.md` § Export formats; `swift/App/Sources/Model/UnknownTypeGuard.swift` |
| Format | A vault whose version is above the newest this build reads is refused; the app says a newer Tessera saved it and refuses to reset it | `spec/vault-format.md` § Versions; `swift/Sources/TesseraCore/VaultFormat.swift` `isNewerFormat`; `swift/App/Sources/Model/AppModel+Reset.swift` `canReset` |
| Passphrase | A new passphrase is valid UTF-8 and at least 8 bytes, and the prompt asks for it twice; `passwd` takes it only from `$TESSERA_NEW_PASSPHRASE` or the prompt | `go/cmd/tess/common.go`; `go/internal/vault/vault.go` |
| Files | Vault, `.bak`, backup and temporary files are mode 0600, and a vault directory that `tess` creates is 0700 (an existing directory keeps its mode); a write goes to an exclusive temporary file, flushed (`F_FULLFSYNC` on macOS), renamed over the vault, then the directory is flushed | `spec/vault-format.md` § Writing the vault; `go/internal/store/save_nonwindows.go`, `save_unix.go` |
| Files | Windows: a protected DACL that grants access to the user and SYSTEM only; temporary files created exclusively | `go/internal/store/save_windows.go` |
| Files | Unix: the lock sidecar is opened without following a symlink and refused unless it is a regular file owned by the user with mode 0600. Windows: refused when it is a symlink, a junction or a directory, with no owner check | `go/internal/store/lock_unix.go`, `lock_windows.go` |
| Files | A vault path with NUL, CR or LF is refused; a symlinked vault path is resolved once; a vault file over 64 MiB is refused | `go/internal/store/store.go` |
| Files | `tess` and the app encode a vault, `.bak`, other vault of a merge, encrypted export or automatic backup before writing it and refuse one over 64 MiB, creating no temporary file and changing nothing; an import, merge, restore or edit that would cross the limit adds nothing. A backup over the limit is not written and the vault write stands | `spec/vault-format.md` § Size limit; `go/internal/store/store.go` `MaxVaultSize`, `WriteTooLargeError`; `swift/App/Sources/Vault/DurableFile.swift` `maxVaultSize` |
| Files | Export and QR files are written owner-only through a temporary file, never through a symlink at the destination, and replace an existing file only with `--force` | `go/internal/store/store.go` `WriteSecretFile`, `MkdirPrivate`; `go/cmd/tess/cmd_export.go` |
| Unlock | Order: `$TESSERA_PASSPHRASE`, the stored passphrase, then a prompt with echo off; when the first two give nothing and there is no terminal, `tess` stops | `go/cmd/tess/common.go` |
| Unlock | `tess vault remember` stores a passphrase only after it opens the vault; the macOS item is added through `security -i` on stdin, which keeps the passphrase out of the command line; `--for` expires a kernel keyring entry | `go/cmd/tess/cmd_vault.go`; `go/internal/secretstore/keychain_darwin.go`, `keyctl_linux.go` |
| Unlock | `tess watch` drops the DEK and the accounts after 15 minutes without a key press (`--lock-after`, `$TESSERA_WATCH_LOCK`) | `go/cmd/tess/cmd_watch.go` |
| Process | Linux: core dumps off and the process not dumpable. macOS: core dumps off and ptrace attachment denied with `PT_DENY_ATTACH` (`denyDebugger`), unless `tess` is built with the `tess_debug` tag. Other Unix systems: core dumps off. A call that fails is ignored | `go/cmd/tess/harden_linux.go`, `harden_unix.go`, `harden_darwin.go` |
| Process | Child processes start without `TESSERA_PASSPHRASE`, `TESSERA_NEW_PASSPHRASE` and `TESSERA_MERGE_PASSPHRASE`, matched by exact name; on Windows, which reads environment names in any case, matched case-insensitively | `go/internal/procenv/procenv.go`; `go/cmd/tess/clipclear.go` |
| Process | A secret given as an argument on a terminal prints a warning; `tess add -` reads it from stdin | `go/cmd/tess/input.go` |
| Clipboard | Codes are written as sensitive: concealed, transient and kept to this Mac on macOS; kept out of clipboard history, cloud clipboard and clipboard monitors on Windows; `wl-copy --sensitive` with wl-clipboard 2.3.0 or later | `go/internal/clipboard/clipboard_darwin.go`, `clipboard_windows.go`, `clipboard_xdg.go`; `go/cmd/tess/cmd_code.go` |
| Clipboard | On a terminal a copied code is cleared after 30 seconds (`--clear`, `$TESSERA_CLIP_CLEAR`), and only while the clipboard still holds it; the clearing process gets the code's SHA-256 on stdin; a clipboard that cannot be read back is left alone | `go/cmd/tess/clipclear.go` |
| Screen | A capture goes to a new private directory, under `XDG_RUNTIME_DIR` when that is mode 0700 and owned by the user, removed after the read | `go/internal/screenshot/screenshot.go`; `go/cmd/tess/screen.go` |
| Input | Text, JSON, CSV and archive input is refused over 64 MiB, and so is a 1PUX `export.data`; the app checks a picked or dropped file's size before reading it and stops reading one byte past the cap. Parse time and memory grow in proportion to the input size in both cores | `go/cmd/tess/input.go`; `go/internal/importers/binary.go`; `swift/App/Sources/Model/InputFile.swift`; `spec/otpauth.md` § Supported image formats |
| Input | An image is refused over 40,000,000 pixels or 32 MiB, read from its header before any pixel buffer exists | `spec/otpauth.md` § Supported image formats; `swift/App/Sources/Model/InputFile.swift` `image(at:)` |
| Input | One input yields at most 100000 accounts, and an input past that imports nothing; the app also stops a batch of files past 100000 accounts in all. A parse keeps the first 100 item errors and counts the rest | `spec/otpauth.md` § Supported image formats; `go/internal/account/limit.go`; `go/internal/detect/detect.go` `MaxItemErrors`; `swift/App/Sources/Model/ImportScanner.swift` |
| Input | C0, C1, DEL, bidirectional controls and BOM are removed from names on input and escaped on display | `spec/otpauth.md` § Text fields |
| Input | base32 that would decode to a different key is rejected; encrypted exports from other apps are recognized and refused; errors quote at most 16 bytes of input | `spec/otpauth.md` § base32; `go/internal/importers/importers.go`, `common.go`; `go/internal/otpauth/otpauth.go` |
| Output | `tess show --qr` refuses to write to a pipe without `--force`; `tess export --format` has no such check and writes cleartext to stdout, terminal or not, unless `--out` is given | `go/cmd/tess/cmd_show.go`, `cmd_export.go` |
| Output | The Apple Passwords CSV leaves out an account whose title or username a spreadsheet would run as a formula, and a note that it would run as one | `spec/otpauth.md` § Export formats |
| Network | The CLI links no HTTP, TLS, mail or RPC client package for darwin, linux or windows | `scripts/gate.sh` `go-no-network` |
| App | App sandbox; file access limited to files the user picks and their bookmarks; no network entitlement | `swift/App/Resources/Tessera.entitlements` |
| App | Keys live in the data protection keychain under the app's own access group (`keychain-access-groups`), usable only on this Mac while it is unlocked. With Touch ID on, the app key and the Secure Enclave key ask for Touch ID on use (`.biometryCurrentSet`) | `swift/App/Resources/Tessera.entitlements`; `swift/App/Sources/AppKey.swift`; `swift/App/Sources/Keys/KeyItemStore.swift`; `swift/App/Sources/Keys/EnclaveKey.swift` |
| App | Every flow that takes secrets out of the vault asks for Touch ID or the login password once per action, before a panel or sheet shows a secret: exports, the encrypted backup export, transfer QR codes, a setup key shown or copied, a setup link copied, and a two-way merge. A lock while the prompt is up cancels the action; a Mac with no login password passes | `swift/App/Sources/Model/AppModel+OwnerCheck.swift`; `swift/App/Sources/Keys/OwnerAuthenticator.swift` |
| App | Turning Touch ID off and adding or changing the recovery passphrase ask for the owner. After a manual or idle lock, opening the vault with a key that asks for no Touch ID, and a reset, ask too, until the vault opens again | `swift/App/Sources/Model/AppModel+Settings.swift`; `AppModel+Unlock.swift` `passOwnerCheck`; `AppModel+Reset.swift`; `swift/App/Sources/Session/LockReason.swift` |
| App | A reset of the built-in vault moves the vault, its `.bak` and its rollback copy to the macOS Trash and deletes this Mac's keys for it and the app key, and changes nothing when the vault file cannot go there. Automatic backups stay. For a vault the person opened from elsewhere, a reset only disconnects the file | `swift/App/Sources/Model/AppModel+Reset.swift` |
| App | Reset and Restore Backup on the recovery screen opens the chosen backup with its password in memory before anything is reset, refuses one with no accounts, asks for the password again after a lock, then resets as above and adds the backup's accounts to the new vault | `swift/App/Sources/Views/RestoreBeforeResetView.swift`; `swift/App/Sources/Model/AppModel+Reset.swift` `resetAndRestore` |
| App | Export files are created mode 0600 and never written through a symlink at the destination | `swift/App/Sources/Vault/DurableFile.swift` `writePrivate` |
| App | Test doubles, launch switches other than `--selftest` and `TESSERA_` environment names compile only in Debug builds; the gate checks the sources, the Release settings and the Release binary | `scripts/gate.sh` `check_app_debug_only`, `check_app_release_settings`, `check_app_release_symbols`; `docs/BUILD.md` |
| Release | Runs on a `vX.Y.Z` tag; actions pinned by commit; read-only default permissions; checkout credentials not kept | `.github/workflows/release.yml` |
| Release | `CGO_ENABLED=0` builds with `-trimpath` and file times set to the commit; `checksums.txt` signed with keyless cosign; a build provenance attestation for every file it lists | `go/.goreleaser.yaml`; `.github/workflows/release.yml` |
| Install | HTTPS with TLS 1.2 or later; SHA-256 checked against `checksums.txt`, and no install without a hash tool; with `cosign` on `PATH`, the signature checked against the release workflow and tag, and a release older than 1.2.0, which has no signature, installed only when `TESS_VERSION` names it | `install.sh` `FIRST_SIGNED_VERSION` |

## Attackers

### Someone with a copy of the vault file

This includes `<vault>.bak`, automatic backups, the app's encrypted backups and
`tess export --file`.

They can:

- Read the cleartext envelope fields listed under Assets.
- Guess the passphrase offline, paying the argon2id cost the copy records.
  The CLI requires at least 8 bytes for a new passphrase; past that, the
  passphrase's strength is the defense.
- Open the copy with a passphrase that has since been changed. Rotation keeps
  that old passphrase from opening any later version (`spec/vault-format.md`
  § DEK rotation).
- On the Mac that made it, open a vault that carries a Secure Enclave wrap
  written by app 1.1.0 without any passphrase. That wrap stores the key's
  `dataRepresentation` in the file, and a process that holds it can ask the
  Secure Enclave to use the key, silently when the key has no biometric flag
  (`spec/vault-format.md` § Secure Enclave wrap, legacy form). On any other Mac
  the wrap is useless.

They cannot:

- Read secrets or account names without the passphrase, or without that Mac
  for a legacy Secure Enclave wrap.
- Change the payload without the Poly1305 tag failing.
- Make an unlock run unbounded work or allocate unbounded memory (the KDF
  bounds, the parse limits and the 64 MiB file cap under Controls).

### Someone who can write the vault file

They can:

- Replace the vault with an older copy that still opens with the user's
  passphrase, or pair the current wraps with an older payload sealed under the
  same DEK. The payload is sealed with no associated data
  (`go/internal/vault/vault.go`) and the format records no counter, so `tess`
  cannot tell an older vault from the current one. For an HOTP account this
  also restores an older counter.
- Delete the file, accounts or wraps.
- Change a wrap's KDF parameters within the bounds, which makes each unlock
  attempt cost up to about ten times the default and then fail as a wrong
  passphrase (`spec/vault-format.md` § Passphrase wrap).
- Raise the cleartext `version` above the newest. Every surface then refuses
  the vault, and the app says a newer Tessera saved it
  (`spec/vault-format.md` § Versions; `swift/Sources/TesseraCore/VaultFormat.swift`).

They cannot add an account, or change a name or a secret, without the DEK.

### Another local user

They cannot:

- Read the vault, its lock, `.bak`, temporary, backup and export files, which
  are readable by the owner only (Controls, Files).
- Replace those files in a directory only the owner can write. `tess` creates
  the vault directory that way; the backup folder in `$TESSERA_BACKUP_DIR` is
  the user's choice, and `tess` does not create it or check its permissions
  (`go/internal/store/backup.go`).
- Have `tess` use a lock sidecar they planted on Unix: one they own, or one
  that is not a regular file with mode 0600, is refused
  (`go/internal/store/lock_unix.go`).
- Read a screen capture, which lands in a private directory
  (`go/internal/screenshot/screenshot.go`).

They can:

- See a command line while it runs on systems that show other users' process
  arguments (on Linux through `/proc`, unless it is mounted with `hidepid`). A
  secret passed as `tess add <secret>` is exposed that way; `tess add -` reads
  it from stdin (`go/cmd/tess/input.go`).
- Plant a lock sidecar in a vault directory they can write. On Unix `tess`
  refuses it, so every command that opens the vault fails until it is removed
  (`go/cmd/tess/common.go` `openSession`); on Windows the lock has no owner
  check (`go/internal/store/lock_windows.go`).

### A process running as the same user

This process can do what the user can. In particular, it can:

- Read the stored passphrase. The kernel keyring entry grants read to the
  user's processes (`go/internal/secretstore/keyctl_linux.go` `keyringPerm`).
  The macOS keychain item is created by `/usr/bin/security`, whose default
  access list trusts `/usr/bin/security` itself, so any process that runs
  `/usr/bin/security find-generic-password` for it gets the passphrase without
  a prompt (`go/internal/secretstore/keychain_darwin.go`). An unlocked Secret
  Service collection and Credential Manager release entries to the user's
  processes.
- Read `TESSERA_PASSPHRASE`, `TESSERA_NEW_PASSPHRASE` or
  `TESSERA_MERGE_PASSPHRASE` wherever it is set: a shell or script that
  exports one passes it to every program it starts.
- Read the clipboard while a code is on it. The sensitive marks are
  instructions to clipboard managers and history, which a hostile process
  ignores.
- Replace a program `tess` finds on `PATH`: Linux clipboard tools, capture
  tools and `screencapture` on macOS (`go/internal/clipboard/clipboard.go`,
  `go/internal/screenshot`), or `tess` itself.
- Read the terminal and its scrollback, and write the vault file (above).
- On macOS, read the memory of `tess` through its task port, if macOS lets the
  process debug others (the Developer Tools authorization or a debugger
  entitlement). `PT_DENY_ATTACH` refuses ptrace attachment only
  (`go/cmd/tess/harden_darwin.go`). A `tess` built with the `tess_debug` tag
  does not deny attachment (`go/cmd/tess/harden_debugger_other.go`).
- On Windows, read the memory of `tess`, which applies no process hardening
  there (`go/cmd/tess/harden_other.go`).
- With write access to the app's preferences, clear `tessera.lockRequiresAuth`,
  the flag that makes the next open after a manual or idle lock ask for the
  owner (`swift/App/Sources/Model/AppModel+Lock.swift`).

It cannot:

- On Linux, attach a debugger to `tess` or read its memory and environment
  through `/proc` without extra privilege, since the process is not dumpable
  (`go/cmd/tess/harden_linux.go`). The hardening is best effort: `tess` ignores
  a failed call and runs without it.
- On macOS, attach a debugger through ptrace to a `tess` built without the
  `tess_debug` tag, when its `PT_DENY_ATTACH` call succeeds
  (`go/cmd/tess/harden_darwin.go`).
- On Linux and macOS, get a core dump of `tess`, when the call that turns
  core dumps off succeeds (`go/cmd/tess/harden_linux.go`, `harden_unix.go`).
- Get the passphrase variables from the programs `tess` starts; on Windows a
  name in another case is dropped too (`go/internal/procenv/procenv.go`).
- Read the app's keys unless it is signed with the app's Keychain access group
  (Controls, App).

The other controls against this attacker limit what reaches software that
follows the rules: codes are marked sensitive and cleared, and `tess watch`
locks.

### Malicious input files, links and QR images

They cannot:

- Make `tess` or the app read more than 64 MiB of input, or decode an image
  over the pixel and size caps. The app checks a file's size before reading it
  and an image's header before decoding it
  (`swift/App/Sources/Model/InputFile.swift`).
- Get more than 100000 accounts out of one input, or more than 100 item
  errors listed; the rest are counted in one line (`go/cmd/tess/cmd_import.go`,
  `swift/App/Sources/Model/ImportScanner.swift`).
- Make a parse hold memory beyond the size of the input plus what the account
  and error caps bound (`spec/otpauth.md` § Supported image formats).
- Put terminal escapes or bidirectional overrides into names that later print
  raw (`spec/otpauth.md` § Text fields).
- Store a secret other than the one encoded through malformed base32
  (`spec/otpauth.md` § base32).
- Have an encrypted export read as plaintext
  (`go/internal/importers/importers.go`).
- Get more than 16 bytes of their content echoed into an error.

They can:

- Give an account any printable issuer and name, so a link can claim to be
  for a service it is not. `tess` shows what it adds.
- Reach a bug in the image decoders: Go `x/image` in the CLI, ImageIO in the
  app (`spec/otpauth.md` § Supported image formats).
- Pass a vault file to `tess merge` or the app's merge; it is loaded and opened
  through the same checks as the user's vault (`go/cmd/tess/cmd_merge.go`,
  `swift/App/Sources/Model/AppModel+Merge.swift`).
- Make an import take time and memory in proportion to its size, up to the
  64 MiB input cap (`spec/otpauth.md` § Supported image formats).

### A tampered download or release

They cannot:

- Get a changed archive or `checksums.txt` past `install.sh` when `cosign` is
  installed. The SHA-256 or the signature check, which is bound to the release
  workflow at that tag, fails and nothing is installed (`install.sh`).
- Get a damaged or swapped archive past `install.sh` without `cosign`: the
  SHA-256 check fails.
- Have a release without a signature installed where `cosign` is installed:
  one numbered 1.2.0 or later is refused, and an older one installs only when
  the user pins it with `TESS_VERSION` (`install.sh`).

They can:

- Replace a whole release, archives and `checksums.txt` together, for a user
  without `cosign`. `install.sh` then checks the SHA-256 against the
  `checksums.txt` from the same source, and prints the `cosign verify-blob`
  command to run by hand.
- Serve a release older than 1.2.0, which carries no signature, to a user who
  pins it with `TESS_VERSION` (`install.sh` `FIRST_SIGNED_VERSION`).
- Choose the source through `TESS_BASE_URL`, `file://` included, if they can
  set the environment `install.sh` runs in.
- Replace a Linux package downloaded on its own: the packages carry no
  package-manager signature (`go/.goreleaser.yaml`). They are listed in the
  signed `checksums.txt`, so `cosign verify-blob` on that file followed by a
  SHA-256 check catches it.
- Reach Homebrew users if they can change the tap's formula, which is updated
  by hand (`go/.goreleaser.yaml`). Homebrew checks each archive against the
  SHA-256 values in the formula and checks no release signature. A changed
  archive under an unchanged formula fails that SHA-256 check.

`go install` builds from source through the Go module proxy and checksum
database, outside the release signature. The build provenance attestations
are checked only by someone who runs `gh attestation verify`; `install.sh` does
not check them.

### Someone with an unlocked session

Physical access to an unlocked machine is out of scope (SECURITY.md). With the
CLI, such a person can:

- Run every `tess` command without a prompt when a passphrase is stored or
  `TESSERA_PASSPHRASE` is set in the shell.
- Read an unlocked `tess watch` view until it locks.
- Paste the last copied code until it is cleared, and read anything printed
  earlier that is still in the terminal's scrollback, including
  `tess show --secret` output.

When no passphrase is stored or set, they cannot open the vault or read a
`tess watch` view that has locked. With one, a key press on the locked view
unlocks it (`go/cmd/tess/cmd_watch.go` `unlockStored`).

With the app, they can:

- Open the vault without a prompt when Touch ID is off, at launch or after the
  app locked for sleep, a screen lock or a session change. After a manual or
  idle lock the next open asks for Touch ID or the login password, across a
  relaunch, until the vault opens (`swift/App/Sources/Model/AppModel+Unlock.swift`
  `openOnLaunch`, `passOwnerCheck`; `swift/App/Sources/Session/LockReason.swift`).
  A locked vault coming to the front starts the same unlock as the Unlock
  button, once per appearance, with the same prompts
  (`swift/App/Sources/Session/AutoUnlock.swift`).
- Read every code in an open vault and copy one without a prompt. The Shortcuts
  action that copies a code asks every time (`swift/App/Sources/Intents.swift`
  `CopyCodeGate`).
- Pass every owner check on a Mac with no login password
  (`swift/App/Sources/Keys/OwnerAuthenticator.swift`).
- Reset the vault without an owner check unless the last lock was manual or
  idle. The old vault goes to the macOS Trash (Controls, App).

On a Mac with a login password, they cannot take secrets out of the app, turn
Touch ID off, or add or change the recovery passphrase without Touch ID or that
password (Controls, App).

## Limits

Out of scope, in line with SECURITY.md:

- Root or administrator access, and a compromised kernel or operating system.
- Physical access to an unlocked machine.
- The website.

Known limits:

- **Same-user processes.** A hostile process running as the user can read the
  stored passphrase, the clipboard and the terminal, as described above. The
  controls address well-behaved software.
- **Rollback.** The payload is sealed with no associated data and the format
  has no version counter, so a writer of the file can restore an older vault
  that opens with the same passphrase.
- **Legacy Secure Enclave wraps.** Vaults written by app 1.1.0 carry the Secure
  Enclave key's `dataRepresentation`, which any process on that Mac holding
  the file can use, silently when the key has no biometric flag. The spec
  defines a migration that moves the key into the keychain and rotates the DEK
  (`spec/vault-format.md` § Secure Enclave wrap); app 1.1.0 predates it. The
  app built from this source replaces this Mac's legacy wraps when it opens the
  vault, and keeps the DEK when it cannot re-create every other wrap
  (`swift/App/Sources/Keys/KeyLifecycle.swift` `migrateLegacy`). Copies made
  before a rotation keep the old wrap.
- **Clipboard marking.** `pbcopy` (the fallback when `osascript` fails),
  `xclip`, `xsel`, `wl-copy` before 2.3.0 and OSC 52 write codes with no
  sensitive mark. OSC 52 cannot read the clipboard back, so its copies are
  never cleared (`go/internal/clipboard/osc52.go`, `go/cmd/tess/clipclear.go`).
- **Memory.** Commands zero the DEK when they finish, `tess watch` clears it
  on lock and zeroes the text of its passphrase field when it drops it, and
  the secret store backends clear their buffers. Other keys, passphrases and
  secrets stay in process memory until it is reused, and can reach swap.
- **Windows.** No process hardening; `install.sh` supports macOS and Linux only.
- **Backups.** Copies a sync provider keeps in its version history stay out of
  reach of the rotation cleanup (`spec/vault-format.md` § Automatic backups).
  Each copy of a vault needs its own backup folder: a copy carries the same
  wraps, so copies sharing a folder replace each other's day files, and after a
  passphrase or key change in one copy, the backups of the others in that
  folder are deleted as old-key backups.
  The app removes its app key wrap from its automatic backups, so only a
  passphrase wrap opens them, and it writes no backup until the vault has a
  passphrase wrap besides the app key wrap
  (`swift/App/Sources/Vault/AutoBackupWriter.swift`). Its wrap record lives in
  the app's preferences, so deleting them leaves the existing backups outside
  the cleanup, as a lost record does for `tess`.
- **Trash.** A trashed account keeps its secret in the vault until the person
  empties the Trash, which nothing does automatically, and in every copy
  written before that. A merge from a copy that still holds a purged account
  brings it back (`spec/vault-format.md` § Trash).
- **Unknown account types.** An account written by a newer version stays in the
  vault and its encrypted copies. The app refuses account changes and
  encrypted backup export while one is present
  (`swift/App/Sources/Model/UnknownTypeGuard.swift`).
- **App distribution.** The Mac app ships through the Mac App Store, and this
  repository adds no check to that path.
