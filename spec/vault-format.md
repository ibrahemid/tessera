# Tessera Vault Format (versions 1 and 2)

Source of truth for the encrypted vault. Both the Go core and the Swift core MUST implement this byte-for-byte. Interop CI cross-decrypts and runs negative tests against `testvectors.json`.

## Load-bearing decision: envelope encryption

A random 256-bit **Data Encryption Key (DEK)** encrypts the account payload. The DEK is wrapped independently by each unlock method; every wrap is stored in the envelope. This lets one vault carry a Secure-Enclave (Mac app) wrap and a passphrase wrap side by side (the CLI opens the passphrase wrap, the app opens either) and lets CloudKit round-trip without breaking the single shared format. Adding an unlock method wraps the current DEK and leaves the payload alone. Changing a passphrase rotates the DEK (see *DEK rotation*).

## File

UTF-8 JSON, no BOM. Top-level object:

```jsonc
{
  "version": 1,                 // 1 or 2; see Versions
  "aead": "xchacha20poly1305",
  "wraps": [ <wrap>, ... ],     // 1..16; order not significant
  "payload": { "nonce": "<b64>", "ct": "<b64>" }
}
```

### Versions

- `version` is `1` or `2`. Any other value is rejected (`unsupported version`).
- Version 2 means: account objects may carry the v2 fields (`deleted_at`, `note`, `order`) and extension fields (see *Account object*).
- An implementation of this spec MUST read both versions.
- The writer derives the version from the payload it is about to seal: `2` when any account carries a key outside the v1 key set, otherwise `1`. The v1 key set is `account, algorithm, counter, created_at, digits, folder, handle, id, issuer, period, pinned, secret, tags, type, updated_at`. A vault that uses no v2 field therefore stays readable by 1.1.0 tools, and the version returns to 1 when the last v2 field is cleared.
- 1.1.0 tools reject version 2. That is intended: they drop keys they do not know when they write, so opening a version 2 vault with one would lose data.
- When a write takes a stored vault from version 1 to 2, the writer SHOULD tell the person once the write succeeds, naming the file and what returns it to version 1. A vault the write creates, or a write that leaves the version unchanged, needs no notice.

### Envelope strictness

The envelope is untrusted input until the payload authenticates. Both cores MUST apply the same checks, for either version:

- Keys are matched exactly (case-sensitive). A duplicate key in any envelope object is rejected.
- `wraps` holds 1 to 16 entries. Zero or more than 16 is rejected.
- Every `b64` field is canonical standard base64 (see *Base64*): the decoded bytes MUST re-encode to the same string. Whitespace and line breaks inside a value are rejected.
- Nonces are exactly 24 bytes.
- Arrays and objects nest at most 64 levels, the envelope object being level 1. A deeper file is rejected as corrupt before anything else is read from it.
- Keys the implementation does not recognize, at the top level or inside a wrap, and wraps whose `type` it does not recognize, are kept and written back unchanged apart from insignificant whitespace, with U+2028 and U+2029 written as `\u2028` and `\u2029` wherever they occur in a string (canonical JSON rule 3). The same applies to the members of every wrap a writer did not create. A writer replaces or removes only the wraps it owns.

- `wraps` MUST be non-empty on disk (and at most 16). An implementation may hold a zero-wrap envelope in memory while assembling one (Swift `Envelope.createUnwrapped`), but MUST attach at least one wrap before persisting; a zero-wrap file is permanently unopenable.
- `aead` is always `xchacha20poly1305`. Nonces are 24 bytes, fresh per encryption (192-bit space removes nonce-reuse risk). `ct` = ciphertext with the 16-byte Poly1305 tag appended (libsodium/`chacha20poly1305` combined-mode layout).
- `payload.ct` = `XChaCha20-Poly1305(seal(canonical_json(accounts), key=DEK, nonce=payload.nonce))`.

### Passphrase wrap
```jsonc
{
  "type": "passphrase",
  "kdf": "argon2id",
  "params": { "v": 1, "m": 131072, "t": 3, "p": 4 },   // m in KiB = 128 MiB
  "salt":  "<16 bytes, b64>",
  "nonce": "<24 bytes, b64>",
  "ct":    "<seal(DEK), b64>"
}
```
`wrapKey = argon2id(passphrase_utf8, salt, t, m, p, keyLen=32)`. A passphrase MUST be valid UTF-8: creating a wrap from one that is not is refused. `ct = XChaCha20-Poly1305(seal(DEK, wrapKey, nonce))`. `params.v` is the param-version of the writer.

Checks before any derivation runs (a wrap that fails one is corrupt and is skipped; if no passphrase wrap survives, the error names the first failed check):

- `kdf` MUST be `argon2id`.
- `salt` is exactly 16 bytes.
- `8 <= m <= 1048576` (KiB, so at most 1 GiB), `1 <= p <= 16`, `m >= 8*p`, `t >= 1`, and `m * t <= 4194304`. The product bounds the work a file can demand to about ten times the default.
- At most the first 4 well-formed passphrase wraps are tried per unlock.

Upgrade: after a successful unlock, a wrap whose `m`, `t` or `p` is below the current default is replaced by a wrap at the default cost under the same passphrase and DEK, whatever its `params.v`. The payload is untouched; the upgrade is persisted with the next write, or immediately when the unlock is writable.

