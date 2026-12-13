# Rust cloud provider sources

The Rust bridge pins `crisp-internxt` directly to CrispStrobe/crisp-cloud-rs
commit `c9feb6d22722bb0796987e07c705893ef0e514af`. The bridge uses the
library build with SOCKS enabled. The upstream crate owns the authenticated
proxy, rustls, and one-shot trash, restore, and purge policies. Cargo.toml and
Cargo.lock in `../rust_cloud` record the exact revision.

`crisp_filen` (package `crisp-filen`) remains vendored from CrispSorter
commit `45c748d4`. Its command-line build uses the optional `cli` feature,
and an empty Cargo workspace keeps the crate standalone.

Both clients are MPL-2.0. Their notices and exact corresponding source
locations are recorded in `../NOTICES`. When changing a pin, refresh and
verify the license inventory with `python3 tool/check_rust_licenses.py
--bridge cloud` from the storage package.
