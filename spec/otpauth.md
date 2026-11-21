# Tessera OTP & otpauth Spec

Both cores MUST implement these identically. Vectors in `testvectors.json`.

## TOTP (RFC 6238)
`T = floor((unixNow - T0) / period)`, T0 = 0, default period 30s. `code = HOTP(K, T)`. HMAC = SHA1 (default) | SHA256 | SHA512. Digits 6 (default) | 7 | 8, zero-padded. Remaining seconds = `period - (unixNow mod period)`.

`unixNow` is whole seconds, rounded down, and MUST be in `0 ..= 2^63 - 1`; the step arithmetic is 64-bit signed and cannot overflow. A time before the epoch, or one beyond that range or not finite in a core whose clock is floating point, is refused with an error and produces no code, for TOTP and Steam alike. Algorithm names are matched after trimming white space, case-insensitively; Steam ignores the algorithm field.

## HOTP (RFC 4226)
`HOTP(K, C) = Truncate(HMAC(K, C_8byte_bigendian))`. Dynamic truncation:
```
offset  = HMAC[len-1] & 0x0f
binCode = (HMAC[offset]&0x7f)<<24 | (HMAC[offset+1]&0xff)<<16
        | (HMAC[offset+2]&0xff)<<8 | (HMAC[offset+3]&0xff)
code    = binCode mod 10^digits        // zero-padded
```
Counter persisted; incremented on copy/view (CLI flag controls). The stored counter is in `0 ..= 2^63 - 2`: a parser MUST reject a larger value, and an implementation MUST refuse to advance a counter that is already at the maximum instead of overflowing, and MUST refuse to generate a code for a counter outside that range.

## Steam Guard
RFC 6238 base (HMAC-SHA1, period 30, T0 0). Differences:
- Secret supplied as **base64** (decode to raw bytes; store raw in vault).
- 5-character code. Alphabet `23456789BCDFGHJKMNPQRTVWXY` (26 chars).
- From the 31-bit dynamic-truncation integer `fullcode`: `for i in 0..4: out += ALPHABET[fullcode % 26]; fullcode /= 26`.

## base32 (RFC 4648 §6)
Alphabet `A-Z2-7`, case-insensitive (uppercase-normalize), `=` padding (strip then re-pad on decode), strip whitespace and `-`. Used ONLY at otpauth import/export boundaries; vault stores raw bytes.

Decoding is lenient about how a key is written and strict about what it means. After stripping, both cores MUST reject: empty input; a length of 1, 3 or 6 (mod 8), which no byte count can produce; and any input whose decoded bytes do not re-encode (unpadded) to the stripped, uppercased input, i.e. non-zero bits past the last whole byte (`MZ` decodes the same byte as `MY` and is rejected; `MZXW7` re-encodes to `MZXW6` and is rejected). Accepting these would store a secret other than the one the user was given, and it would generate wrong codes forever.

## Text fields (issuer, account, folder, tags, note)

Names arrive from QR codes, links and other apps' exports, and are later printed in terminals and lists. Every boundary that accepts one (otpauth and migration parsing, every importer, manual entry, CLI flags, rename and edit) MUST clean it the same way before the account is stored, so both cores store identical bytes:

1. Remove these code points: U+0000 to U+001F, U+007F, U+0080 to U+009F (C0, DEL, C1), U+202A to U+202E and U+2066 to U+2069 (bidirectional embedding, override and isolate controls), U+FEFF.
2. Trim leading and trailing Unicode white space.

`note` follows the same rule with two exceptions: U+000A (line feed) and U+0009 (tab) are kept, and `\r\n` or a lone `\r` becomes `\n` before step 1.

Left-to-right and right-to-left marks (U+200E, U+200F, U+061C) and zero-width joiners (U+200C, U+200D) are kept: Arabic, Hebrew, Persian and Indic names need them.

Cleaning applies to new input only. A vault may already hold names with these characters, so every surface that prints a name MUST also escape them at display time (the CLI and TUI render a removed-class code point as a visible escape such as `\x1b`). `--json` output relies on JSON string escaping.

