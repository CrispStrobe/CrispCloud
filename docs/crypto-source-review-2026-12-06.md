# Crypto source review — 2026-12-06

This review re-binds the existing Apple export policy to the current source after
the PDF/content-routing and CrispOffice sync commits. It does **not** change the
recorded France, encryption-questionnaire, TestFlight-audience or territory
decisions. The reviewed crypto inventory (`docs/crypto-inventory.json`) is
byte-for-byte unchanged.

## Source bindings

- CrispCloud: `db38cece` plus the TestFlight build `1.3.9+57` bump
- CrispOffice source pin: `c1417682ee75dbbc718ae2fd6f563beaff32bca0`
- Inventory SHA-256: `25aea175d7706f5fd1a747318d044168cb6c1a470661795ac317def88f1dbc4f`
- `pubspec.lock` SHA-256: `668e15ff4066331932a0dcb56e8a67b3cdc3a1d0edf4a30986506f15f6a56654`
- Reviewed-source bundle SHA-256: `6080092e5be25c19b92648ec727b3da8463e3c6490fadd6b0b036ed32d053c82`

## Reviewed changes

- `packages/quds_office_engine/lib/src/pdf/file/crypto/pdf_security.dart`
  accepts `/P` permission masks serialized as unsigned 32-bit values. It still
  validates the signed mask; no cipher, KDF, key length, provider or storage
  behavior changed.
- `pubspec.yaml` and `pubspec.lock` add the local `crisp_link_safety` and
  `crisp_link_safety_flutter` packages for preview link handling. No crypto
  package or provider was added, removed or version-bumped.
- The CrispOffice PDF and layout sync changes document parsing/rendering only.
  The reviewed crypto inventory and required-provider list remain unchanged.
- The new pure-Dart viewer/editor content detector does not process keys,
  passwords, encryption containers or cryptographic formats.

## Verification

```sh
python3 tool/crypto_release_evidence.py --check
python3 tool/apple_export_preflight.py --platform macos --check-artifact \
  --artifact /absolute/path/to/CrispCloud.pkg \
  --output build/export-compliance/macos-artifact.json
```

The exact signed `.pkg` still requires the separate live App Store Connect
preflight immediately before upload. This review authorizes only the refreshed
source fingerprints; it does not establish signing validity or upload approval.
