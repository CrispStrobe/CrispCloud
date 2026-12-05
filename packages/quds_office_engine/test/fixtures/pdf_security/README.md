These synthetic fixtures were generated locally with qpdf 12.3.2 and verified
by `qpdf --check` with their test passwords. The security fixtures use
`source.pdf` except for the two-page printing geometry case. To reproduce the
passwordless Revision 6 fixture from `source.pdf`, run

```sh
qpdf --encrypt '' 'owner password' 256 --print=low --modify=none \
  --extract=n --cleartext-metadata -- source.pdf r6-empty.pdf
```

All credentials are fixture values.

| File | User | Owner | Additional qpdf options |
| --- | --- | --- | --- |
| r2.pdf | legacy | legacy owner | 40-bit, allow weak crypto, printing allowed |
| r3.pdf | legacy | legacy owner | 128-bit RC4, allow weak crypto, low-resolution printing |
| r4.pdf | legacy | legacy owner | 128-bit AES, low-resolution printing |
| r5.pdf | user password | legacy owner | 256-bit, force R5 |
| r6-empty.pdf | empty | owner password | low-resolution printing, no edits or copying, clear XMP |
| r6-low-geometry.pdf | empty | owner password | two synthetic pages with offset crops, rotation and `/UserUnit`; low-resolution printing, no edits or copying |
| r6-unicode.pdf | Rätsel-北 | ägare-京都 | printing and editing disabled |
| r6-normalized.pdf | pass café IX | second owner | full-resolution printing |
| r6-literal.pdf | e + U+0301 followed by 124 lowercase x characters | literal owner | used to verify literal UTF‑8 and the 127-byte boundary |

`signed-current.pdf` is a synthetic PDF signed with an independently generated
RSA/SHA-256 detached CMS signature from OpenSSL. Its self-signed certificate is
intentionally absent from the host trust store. The native test checks the
signature and rejects changes to both the covered bytes and the signature.

`signed-incremental.pdf` preserves those signed bytes verbatim. It appends
two cross-reference-linked updates that change page paint and document
metadata. The native regression checks the signed revision and rejects a
payload extended with the later bytes.

`signed-twice.pdf` appends an ECDSA CMS signature to that file. Its first
signature covers the original revision and its second signature covers
the complete fixture.

`certified-current.pdf` uses OpenSSL RSA/SHA-256 CMS and declares DocMDP
level 2 plus a FieldMDP lock on `account`. Its certificate is synthetic
and intentionally absent from the host trust store. `certified-incremental.pdf`
adds later page content and edits to `account` and the unlocked `note`.
The later catalog omits the certification pointer. Inspection still
recovers the signed policy and limits cryptographic verification to the
signed prefix.