## otpauth:// URI (Key Uri Format)
`otpauth://TYPE/LABEL?PARAMS`, TYPE = `totp|hotp|steam` (`steam` non-standard, see below). LABEL = `issuer:account`, percent-encoded, `issuer:` prefix optional. Params:

| param | required | default |
|---|---|---|
| `secret` | yes | base32 (RFC4648), padding optional |
| `issuer` | recommended | must match label prefix if both present |
| `algorithm` | no | `SHA1` |
| `digits` | no | `6` |
| `period` | no (totp) | `30` |
| `counter` | yes (hotp) | — |

Strictness (both cores MUST match):
- The scheme is matched case-insensitively (`OTPAUTH://` is an otpauth URI).
- Invalid percent-encoding in the label or a query value (`Ac%ZZme`) rejects the URI.
- `counter` for hotp is a base-10 integer in the range given under § HOTP.

Steam in otpauth (both directions MUST match):
- Parse: type `steam`, or the heuristic `otpauth://totp/...` with issuer `Steam` (case-insensitive), yields a Steam account. Steam digits default to `5`; a `digits` param other than `5` is rejected. Non-integer `digits`/`period` are rejected for all types.
- Emit: Steam accounts export as `otpauth://steam/...` with `digits=5` (compatible with Aegis and other steam-aware clients).

### Label encoding (both cores MUST match, byte for byte)

The label separator is a *structural* colon, so a colon inside an issuer or an account name has to be distinguishable from it. Both directions operate on the percent-encoded label, never on the decoded string:

- **Emit.** Percent-encode `issuer` and `account` *independently*, then join them with a literal `:`. The separator is the ONLY unencoded colon in the label: a `:` inside either component MUST be emitted as `%3A`. `/` MUST be emitted as `%2F`. Omit the `issuer:` prefix entirely when the issuer is empty.
- **Parse.** Strip the leading `/` from the path, split the still-encoded label on its FIRST literal `:`, then percent-decode each side separately and trim surrounding whitespace. No colon means the whole label is the account. Decoding exactly once is required: decoding the label before splitting turns `Acme%3A%20Prod:me` into two wrong fields, and decoding a second time after the URI parser already decoded once corrupts any label containing a literal `%` (`%25off` fails to parse; `a%2541b` silently becomes `aAb`).

This makes export/re-import lossless for issuers and accounts containing `:`, `%`, `/`, spaces, and non-ASCII text. The `issuer` query param carries the same value as the label prefix and MUST agree with it.

### Query encoding (both cores MUST match)

Query parameter names and values are percent-encoded: every byte outside the RFC 3986 unreserved set (`A-Z a-z 0-9 - . _ ~`) is escaped, so a space is `%20` and a literal plus is `%2B`.

- **Emit.** A space MUST be `%20`. The legacy `application/x-www-form-urlencoded` form (space as `+`) MUST NOT be emitted: a parser built on percent-decoding alone reads that `+` as a literal plus, so `issuer=Acme+Corp` fails the issuer/label agreement check against a label carrying `Acme%20Corp`.
- **Parse.** A `+` in a query value MUST be read as a space, and the substitution happens BEFORE percent-decoding so a plus written as `%2B` stays a plus. Other emitters still use the legacy form, and both cores must import them identically.

The label is a path component, not a query value: `+` there is a literal plus in both directions, and a space is `%20`.

Emit (export): label per the rules above, `issuer` param percent-encoded; secret base32 no-pad; include issuer param.

An account whose `type` is not `totp`, `hotp` or `steam` (`vault-format.md` § Unrecognized type) has no otpauth URI. Both cores refuse to emit one rather than write it as `totp`, with the error `account "<id>": unknown type "<type>"; update Tessera to export it`, each value quoted whole with Go `strconv.Quote` rules.

### Error text (both cores MUST match)

An error never repeats the `secret` parameter. A value an error quotes (the scheme, the type, an issuer, `algorithm`, `digits`, `period`, `counter`) is written with Go `strconv.Quote` rules over its bytes, so each byte of an invalid UTF-8 sequence is `\xNN`. A value longer than 16 bytes is cut after the last whole character that fits in 16 bytes (a byte of an invalid sequence counts as one character), followed by `…` and its length in bytes: `"0otpauth://hotp/"… (43 bytes)`.

