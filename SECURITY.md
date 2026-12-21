# Security policy

## Reporting a vulnerability

Report privately via [GitHub Security Advisories](../../security/advisories/new)
or email security@ibrahemid.com. Do not open a public issue for anything
exploitable.

You'll get an acknowledgment within 48 hours and a fix or a status update within
7 days. Credit in the release notes unless you prefer otherwise.

## Scope

- The `tess` CLI and Go core (`go/`)
- The macOS app and Swift core (`swift/`)
- The vault format and interop contract (`spec/`)

Out of scope: the website, and attacks requiring root or physical access to an
unlocked machine.

## Design notes for researchers

The threat model, with the controls and known limits, is in
[`docs/THREAT-MODEL.md`](docs/THREAT-MODEL.md).

- Vault: random 256-bit DEK, XChaCha20-Poly1305 payload, DEK wrapped per unlock
  method. CLI-created vaults carry an argon2id passphrase wrap; app-created
  vaults use the Secure Enclave or, on a Mac without one, an app key kept in
  the Keychain, and gain an argon2id wrap when you set a recovery passphrase in
  Settings. See `spec/vault-format.md`.
- Crypto: the Go core uses `golang.org/x/crypto`. The Swift side uses CryptoKit
  for ChaCha20-Poly1305 and the Secure Enclave key, its own HChaCha20 for the
  XChaCha20 subkey (`swift/Sources/TesseraCore/XChaCha.swift`), and the
  vendored PHC reference implementation of argon2 (`CArgon2`). Both
  implementations must stay byte-identical against `spec/testvectors.json`,
  which includes HChaCha20 and argon2id vectors.
- Secrets are stored as raw bytes inside the encrypted vault; base32 and
  otpauth appear only at import and export. Cleartext output (`tess export
  --uri`, `--secret`, `--qr` and `--format`; `tess show --secret`, `--uri` and
  `--qr`) happens only on request and is marked in the help text. In the app,
  every flow that takes secrets out asks for Touch ID or the login password
  first.