### Secure Enclave wrap (Mac app only)
```jsonc
{
  "type": "secure-enclave",
  "kdf":   "se-keychain-v1",
  "se_key": "<16-byte key id, b64>",
  "nonce": "<24 bytes, b64>",
  "ct":    "<seal(DEK), b64>"
}
```
A non-extractable SE P-256 key, created with `.privateKeyUsage` and, when the user enables "Require Touch ID", `.biometryCurrentSet`. The key's `dataRepresentation` is stored in the data-protection keychain, never in the vault file: generic password, service `com.ibrahemid.tessera`, account `se-key.<lowercase hex of the key id>`, `kSecAttrAccessibleWhenUnlockedThisDeviceOnly`, not synchronizable. `se_key` in the wrap is the random 16-byte id that names that item. The same add records the key's biometric setting on the item: `kSecAttrDescription` holds `tessera.biometry-required.v1` when the key was created with `.biometryCurrentSet` and is absent otherwise.

`wrapKey = HKDF-SHA256(ECDH(se_priv, se_pub)) -> 32 bytes` (self key-agreement; salt `tessera.se.salt.v1`, info `tessera.se.dek.v2`). `ct = XChaCha20-Poly1305(seal(DEK, wrapKey, nonce))`. The plaintext DEK never rests on disk; the biometric flag is an OS access-control attribute and does not change the wire format. This is the Mac app's default daily-unlock wrap (no argon2); the passphrase wrap is the cross-platform/export path and the SE-unavailable fallback.

Why the key lives in the keychain: an SE key blob is bound to the device, not to the app. Any process that holds the blob can ask the Secure Enclave to use it, silently when the key has no biometric flag. The data-protection keychain releases the item only to the app's access group, so a process that reads the vault file gets an id and nothing it can use.

**Legacy form (written by app versions before 1.2.0).** No `kdf` key; `se_key` is the key's `dataRepresentation` itself; info string `tessera.se.dek.v1`. The app still opens it, and on the first successful open it MUST:

1. create a keychain-held key, add the current-form wrap and remove the legacy wrap, in one write;
2. rotate the DEK (see *DEK rotation*), because the legacy blob in any older copy of the file still unwraps the old DEK. A vault with no passphrase wrap rotates immediately. A vault with a passphrase wrap rotates as soon as the passphrase is available (the next passphrase entry in the app, or `tess vault rekey`); until then the app shows that the step is pending. One exception: a vault with no passphrase wrap that also holds a Secure Enclave wrap this Mac cannot open (another Mac's) migrates without rotating and stays pending, because rotation would remove that Mac's only way in; it finishes once a recovery passphrase is set.

The pending state is stored on the keychain item, not in the vault file: `kSecAttrGeneric` holds `tessera.rotation-pending.v1` from the moment the item is created until the rotation that replaces the key.

The CLI never opens either form. It reports `ErrAppOnlyVault` when a `secure-enclave` wrap is present and no passphrase wrap is.

### App key wrap (Mac app only)

The app may add a passphrase wrap whose passphrase is a random secret it keeps in the Mac's keychain, so it can open the vault without the person's passphrase. On disk it is an ordinary passphrase wrap. Only the app knows which wrap it is, by its salt; every other surface treats it as a passphrase wrap it has no passphrase for. A DEK rotation in the app wraps the new DEK with the same secret under a new salt. A rotation by another surface removes it, like any wrap the caller cannot re-create.

## Base64

All `b64` fields are **base64 standard alphabet (RFC 4648 §4, `+/`), WITH `=` padding**. NOT base64url. Decoders MUST reject base64url, missing padding, embedded whitespace or line breaks, and any value whose decoded bytes do not re-encode to the same string (non-zero trailing bits).

## Canonical JSON (the sealed-before-encryption payload)

`payload.ct` decrypts to canonical JSON of the account array. "Canonical" is defined as MUST rules so both impls produce identical bytes (cross-decrypt depends on it):

1. Object keys sorted ascending by **UTF-8 byte order** (not locale, not language Dictionary order).
2. No insignificant whitespace. No newlines. UTF-8, no BOM.
3. Strings: Go `encoding/json` string escaping with HTML-escaping OFF (`json.Encoder.SetEscapeHTML(false)`), which is exactly:
   - The two-character escapes `\"`, `\\`, `\b`, `\f`, `\n`, `\r`, `\t` (Go 1.22 and later write `\b` and `\f`; earlier releases wrote `\u0008` and `\u000c`, and readers accept both). A control char `< 0x20` with no two-character form is `\u00XX` with lowercase hex (e.g. U+0001 -> `\u0001`). U+007F is written raw.
   - `/`, `<`, `>`, `&` are NOT escaped (that is what HTML-escaping off means).
   - No non-ASCII escaping: emit raw UTF-8. The ONE exception is the line separators U+2028 and U+2029, which Go always escapes as `\u2028` / `\u2029` regardless of the HTML-escaping setting; both cores MUST escape them too. `canonical_edge.json` and `canonical_edge_v2.json` pin all of the above.
4. Numbers: integers only, base-10, no leading zeros, no `+`, no exponent, no decimal point, no `-0`. Every integer fits `int64`. Readers MUST reject any other number form anywhere in the payload (`6.0`, `1e3`), and MUST reject a non-boolean `pinned` or a non-integer where an integer field is defined.
5. Secrets are RAW key bytes, base64-standard with padding (see above). Google-migration secrets arrive as raw bytes; Steam secrets are base64-decoded to raw bytes; otpauth secrets are base32-decoded to raw bytes. The payload normalizes ALL to raw-bytes-then-base64.
6. Parsers MUST reject duplicate keys, compared as byte strings after unescaping.
7. Arrays and objects nest at most 64 levels: the account array is level 1, an account object level 2, an extension value starts at level 3. Parsers MUST reject a deeper payload, and writers MUST refuse to produce one.

This canonical form is the SEALED-BEFORE-ENCRYPTION bytes. It is NOT a stable on-disk artifact: AEAD output differs every write (fresh nonce), so two encrypted files of the same accounts are NOT equal. Interop CI diffs the DECRYPTED canonical bytes, never the encrypted file.

### Account object
```jsonc
{
  "account": "john@example.com",
  "algorithm": "SHA1",            // SHA1 | SHA256 | SHA512
  "counter": 0,                    // HOTP only; 0 for totp/steam
  "created_at": 0,                 // unix seconds
  "deleted_at": 1760000000,        // v2, OPTIONAL; see Trash
  "digits": 6,
  "folder": "",
  "handle": "ac",              // OPTIONAL; see Handles
  "id": "uuid-v4",
  "issuer": "ACME",
  "note": "backup codes in the safe", // v2, OPTIONAL
  "order": 3,                      // v2, OPTIONAL; see Display order
  "period": 30,
  "pinned": false,
  "secret": "<raw bytes, b64-standard>",
  "tags": [],
  "type": "totp",                  // totp | hotp | steam
  "updated_at": 0
}
```
(Keys shown sorted, as they MUST be serialized.)

**Optional fields.** `handle`, `deleted_at`, `note` and `order` are omitted at their default (`""`, `0`, `""`, `0`). A writer MUST NOT emit them at the default, so a vault that uses none of the v2 fields serializes to the same bytes as before they existed.

| Key | Type | Omitted when | Since |
|---|---|---|---|
| `handle` | string | `""` | v1 |
| `deleted_at` | integer, unix seconds, > 0 | `0` | v2 |
| `note` | string | `""` | v2 |
| `order` | integer >= 1 | `0` | v2 |

**Extension fields (forward compatibility).** A reader MUST keep every account key it does not recognize and write it back unchanged, in canonical form, sorted among the known keys. Extension values are canonical JSON values: string, integer (rule 4), boolean, null, array, or object, with duplicate keys rejected at every depth. An account that carries an extension field makes the vault version 2. The payload is AEAD-authenticated, so carrying an unknown field after a successful decrypt is safe. Implementations before 1.2.0 dropped unknown fields on write; that is why any key outside the v1 set forces version 2, which those implementations refuse to open. A change that an older reader could not carry safely (one that alters the meaning of existing fields) still needs a new version number.

**Unrecognized type.** An account whose `type` is missing, or is a string other than `totp`, `hotp` and `steam`, still decodes, and the vault opens. Its `type` is kept as read and re-encodes unchanged (a missing `type` re-encodes as `""`). No code is generated for it. A write that changes only the wraps leaves the payload as it is, so the account survives byte for byte. Every write that validates the account list (any change to the accounts, a DEK rotation) is refused with the validation error, which names the account: `account "<id>": invalid type "<type>"`. No otpauth URI, QR code, transfer code or other app's export is written for it (`otpauth.md` § Export formats); an encrypted copy of the vault keeps it.

**Validation.** Before a write, each account is checked in this order and the first failure is reported: `type`, `id`, `secret` (non-empty), `algorithm`, `digits` (6 to 8, except Steam), `period` (positive, except HOTP), `counter`, `handle`, `deleted_at`, `order`, extension fields. An empty or absent secret fails validation, so a writer never writes one.

A writer never invents keys: it emits the fields this spec defines plus the extension fields it read.

## Trash

A **trashed** account has `deleted_at > 0`.

- Trashing sets `deleted_at = now` and `updated_at = now`. Restoring clears `deleted_at` and sets `updated_at = now`. Purging removes the account object from the payload.
- A trashed account is excluded from code generation, lists, search, account resolution, exports, and duplicate detection. It is reachable only through the Trash views (`tess trash`, the app's Trash).
- It keeps its `handle`. Handle uniqueness covers trashed accounts, so a restore never collides.
- Nothing purges automatically. Emptying the Trash is an explicit action on both surfaces.
- Merging two vaults needs no rule of its own for the Trash: where an account exists on both sides the copy with the newer `updated_at` wins, and that copy carries its `deleted_at`. After a purge the other vault's copy returns on the next merge and is reported as added.

## Display order

Both surfaces list live accounts in the same order:

1. accounts with `order > 0`, ascending by `order`;
2. then accounts without one, by `issuer`, then `account`, compared case-insensitively with runs of digits compared as numbers (`Service2` before `Service10`);
3. ties by `id`.

A surface that groups pinned accounts first applies that grouping before this order. A manual reorder assigns `order` 1..n to every live account and leaves `updated_at` alone. Canonical serialization still sorts the array by `id`; position in the array carries no meaning.

## Handles

A **handle** is a short, unique, user-typeable identifier for an account (e.g. `gi`, `go2`, `aw3`), shown alongside the account in both the CLI and the app and accepted wherever an account is looked up. It disambiguates accounts that share (or lack) an issuer.

- `handle` is an OPTIONAL string account field. When present it MUST match `^[a-z][a-z0-9]{0,11}$` (lowercase, leading letter, 1–12 chars) and MUST be unique across all accounts in the vault.
- It sorts between `folder` and `id` in the canonical key order (UTF-8 byte order), as shown above.

**Compatibility.** Vaults written before handles existed have no `handle` on their accounts. Handles are NOT required on disk: an account MAY omit the field. Implementations MUST auto-assign a handle to every account that lacks one at unlock (see *Handle assignment*). Assignment happens in memory at unlock; the implementation then persists the newly assigned handles **immediately on unlock, in a single atomic write** (re-wrap-free: the payload is re-sealed with the assigned handles; wraps untouched). A read-only open that cannot write (e.g. `--vault` pointing at a read-only file, or an export-only path) keeps the assigned handles in memory only and does not persist them; the same deterministic algorithm reproduces identical handles on the next writable unlock.

**User-editable.** Handles are user-editable. An edited handle MUST satisfy the charset and the uniqueness rules above; the interface rejects an edit that violates either. Auto-assignment NEVER overwrites a handle that is already present (whether original or user-edited).

### Handle assignment

Deterministic; both cores MUST produce identical handles for identical input.

**Assignment order.** When multiple accounts lack a handle, assign them in ascending `created_at`, then ascending `id` compared by UTF-8 bytes. This makes migration order-independent of vault storage order.

For each account needing a handle:

1. **Base source string.** Normalize the `issuer`: lowercase, keep only `[a-z0-9 ]` (drop everything else), collapse runs of whitespace to a single space, trim. If the result is empty, normalize the local part of `account` (the bytes before the first `@` byte) the same way. If that is also empty, the base is the literal `acct` used **verbatim** (skip step 2; do NOT re-derive it to first-two-chars; the base is `acct`, not `ac`), and proceed to step 3.
2. **Base.** Split the base source on spaces into words. A single word yields its first two characters (or its one character, if the word is a single char). Two or more words yield the first character of each of the first two words. If the resulting base begins with a digit, prefix it with `x`.
3. **Uniqueness.** If the bare base is not already taken by any existing handle in the vault, assign it. Otherwise assign `base` + `N`, where `N` is the smallest integer ≥ 2 such that `base`+`N` is not taken by ANY existing handle (including original and user-edited ones). Each newly assigned handle immediately counts as taken for the accounts assigned after it. Existing handles are NEVER renumbered when accounts are added or removed.

Lowercasing, here and wherever this spec compares text case-insensitively, is the simple per-scalar mapping of Unicode 17.0.0 (Go `unicode.ToLower`); `case_mapping.json` pins it for every scalar.

Examples: issuer `ACME` → `ac`; issuer `GitHub` (single word, first two chars) → `gi`; issuer `Google Cloud` → `gc`; issuer `1Password` (base `1p`, digit-leading) → `x1p`; empty issuer, account `alice@example.com` → local part `alice` → `al`; empty issuer and empty account → `acct`. A second `GitHub` when `gi` is taken → `gi2`; a third → `gi3`; if a user already edited some handle to `gi2`, the auto-assigned third `GitHub` skips to `gi3`.

## Account resolution (CLI/app lookup)

When the user references an account by a text query, both the CLI and the app resolve it by this precedence:

1. **Exact `id`** match: the trimmed query equals the full account `id`, case-sensitive.
2. **Exact handle** match (handles are always lowercase; compare against the lowercased query).
3. **Exact `issuer` or `account`** match, case-insensitive.
4. **Unique substring** match against `handle`, `issuer`, or `account`, case-insensitive.

The first stage that yields exactly one account resolves. If a stage yields more than one match, the interface MUST present the matching accounts (each shown with its handle) so the user can pick, rather than failing with a bare "not found" / "ambiguous" error. Only when no stage matches anything is it an unresolved-account error.

**Editing handles.** Editing a handle is a first-class action, not a buried setting. The CLI MUST provide a dedicated `tess alias <account> <new-handle>` command (in addition to any `--handle` flag on the modify path), and the app MUST expose the handle as an editable field on the account. Both surfaces apply the same charset and uniqueness validation as auto-assignment. Changing a handle frees the old value, which then becomes available to future auto-assignment.

## Vault path

Canonical shared path: `$XDG_DATA_HOME/tessera/vault.json` (default `~/.local/share/tessera/vault.json`; on Windows `%LOCALAPPDATA%\Tessera\vault.json`), overridable by `--vault` / `$TESSERA_VAULT`. The Mac app keeps its own vault in its sandbox container until the user points it at a shared one. For a shared vault the app obtains a user-granted **security-scoped bookmark** to the folder that holds the vault (for the default path, `~/.local/share/tessera/`) and persists it; it does not relocate the vault. Folder access is what lets the app use the lock and backup files below. A bookmark to the vault file alone (granted by app versions before 1.2.0) still opens the vault, without the lock. A vault path that is a symbolic link is resolved once, when the path is resolved, and the target is used for the lock sidecar, the temporary file, `<vault>.bak` and the rename; a link whose target does not exist is an error that names the link and its target.

## Size limit

A vault file is at most 64 MiB (67108864 bytes). The limit covers every file in this format: the vault, `<vault>.bak`, the other vault of a merge, an encrypted export and an automatic backup.

- **Reading.** A reader checks the size before it reads the file and refuses a larger one. A file that grows past the limit while it is read is refused the same way.
- **Writing.** A writer encodes the file first and refuses the write when the encoded bytes are larger than the limit. A refused write changes nothing: no temporary file is created, and the vault, `<vault>.bak`, the backup folder, the wrap record and every other file the command writes stay as they were. A two-way merge checks both vaults before it writes either. An import, merge, restore or edit that would cross the limit adds or changes nothing and reports that one error.
- **Backups.** A day file that would cross the limit is not written. The vault write it follows stands, and the surface reports that no backup was written.

The CLI error, with the encoded size in bytes:

```
error: <path> would be <size> bytes, larger than the 67108864 bytes Tessera can open; nothing was changed. Import fewer accounts, or empty the Trash with `tess trash empty`.
```

For a day file the CLI warns instead:

```
warning: no backup written to <folder>: <path> would be <size> bytes, larger than the 67108864 bytes Tessera can open
```

## Writing the vault

Every writer, on every write:

1. Hold the lock (below) from before the read that the write is based on until the rename completes.
2. Read the current file and base the change on it. A writer MUST NOT write wraps or accounts it loaded earlier and kept in memory: it re-reads under the lock, opens the fresh payload with the DEK it holds, applies its change to the fresh account list, and reseals the fresh envelope. If the held DEK no longer opens the payload (the DEK was rotated elsewhere), the writer stops and asks for an unlock.
3. Encode the new envelope and stop when it is over the size limit (see *Size limit*).
4. Copy the current file to `<vault>.bak` (mode 0600), replacing the previous backup.
5. Write the new envelope to a temporary file in the same directory (mode 0600, created exclusively), flush it to stable storage (`F_FULLFSYNC` on macOS, `fsync` elsewhere), rename it over the vault, then flush the directory.

**Lock.** An exclusive advisory lock on the sidecar `<vault>.lock` (`flock(LOCK_EX)` on Unix, `LockFileEx` on Windows). The sidecar is created 0600, is never deleted, and is opened without following a symlink. A waiter gives up after a bounded wait with an error that names the lock.

**Without folder access.** The sandboxed app with a file-only bookmark cannot reach the sidecar or the backup. It still follows step 2 immediately before its atomic replace, which narrows the window for a lost update to the time between that read and the rename. The app asks for folder access to close it.

**Backup generation.** `<vault>.bak` is the vault as it was before the last write. An implementation that cannot parse or authenticate the vault names the backup in its error and offers to open it; it never swaps it in silently. A DEK rotation deletes the backup after the new vault is durable, since the backup is sealed under the old DEK.

## Merging vaults

A merge folds the accounts of a source vault into a destination list. Account identity is the `id`. Each source account, in source order, lands in exactly one count:

**HOTP counters never move backwards.** When both copies of an `id` are `hotp` with equal secret bytes, the result carries the larger of the two counters, whichever copy wins.

1. **Same `id`, equal or older `updated_at`:** the destination copy stays. When the HOTP counter rule gives it a larger counter, it takes that counter, keeps its own `updated_at` (the larger of the two) and is counted as updated. Otherwise nothing changes and it is counted as unchanged.
2. **Same `id`, strictly newer `updated_at`:** the source copy is to replace the destination copy, `deleted_at` included, so a trash or a restore carries over, with the counter the HOTP counter rule gives. The destination handle is kept; the incoming handle is used only when the destination copy has none. The copy is validated with that handle first; one that fails validation is not applied and is counted as invalid. Otherwise it replaces the destination copy and is counted as trashed when the destination copy was live and the new copy is in the Trash, and as updated in every other case (a restore, or a newer copy on the same side of the Trash).
3. **New `id`, live, and a live destination account has the same content** (type, issuer and account name compared case-insensitively, and the secret bytes, each field on its own, so issuer `a|b` with account `c` differs from issuer `a` with account `b|c`): not added. Counted as duplicate. A trashed account is never a duplicate and never makes one. Accounts added or replaced earlier in the same merge count as destination accounts.
4. **New `id` that fails account validation:** not added. Counted as invalid.
5. **Otherwise:** appended. Counted as added.

An account purged on one side is a new `id` to that side, so it returns from the other.

After the pass, handles are deduplicated (the first account in list order keeps a shared handle and later ones lose it), missing handles are assigned as in *Handle assignment*, and uniqueness is checked before the write. A side is written only when its added, updated or trashed count is above zero.

**One-way** (`tess merge <source>`) writes the local vault only. **Two-way** (`--two-way`) merges the source into the local list, and merges the local list as it was before the run into the source list. Neither direction changes the lists it is given. It holds both vault locks, writes the local vault first and then the source, so a failed local write leaves the source untouched. A symlinked source resolves like the vault path. A two-way merge refuses a source that is the same file as the vault.

The `merge` set in `testvectors.json` pins these rules: per case, both input lists, each side's canonical JSON after the run, whether each side is written, and each side's `added`, `updated`, `trashed`, `unchanged`, `duplicate` and `invalid` counts.

## DEK rotation

Rotation generates a new random DEK, reseals the payload under it, and rebuilds the wraps.

- A passphrase change rotates (`tess vault passwd`, the app's Change recovery passphrase). Without rotation, an old copy of the file plus the old passphrase would decrypt every later version of the vault.
- `tess vault rekey` rotates and keeps the passphrase.
- The legacy Secure Enclave migration rotates (see *Secure Enclave wrap*).
- The caller re-creates every wrap it can: the passphrase wrap from the passphrase it was given, its own Secure Enclave wrap from a fresh key. A wrap it cannot re-create (the app's Secure Enclave wrap, from the CLI; a wrap type it does not know) is removed, because it would wrap the old DEK. The surface that lost its wrap adds a new one at its next passphrase unlock. The caller reports the type of each removed wrap once, in the order of that type's first wrap in the file.
- Rotation never proceeds if it would leave the vault with no wrap.
- The surface that rotates records as retired the passphrase wraps it removed and the wraps it had already replaced or removed under the old key, and its automatic backups then delete the backup files that carry them (see *Automatic backups*).
- Adding an unlock method wraps the current DEK and does not rotate. Removing one deletes the wrap, and for a keychain-held Secure Enclave key also deletes the key item, which makes any copy of that wrap useless.

## Automatic backups

A backup folder is optional and configured per surface: `$TESSERA_BACKUP_DIR` (an absolute path) for the CLI, a folder chosen in Settings for each vault location in the app. Both surfaces follow the same rules, so they can share a folder, and several vaults can share one. Nothing a vault file or a backup file contains is enough to delete a file: a deletion follows only from what the surface recorded itself, a key test it ran with the vault key, or a choice the person made.

- **When.** The app backs up every committed write, including one that completes after the vault locks, and at quit waits a bounded time for pending backups. At unlock it backs up when the vault's content (the SHA-256 of its canonical encoding) differs from the last backup it wrote of that vault, and otherwise runs only an owed cleanup. The CLI backs up after every command that writes the vault and on `tess vault backup`. Other CLI commands (`tess code`, `tess list`, `tess vault status` and the like) never write to the backup folder or to the wrap record. A vault rewrite the CLI makes at unlock, to persist a wrap cost upgrade or assigned handles, writes no backup and leaves the wrap record unchanged; the next write a CLI command makes to the vault, in the same command or a later one, backs it up, and a backed-up wrap the upgrade replaced is unverified until a key test decides it.
- **Content.** The envelope that was just written, keeping only passphrase wraps. A Secure Enclave wrap opens on one Mac only and has no use in a backup. The app also removes its app key wrap (see *App key wrap*): its secret never leaves the Mac. An envelope left with no passphrase wrap is not backed up; the surface says so where backups are configured.
- **Wrap fingerprint.** A passphrase wrap is identified by the lowercase hex SHA-256 of these bytes in order: the ASCII text `tessera-wrap`, a line feed, `kdf`, a line feed, `params.v`, a line feed, `params.m`, a line feed, `params.t`, a line feed, `params.p`, a line feed, then the decoded `salt` (16 bytes), `nonce` (24 bytes) and `ct`. Integers are ASCII decimal without leading zeros (`0` for zero, a leading `-` for a negative `params.v`). No other member is part of the fingerprint. A wrap has no fingerprint when it is not a passphrase wrap, when its `kdf` contains a line feed, when its `params` do not parse, or when its `salt` is not 16 bytes or its `nonce` is not 24 bytes. Two wraps are identical when their fingerprints are equal.
  Vector: the wrap `{"type":"passphrase","kdf":"argon2id","params":{"v":1,"m":131072,"t":3,"p":4},"salt":"AAECAwQFBgcICQoLDA0ODw==","nonce":"EBESExQVFhcYGRobHB0eHyAhIiMkJSYn","ct":"KCkqKywtLi8wMTIzNDU2Nzg5Ojs8PT4/QEFCQ0RFRkdISUpLTE1OT1BRUlNUVVZX"}` (salt bytes 0 to 15, nonce bytes 16 to 39, ct bytes 40 to 87) has the fingerprint `10b3ffab89b8d7526d0e7b0aeb5d49690a8270e71e3d4090373e61362af411c9`; with `"p":5` it is `6f73c5d56af4a30b207f8198fe0b29c5bfdcdd0b1c667662c37ea76c333271ee`.
- **Wrap record.** Each surface keeps, per vault path and outside the vault, a record of wrap fingerprints in five lists:
  - *backed up*: the passphrase wraps in its last backup of that vault;
  - *superseded*: wraps the surface replaced or removed itself without changing the DEK (a cost upgrade, a removed passphrase, the app key wrap), and observed wraps that passed the key test;
  - *retired*: wraps the surface removed itself in a DEK rotation, also when it had no record before (the record is then created if a backup folder is configured), and the wraps that were superseded or passed the rotation test when it rotated (see *Rotation test*);
  - *unverified*: backed-up wraps the vault no longer carries and the surface did not remove itself, until a key test decides them;
  - *undecided*: wraps a key test found under another key, until the person chooses.
  A wrap the vault carries again leaves every list but *backed up*. Retiring makes a cleanup owed. When no cleanup is owed, *retired* keeps its 32 most recent entries; *superseded* always keeps its 32 most recent and *unverified* its 64 most recent. A missing or damaged record is an empty one. After a surface replaces the vault itself (a new vault, a restore), it empties *backed up*, *superseded* and *unverified*. The record is created only when a backup folder is configured for that vault; an existing record is kept up to date while backups are off. The CLI keeps it in `$XDG_STATE_HOME/tessera/backups/<id>.json` (default `~/.local/state/tessera/backups/`; on Windows `%LOCALAPPDATA%\Tessera\state\backups\` unless `XDG_STATE_HOME` is an absolute path), where `<id>` is the lowercase hex SHA-256 of the resolved vault path, mode `0600` in a `0700` folder. The app keeps it in its preferences next to the folder chosen for that vault location.
- **Key test.** It runs only while the surface holds the vault key (the app while the vault is unlocked; the CLI in a command that writes the vault and in `tess vault backup`), only in the configured folder, only when *unverified* is not empty, and not in the backup pass that follows the surface's own DEK rotation. Among the files whose names match `tessera-backup-[0-9]{8}.json` exactly, other than the vault file, the surface takes the one with the latest name that carries an unverified or superseded wrap and decrypts its payload with the vault key. If it decrypts, the unverified wraps become superseded. If not, the unverified and the superseded wraps become undecided. If no readable file carries one, the unverified wraps leave the record.
- **Rotation test.** Before the surface's own DEK rotation commits, when an unverified or superseded wrap is recorded, it runs the key test with the key the rotation replaces, on the unverified and superseded wraps. If the file decrypts, the unverified wraps are retired with the rest. If not, the unverified and the superseded wraps become undecided. If no readable file carries one, the unverified wraps leave the record. If the folder cannot be read or none is configured, the unverified wraps become undecided, and so do the superseded wraps when any wrap was unverified. The rotation then retires the wraps it removed and every wrap still superseded. Undecided wraps stay undecided.
- **Belonging.** A file belongs to the vault when it parses as a vault envelope and carries a passphrase wrap identical to one of the backup content's or to a superseded or retired wrap. A file that does not belong and carries an undecided wrap is an *undecided backup*. A surface reads a file in the backup folder only when it is a regular file, opened without following a symbolic link, and no larger than the size limit (see *Size limit*). A file it cannot read or parse belongs to no vault.
- **Name.** `tessera-backup-YYYYMMDD.json`, the date in UTC: one file per day. Names are compared byte for byte.
- **Day file.** When no entry has the day name, the day file is created with a rename that never replaces; if a file appeared meanwhile, the checks below run once more. An existing day file is replaced only when all of these hold:
  1. it is not the vault file under any of its names, compared by file identity;
  2. it is a regular file, not a symbolic link or a folder;
  3. the folder listing has an entry whose name equals the day name byte for byte (on a case-insensitive or normalizing volume, `TESSERA-BACKUP-20261120.json` is a different file);
  4. it belongs to the vault.
  Otherwise nothing is written and the surface reports the file: an undecided backup with the choice described in *Undecided backups*, a file it cannot open or read as unreadable with the cause, any other file with a request to move or rename it.
- **Write.** A temporary file named `.tessera-backup-` followed by ASCII letters and digits and `.tmp`, in the backup folder, created exclusively with mode `0600`, flushed to stable storage (`F_FULLFSYNC` on macOS, `fsync` elsewhere) and renamed over the day file; then the folder is flushed. When only the folder flush fails, the backup counts as written, the surface reports that it may not survive a power loss, and retention and cleanup still run. No lock: concurrent writers of the same vault produce files that belong to it.
- **Temporary files.** Before a backup write, a surface deletes from the backup folder the files whose names match `\.tessera-backup-[0-9A-Za-z]+\.tmp` exactly, that are regular files with mode `0600` owned by the user, and that are more than 24 hours old (not on Windows). No other file is swept.
- **Retention.** After a successful day write, rank the files whose names match `tessera-backup-[0-9]{8}.json` exactly and whose eight digits are a real calendar day no later than the current UTC day, and keep the 30 newest names. Each older one is deleted only when it belongs to the vault, is a regular file and is not the vault file. Files of other vaults and undecided backups count toward the 30 and are never deleted by retention. A matching name with any other date is neither counted nor deleted. When no cleanup is owed and no wrap is undecided, the surface reads only the day file and these older files.
- **Cleanup.** While a cleanup is owed, each backup pass in the configured folder, after the day write and whether or not the day file was written, deletes every file whose name matches `tessera-backup-[0-9]{8}.json` exactly, whatever its date, that carries a retired wrap and no passphrase wrap of the backup content, except the vault file. A file that is not a regular file, is larger than the size limit or does not parse as a vault envelope is skipped. A file the surface cannot open or read is kept, keeps the cleanup owed and is named in the cleanup failure the surface reports; later passes try it again. The cleanup stays owed until a pass lists the folder, deletes every such file and finds no file it cannot read; a file already gone counts as deleted. A superseded or undecided wrap never makes a file a cleanup target.
- **Deletion.** Immediately before deleting a file in the backup folder (retention, cleanup, deleting undecided backups), the surface looks the name up without following a symbolic link and compares its device, inode, size and modification time with the file it read and classified. When the name is gone, the file counts as deleted. When any of them differs, the file is kept and nothing is reported: retention leaves it, and the cleanup stays owed.
- **Undecided backups.** While a wrap is undecided, each backup pass in the configured folder counts the undecided backups; when there are none, the undecided wraps leave the record. Undecided backups are not replaced, not deleted by retention and not cleaned up, also after the surface's own DEK rotation. The surface tells the person once, with their number and the folder, that they open with a key the vault does not use, because the vault's passphrase or key was changed elsewhere or another vault file was put at its path, and offers two choices: delete them (the undecided wraps become retired, and the cleanup runs) or keep them (the undecided wraps leave the record, and the files count as another vault's). The app shows the choice in Settings until it is made and confirms before deleting. The CLI warns once on a command that writes the vault, shows the count in `tess vault status` and on `tess vault backup`, and takes the choice as `tess vault backup --delete-old-key` or `tess vault backup --keep-old-key`.
- **The vault itself.** Neither the day write, retention, cleanup nor the key test replaces, deletes or decrypts the vault file, under any of its names, compared by file identity.
- **Failure.** A failed backup write never undoes or fails the vault write. The CLI prints a warning on stderr, the app shows a notice; each names the folder or file and says what to do. The CLI prints nothing when the backup, retention and cleanup succeed and nothing is undecided.
- **Restore.** A backup is an ordinary vault file: it opens with the passphrase it was written under, can be merged into a vault, or can replace one.
- **Limits.** These are outside the cleanup and the key test: copies kept by a sync provider's version history; files left in a folder the surface no longer points at; files whose wraps are in no list of the record (a lost, reset or damaged record, entries past the caps, backups the person chose to keep, wraps only the other surface backed up); unverified wraps until a surface holding the key runs; superseded wraps retired at a rotation whose folder could not be read while no wrap was unverified, when the vault file had been replaced before it. A same-day file that appears between the day-file checks and the rename is replaced. Vaults that share a folder share its 30 retained names. Each copy of a vault (the same vault file at another path or on another computer) needs its own backup folder: a copy carries the same wraps, so copies sharing a folder replace each other's day files, and after a passphrase or key change in one copy, the backups of the others in that folder are deleted as old-key backups. tess 1.2.0 and earlier, sharing the folder, delete every matching file after a rotation.

## Failure modes (negative tests, MUST reject)

- Tampered ciphertext or tag (AEAD auth failure).
- Wrong passphrase (argon2id -> wrong wrapKey -> DEK unseal fails).
- Truncated / malformed envelope, bad base64, base64url input, missing padding, base64 with embedded line breaks or non-zero trailing bits.
- Duplicate JSON keys in the envelope or in the decrypted payload, at any depth.
- Envelope keys in the wrong case (`"WRAPS"`).
- Zero wraps, or more than 16.
- Passphrase wrap with `kdf` other than `argon2id`, a salt that is not 16 bytes, or cost parameters outside the bounds (`t = 0`, `p = 0`, `p = 17`, `m < 8p`, `m > 1048576`, `m * t > 4194304`).
- A non-integer number, or a non-boolean `pinned`, in the decrypted payload.
- Unknown `version` or `aead`.

## Handle test vectors

`testvectors.json` and `canonical_edge.json` MUST cover handles so both cores stay byte-identical. The Go implementer regenerates these via `go/internal/vectorgen`; the coverage below is the contract.

- Accounts serialized WITH a `handle` field (canonical output includes it in sorted position between `folder` and `id`).
- Multi-word issuer → base from first char of each of the first two words (e.g. `Google Cloud` → `gc`).
- Digit-leading issuer → `x`-prefixed base (e.g. `1Password` → `x1p`).
- Empty issuer with an email account → base from the local part (e.g. issuer `""`, account `alice@example.com` → `al`).
- Collision chain producing `base`, `base2`, `base3` from three accounts with the same base.
- A user-edited handle occupying `base2` so the next auto-assignment skips to `base3` (proves auto-assign avoids taken handles and never renumbers).
- An account `x@` + U+0301 + `y.com` with no issuer: the local part ends at the `@` byte, so the base is `x`.
- Ids U+00E9 and `e` + U+0301 with equal `created_at`: the byte-smaller id (`e` + U+0301) is assigned first.

## Version 2 test vectors

`testvectors.json` and `canonical_edge_v2.json` (two version 2 accounts in canonical form; `canonical_edge.json` stays the version 1 file) MUST also cover:

- Canonical output for an account with each of `deleted_at`, `note`, `order` alone and all three together (sorted positions: `deleted_at` between `created_at` and `digits`; `note` and `order` between `issuer` and `period`).
- An account whose v2 fields are all at their defaults serializes to the v1 bytes.
- The version rule: a payload with any v2 or extension field yields `version: 2`; clearing them yields `version: 1`.
- An extension field with a nested object, an array, a string with characters from the escaping rules, and a negative integer: parsed, re-emitted byte-identical, sorted among the known keys.
- Negative: a float in an extension field; a duplicate key inside an extension object; `"pinned": 1`; `"digits": 6.0`.
- A version 2 envelope that both cores cross-decrypt, and the envelope negatives listed under *Failure modes*.
- An envelope with an unknown top-level key and a wrap of unknown type: both survive a load and save.
- An envelope as Foundation's `JSONEncoder` writes it (indented, ` : ` after keys, `/` escaped as `\/`): every Tessera app release writes this form, and both cores MUST open it.
- `\b` and `\f` in a string value, written as two-character escapes.
- Nesting at level 64 accepted and level 65 rejected, in an unknown envelope key and in an extension value.
- `rotation_extra_passphrase`: a rotation of an envelope holding a second passphrase wrap, a Secure Enclave wrap and a wrap of unknown type. The result keeps one passphrase wrap under the new passphrase, reports the three removed wraps, keeps the unknown top-level key and opens to the expected canonical JSON.
- `exports`: the vault in each format under *Export formats* in `otpauth.md`, byte for byte, with the accounts each format skips. The accounts include folders, tags, notes and names with characters from the escaping rules, and one of unknown type in a folder of its own, which every format leaves out. `exports.unknown_type_only` holds just such an account: every format renders no file and no transfer code, and reports the one skip.
- `merge`: the cases under *Merging vaults*, including the HOTP counter rule on both paths and the field-by-field content comparison.
- `unknown_type`: a payload with an account of unknown type and one without `type`, its canonical re-encoding, the validation error for each, and that neither gets a code or an otpauth URI.
- `otp_time_range`: TOTP and Steam codes at the epoch and at the largest time both cores represent exactly, and the refusal of times before the epoch.
- `hotp_counter_range.code_refused`: no HOTP code for a counter outside `0..9223372036854775806`.
- `envelope_strict.line_separators`: U+2028 and U+2029 in an unknown top-level key, an unknown wrap and an extra Secure Enclave wrap member, written back escaped.
- `case_mapping.json`: the lowercase and uppercase mapping of every scalar that has one, with the Unicode version.