## otpauth-migration:// (Google Authenticator export)
`otpauth-migration://offline?data=<URL-encoded base64 of protobuf>`. Decode: URL-decode -> base64-decode -> protobuf `MigrationPayload`.

```proto
message MigrationPayload {
  enum Algorithm  { ALGORITHM_UNSPECIFIED=0; ALGORITHM_SHA1=1; ALGORITHM_SHA256=2; ALGORITHM_SHA512=3; ALGORITHM_MD5=4; }
  enum DigitCount { DIGIT_COUNT_UNSPECIFIED=0; DIGIT_COUNT_SIX=1; DIGIT_COUNT_EIGHT=2; }
  enum OtpType    { OTP_TYPE_UNSPECIFIED=0; OTP_TYPE_HOTP=1; OTP_TYPE_TOTP=2; }
  message OtpParameters {
    bytes secret=1; string name=2; string issuer=3;
    Algorithm algorithm=4; DigitCount digits=5; OtpType type=6; int64 counter=7;
  }
  repeated OtpParameters otp_parameters=1;
  int32 version=2; int32 batch_size=3; int32 batch_index=4; int32 batch_id=5;
}
```
`secret` is RAW bytes (NOT base32). Multi-QR exports share `batch_id`, indexed `batch_index` of `batch_size`; merge before completing import. Map `ALGORITHM_MD5` -> reject with a clear error (not supported by RFC TOTP clients).

Strictness (both cores MUST match; the Go core is the reference):
- The scheme and the host `offline` are matched case-insensitively.
- An enum value this spec does not list (`algorithm`, `digits`, `type`) rejects the entry; it is never mapped to a default. `*_UNSPECIFIED` (0) maps to SHA1, six digits and TOTP respectively.
- `name` and `issuer` go through § Text fields. A `name` containing `:` is split on its first `:` into issuer and account; a non-empty `issuer` replaces the prefix.
- A TOTP entry whose issuer is `Steam` (case-insensitive) becomes a Steam account. An HOTP entry never does.
- `counter` follows the range under § HOTP; a negative or larger value rejects the entry.
- Protobuf decoding is strict: a field with the wrong wire type, a varint longer than 10 bytes or whose tenth byte exceeds 1, and a length that runs past the end of the buffer each reject the payload. Lengths are compared as unsigned 64-bit values before any narrowing.
- A host other than `offline` is refused without quoting it: `migration: unexpected host; the link must start with otpauth-migration://offline?`. The scheme is quoted as § Error text says.
- A protobuf failure has a fixed text, whatever build of the protobuf library reads it: `unexpected EOF`, `proto: invalid field number`, `proto: variable length integer overflow`, `proto: cannot parse reserved wire type`, `proto: mismatching end group marker`, and `proto: parse error` for any other failure, the nesting limit included.

## Input detection
Both cores classify a text payload by the first matching rule, in order (Go `internal/detect`, Swift `InputDetect`, byte-identical):

1. Prefix `otpauth-migration://` (case-insensitive scheme) -> Google Authenticator migration parse (multi-account).
2. Prefix `otpauth://` (case-insensitive scheme) -> single-account otpauth parse.
3. Whole-blob app export. Evaluated on the ENTIRE trimmed input, before the per-line split, in this order:
   - 3a. First non-whitespace byte `[` or `{` -> JSON export ladder (below). Kind `export-json`.
   - 3b. First line (after stripping a UTF-8 BOM and a trailing `\r`) matches a registered CSV header EXACTLY, byte for byte, case-sensitive -> CSV export ladder (below). Kind `export-csv`.
   - 3c. First 4 bytes are `PK\x03\x04` -> zip container. If it holds `export.data`, it is a 1Password 1PUX export; otherwise reject as an unrecognized archive. Kind `export-binary`.
   - 3d. First 16 bytes are ASCII `AUTHENTICATORPRO` or `AuthenticatorPro` -> encrypted Stratum / Authenticator Pro backup; reject naming the app. Kind `export-binary`.
4. Bare base32 setup key (guardrail below) -> TOTP, defaults SHA1 / 6 digits / period 30, empty issuer and account.

Rule 3d MUST stay ahead of rule 4: `AUTHENTICATORPRO` and `AuthenticatorPro` are both 16 letters that decode cleanly as base32, so a setup-key check reached first would classify an encrypted backup as a valid key.

No rule matches -> `invalid`.

Multiline input: split on line breaks, classify each non-empty line independently by the same precedence. A single line is the one-line case of this rule.

Wrapped-URI repair (runs before the per-line split). Textareas and mail clients hard-wrap long URIs, so a single URI arriving with embedded line breaks is one URI, not a batch. Repair applies only when ALL of: the trimmed input classifies as `otpauth` or `migration` by prefix; it contains at least one line break; the substring `otpauth` occurs exactly once case-insensitively; and the first non-empty line ALONE fails to parse as that kind (i.e. it is a true fragment — a complete first line means the input is a batch and per-line semantics stand). Then strip ALL whitespace from the whole input and parse the result as that single URI. On success the repaired URI is the entire result; on failure, fall back to the per-line rule unchanged.

Base32 setup-key guardrail (rule 4). Prevents prose (e.g. `hello world`) from being read as a key. After stripping ASCII spaces and `-`, the input qualifies as a setup key only if it is a single token matching `^[A-Za-z2-7]+$` case-insensitively, length >= 16 chars (>= 10 secret bytes), and it decodes cleanly under the base32 rules above (§ base32). Otherwise it is not a setup key and falls through to `invalid`.

Partial-failure semantics. Batch inputs (multiline, multi-file, multi-QR) import every item that parses. Each failure is recorded per item (source, line/file index, reason) and never aborts the batch.

### JSON export ladder (rule 3a)
Deterministic, first match wins. Each app's ENCRYPTED probe precedes its plaintext probe, so an encrypted file is never half-parsed.

Leading `{` — probe top-level keys in this exact order:

```
 1. `db`                                   -> Aegis        (db is a string -> encrypted, reject)
 2. `servicesEncrypted` non-empty string   -> 2FAS         encrypted, reject
 3. `services`                             -> 2FAS
 4. `encryptedData` AND `encryptionNonce`  -> Ente Auth    encrypted, reject
 5. `encrypted` == true                    -> Bitwarden    encrypted, reject
 6. `items` is an array                    -> Bitwarden; `folders` or `collections` also
                                              present -> source "Bitwarden", else
                                              "Bitwarden Authenticator"
 7. `salt` AND `content` AND no `entries`  -> Proton Authenticator encrypted, reject
 8. `entries` is an array                  -> Proton Authenticator
 9. `tokens` AND `tokenOrder`              -> FreeOTP+
10. `Authenticators`                       -> Stratum
11. `accounts` is an array whose first element has `vaults` -> 1Password (1PUX export.data)
12. otherwise                              -> not a recognized export
```

Leading `[` — probe the FIRST element's keys in this order:

```
 1. `kind`                                 -> Raivo
 2. `type` AND `label`                     -> andOTP
 3. otherwise                              -> not a recognized export
```

An empty array is Raivo. A Bitwarden Authenticator export and a Bitwarden password-manager export whose logins carry no username or password serialize to the same shape; a misclassification changes only the reported source name, never the accounts, because one walker parses both.

### CSV export ladder (rule 3b)
Registered headers (exact bytes, case-sensitive, after BOM and trailing-`\r` strip):

```
Title,URL,Username,Password,Notes,OTPAuth                          -> Apple Passwords
Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes   -> 1Password
```

Rows are read with RFC 4180 quoting. For each row the OTP column is read with the shared OTP-value rule (below) using fallbacks issuer = `Title`, account = `Username`. A row whose OTP column is empty or whitespace is SKIPPED SILENTLY: it is a password entry with no second factor, not a failure. Only a non-empty OTP value that fails to parse is recorded as a per-item error.

Apple publishes no schema for its CSV; the header comes from real exports. If Apple changes it, detection stops matching and the file falls through to the per-line rule rather than mis-parsing the columns.

### Shared rules: OTP value, empty exports
Used by every format that stores one opaque string per item (Bitwarden Authenticator, Bitwarden, Proton Authenticator, Apple Passwords CSV, 1Password CSV, 1PUX).

Given a value V and fallbacks (issuerFallback, accountFallback):

```
V empty or whitespace       -> no account; skip silently.
V starts `otpauth://` (ci)  -> otpauth parse (§ otpauth:// URI). Unknown query params are
                               ignored, which is what makes Ente's `codeDisplay=` a no-op.
V starts `steam://` (ci)    -> Steam account. Secret = base32 of everything after
                               `steam://` (strip any trailing `/`). issuer = "Steam";
                               account = accountFallback when non-empty, else
                               issuerFallback; algorithm SHA1, digits 5, period 30.
otherwise                   -> bare secret. base32-decode V (no length guardrail: the
                               field is declared to be an OTP field). TOTP, SHA1, 6 digits,
                               period 30, issuer = issuerFallback, account = accountFallback.
                               A decode failure is a per-item error.
```

An authenticator-only shape carries its label in the item name and has no username field, which is why the Steam account falls back to the issuer rather than staying empty.

Empty recognized export. A file that matches an export ladder entry, parses cleanly, and yields zero accounts is NOT a success: silent-skip makes a password-manager export with no 2FA entries indistinguishable from "nothing was passed". Both cores MUST return recognized-but-failed (Go: `ok=true` with an error; Swift: `throw ImporterError.malformed`) with:

```
<source> export has no one-time-password entries; only items with a 2FA code are imported
```

## Supported image formats
The app decodes images via ImageIO: PNG, JPEG, HEIC, WebP, TIFF, GIF, BMP. The CLI decodes via Go `x/image`: PNG, JPEG, WebP, TIFF, BMP. HEIC is app-only (no cgo in the security-audited Go module). Multiple QR codes in one image are all decoded; each decoded payload is classified via the text precedence above.

Input limits (both cores MUST enforce them before decoding, so a small file cannot demand unbounded memory):
- An image is rejected when its declared width times height exceeds 40,000,000 pixels, or its file is larger than 32 MiB. The dimensions are read from the header (`image.DecodeConfig`, `CGImageSource` properties) before any pixel buffer is allocated.
- A text, JSON, CSV or archive input larger than 64 MiB is rejected. The same cap applies to `export.data` inside a 1PUX archive.
- One input yields at most 100000 accounts (Go `account.MaxPerInput`, Swift `Account.maxPerInput`). An input is one text, file or stdin, or one image with all its QR codes. Every path that yields accounts counts them as it goes: an export entry, a CSV row, a link or setup-key line, an `otp_parameters` entry of a migration payload, a QR code's payload. The parse fails at the first account past the cap with `input has more than 100000 accounts`, and nothing from that input is imported: its report is that one error, at the line of that account (line 1 for a whole-blob export, the first line of a wrapped link). An export or a migration payload is checked in full first (JSON syntax and types, CSV records, protobuf wire), then read entry by entry: an error from the check comes first wherever it is, and an entry error comes first when its entry precedes that account.
- Parsing an input within these limits holds memory in proportion to its size plus what the two caps bound, never in proportion to its number of lines or entries. In proportion to the input: the input, its decoded bytes (a migration payload, a 1PUX `export.data`, the JSON being read) and one export entry or line at a time. Bounded by the caps: the accounts (at most 100000, each no larger than its own entry or line, with a group, folder, collection, category or vault name stored once and shared by its accounts) and the kept errors (at most 100, each no larger than its own line). An export's arrays are checked in full and then decoded one element at a time; the accounts, the first error in input order and the accepted inputs are the same as decoding the whole document at once.
- Parsing a text, JSON, CSV or archive input within these limits takes time in proportion to its size (an archive's plus its `export.data`), never in proportion to its size times its number of lines, entries or references. Each line, entry or group reference costs time in proportion to its own bytes. A value shared between entries is computed once per input and then referred to: a group, folder, collection, category or vault name is cleaned and hashed once, a group id resolves to its name through a map in time proportional to the id, an account's groups are deduplicated by the name's place in the input's name table, and a 1PUX item's title, username, note, tags and favorite index are read once for all its one-time-password fields.
- A parse keeps the first 100 per-item errors in input order and counts the rest (Go `detect.MaxItemErrors`, Swift `InputDetect.maxItemErrors`). Each kept error is the same item, line and text as without the cap. A report lists the kept errors, then one line with the count of the rest; a report over several inputs keeps the first 100 problems of the whole run.

## Detection test table
Canonical classification cases. Both suites port these; `kind` is one of `migration | otpauth | export-json | export-csv | export-binary | setup-key | invalid`.

| input | kind | notable |
|---|---|---|
| `ZB573K4APD63E6RLD3WAHI3QFZ35RLEP` | setup-key | 32 chars; SHA1/6/30 defaults; empty issuer+account |
| `zb573k4a pd63e6rl d3wahi3q fz35rlep` | setup-key | spaces stripped; same key as above |
| `zb573k4a-pd63e6rl-d3wahi3q-fz35rlep` | setup-key | dashes stripped; same key |
| `\tZB573K4APD63E6RLD3WAHI3QFZ35RLEP\n` (escapes are real control characters) | setup-key | leading/trailing whitespace is trimmed before every rule |
| `GEZDGNBV` | invalid | 8 chars < 16 min |
| `hello world` | invalid | two tokens; not `^[A-Za-z2-7]+$` |
| `otpauth://totp/Example:alice@google.com?secret=JBSWY3DPEHPK3PXP&issuer=Example` | otpauth | TOTP; secret base32 |
| `otpauth://hotp/Bank:ops?secret=JBSWY3DPEHPK3PXP&counter=5&digits=8` | otpauth | HOTP; counter=5 |
| `otpauth://steam/Steam:me?secret=ONSWG4TFOQ&digits=5` | otpauth | steam; digits=5 |
| `otpauth-migration://offline?data=CjEKCkhlbGxvId6tvu8SGEV4YW1wbGU6YWxpY2VAZ29vZ2xlLmNvbRoHRXhhbXBsZSABKAEwAhABGAEgACjr4JKkBg%3D%3D` | migration | 1 account (Example:alice) |
| `[{ "issuer": "GitHub", "account": "john@example.com", "secret": "JBSWY3DPEHPK3PXP", "algorithm": "SHA1", "digits": "6", "kind": "TOTP", "timer": "30", "counter": "0" }]` | export-json | Raivo (`[` lead) |
| `{ "schemaVersion": 4, "services": [{ "name": "GitHub", "secret": "JBSWY3DPEHPK3PXP", "otp": { "tokenType": "TOTP" } }] }` | export-json | 2FAS (`services` key) |
| `{ "version": 1, "db": { "version": 3, "entries": [] } }` | export-json | Aegis (`db` key) |
| `otpauth://totp/A?secret=JBSWY3DPEHPK3PXP`<br>`hello world`<br>`ZB573K4APD63E6RLD3WAHI3QFZ35RLEP` | otpauth, invalid, setup-key | per-line: line1 otpauth, line2 invalid, line3 setup-key |
| `otpauth://totp/Demo:reviewer@example.com?`<br>`secret=JBSWY3DPEHPK3PXP&issuer=Demo` | otpauth | wrapped-URI repair: whitespace stripped, parses as one account |
| `otpauth://totp/A?`<br>`hello world` | otpauth + invalid | repair join fails (`hello world` is not query), falls back per-line: both lines error |
| `otpauth://totp/A?secret=JBSWY3DPEHPK3PXP`<br>`ZB573K4APD63E6RLD3WAHI3QFZ35RLEP` | otpauth, setup-key | no repair: first line parses alone, so per-line batch (2 accounts) |
| `` (empty) | invalid | no non-whitespace |
| `   \t  ` (whitespace only) | invalid | no non-whitespace |
| `SGVsbG8gd29ybGQhISE=` | invalid | base64 not base32 (`=` mid/tail, non-`A-Z2-7`) |
| `[{ "secret": "JBSWY3DPEHPK3PXP", "issuer": "GitHub", "label": "john@example.com", "digits": 6, "type": "TOTP", "algorithm": "SHA1", "thumbnail": "Default", "last_used": 0, "used_frequency": 0, "period": 30, "tags": [] }]` | export-json | andOTP (`[` lead, first element has `type`+`label`, no `kind`) |
| `{ "tokens": [], "tokenOrder": [] }` | export-json | FreeOTP+ (`tokens`+`tokenOrder`) |
| `{ "Authenticators": [], "Categories": [], "AuthenticatorCategories": [], "CustomIcons": [] }` | export-json | Stratum (PascalCase `Authenticators`) |
| `{ "encrypted": false, "items": [] }` | export-json | Bitwarden Authenticator (no `folders`/`collections`) |
| `{ "encrypted": false, "folders": [], "items": [] }` | export-json | Bitwarden (`folders` or `collections` present) |
| `{ "encrypted": true, "passwordProtected": true, "salt": "...", "data": "..." }` | export-json | Bitwarden encrypted -> rejected naming Bitwarden |
| `{ "version": 1, "entries": [] }` | export-json | Proton Authenticator |
| `{ "version": 1, "salt": "...", "content": "..." }` | export-json | Proton encrypted -> rejected naming Proton Authenticator |
| `{ "version": 1, "kdfParams": {...}, "encryptedData": "...", "encryptionNonce": "..." }` | export-json | Ente Auth encrypted -> rejected naming Ente Auth |
| `{ "accounts": [ { "vaults": [] } ] }` | export-json | 1PUX `export.data` |
| `Title,URL,Username,Password,Notes,OTPAuth`<br>`Example,https://e.com,alice@example.com,hunter2,,otpauth://totp/Example:alice@example.com?secret=JBSWY3DPEHPK3PXP` | export-csv | Apple Passwords header; 1 account |
| `Title,Url,Username,Password,OTPAuth,Favorite,Archived,Tags,Notes` (header only) | export-csv | 1Password header; no rows, so the empty-export rule applies |
| `Title,URL,Username,Password,Notes` | invalid | not a registered header; falls through to per-line, every line invalid |
| bytes `PK\x03\x04...` containing `export.data` | export-binary | 1PUX; the CLI parses it, the app reports that the archive must be unzipped first |
| bytes `AUTHENTICATORPRO...` | export-binary | Stratum encrypted -> rejected naming Stratum |
| `otpauth://totp/Example:alice@example.com?algorithm=SHA1&digits=6&issuer=Example&period=30&secret=JBSWY3DPEHPK3PXP`<br>`otpauth://steam/Steam:gabe?...`<br>`otpauth://hotp/Bank:ops?...&codeDisplay=%7B...%7D` | otpauth x3 | Ente Auth plain-text export: ordinary per-line otpauth; `codeDisplay` ignored as an unknown param |

## Export formats
The CLI writes other apps' import formats. The CLI and the app write identical bytes for each format, except the QR image encoding of otpauth-migration, whose payload URI is identical. These are third-party files: the canonical-JSON rules in `vault-format.md` do NOT apply, JSON is indented two spaces with a trailing newline, and account order is vault order.

- **otpauth-migration** — payload per § otpauth-migration://. Eligible accounts only: type `totp` or `hotp`, algorithm SHA1/SHA256/SHA512, digits 6 or 8, and period 30 for `totp`. Steam accounts, 7-digit accounts and non-30s periods have no representation in `OtpParameters` and are reported as skipped, never downgraded. An account that passes those checks with an empty secret is skipped with kind `empty_secret`. `OtpParameters` fields are emitted in ascending field number: `secret` raw bytes always; `name` as `issuer:account` when the issuer is non-empty, else the account alone, omitted when both are empty; `issuer` omitted when empty; `algorithm`, `digits` and `type` always; `counter` only for hotp. The payload carries every `otp_parameters` submessage first, then `version = 1`, `batch_size`, `batch_index` (0-based) and `batch_id`, one signed int32 shared by every batch of a single export. Batches hold at most 10 accounts and at most 800 payload bytes, filled greedily in vault order. The URI is `otpauth-migration://offline?data=` + percent-encoded standard base64.
- **Aegis** — `version 1`, `header {"slots":null,"params":null}`, `db.version 3`; entries carry `type`/`uuid`/`name`/`issuer`/`note`/`favorite`/`icon`/`info`/`groups`; `info.secret` unpadded base32; `info.period` for totp and steam only; `info.counter` for hotp only. `db.groups` follows `db.entries`: one `{uuid,name}` per folder, `[]` with none; an entry's `groups` is `[<its folder's uuid>]`, or `[]` with no folder.
- **2FAS** — `schemaVersion 4`, `services[].{name,secret,updatedAt,otp{link,label,account,issuer,digits,period,algorithm,tokenType,counter,source},order{position},groupId}`, then `groups[].{id,name,isExpanded,updatedAt}`: one group per folder, `[]` with none, `isExpanded` always `true`, `updatedAt` the latest `updated_at` of its accounts in milliseconds. A service's `groupId` is its folder's id. Optional keys are emitted with an explicit `null`.
- **Bitwarden Authenticator** — `{encrypted:false, folders:[{id,name}], items:[{id,name,folderId,organizationId,collectionIds,notes,type:1,favorite,login:{totp}}]}`; `totp` is always a full `otpauth://` URI (`otpauth://steam/...` for Steam). `folders` holds one entry per folder and is left out when no account has one; an item's `folderId` is its folder's id, else `null`.
- **Proton Authenticator** — `{version:1, entries:[{id, content:{uri, entry_type, name}, note}]}`; `note` is the account note or `null`; `entry_type` is `"Totp"` or `"Steam"`; Steam entries emit `steam://<base32 secret>`.
- **andOTP** — top-level array; `period` for TOTP and STEAM only, `counter` for HOTP only; `tags` the account's tags, `[]` with none; `thumbnail: "Default"`, `last_used: 0`, `used_frequency: 0`.
- **Apple Passwords CSV** — header `Title,URL,Username,Password,Notes,OTPAuth`, one row per account; `Title` = issuer, `Username` = account, `URL`/`Password` empty, `Notes` = the account note, `OTPAuth` = the emitted otpauth URI. A spreadsheet runs a cell that starts with `=`, `+`, `-` or `@` as a formula, so an account whose title or username starts with one is left out, a note that starts with one is left out of its row, and each is reported.

Notes: Aegis `note`, Bitwarden `notes` (`null` when empty), Proton `note` and Apple `Notes` carry the account note; the other formats have no field for it. Trashed accounts are left out of every format here; the encrypted vault copy (`export --file`) is a vault and keeps its Trash.

Unknown types: an account whose `type` this version does not recognize (§ otpauth:// URI) is left out of every format here and of every otpauth URI, QR code and transfer code, and reported as skipped with kind `unknown_type` and reason `unknown type "<type>"; update Tessera to export it` (the type quoted as in the error). The format renders the other accounts as if it were absent, its folder included. A format's own skips come first, then the `unknown_type` skips in vault order. When every account is left out, the format renders no file and no transfer code. The encrypted vault copy (`export --file`) and automatic backups carry the account unchanged.

The CLI reports these in text only. `tess export` in every mode except `--file` (`--secret` included, since a bare base32 key imports as TOTP) prints `Skipped <label>: <reason>` on stderr for each one, after its output, and fails with `nothing to export: every account was left out` when none is left. A command that names one such account (`tess export <query>`, `tess show <query> --secret`, `--uri` or `--qr`) fails with the error under § otpauth:// URI and prints nothing else. No JSON output carries the reason: `tess export` has no `--json`, and the rows of `tess list --json` and `tess show --json` keep the account with its stored `type`.

Ids and uuids (Aegis `uuid`, Bitwarden `id`, Proton `id`) are the first 16 bytes of SHA-256(`tessera-export-id:` + account id) as lowercase hex, dashed 8-4-4-4-12, with no UUID version or variant bits set, so re-exporting an unchanged vault is byte-identical. Group and folder ids (Aegis group `uuid`, 2FAS group `id` and `groupId`, Bitwarden folder `id` and `folderId`) are derived the same way from SHA-256(`tessera-export-folder:` + folder name), so every account in a folder names one group. Groups and folders are listed in order of first appearance in vault order, and a folder name is written as stored. Tags have a field in andOTP only, and folders in Aegis, 2FAS and Bitwarden only.
