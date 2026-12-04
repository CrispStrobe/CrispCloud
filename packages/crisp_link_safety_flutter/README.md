# Crisp link safety for Flutter

Both CrispCloud and CrispOffice use this package. Call
`await LinkSafetyGuard.approve(context, href, displayedText: label)` at the
point where an untrusted web link would launch. Only launch the returned URI
when it is non-null. Pass the original href before any lossy transformation.
The API supports English, German and Arabic and accepts a host language override.

Embed `LinkSafetyDownloadsPanel()` in the application's Downloads screen.
Call `LinkSafetyController.instance.start()` after initializing bindings.
Use `pause()` when leaving the foreground and `resume()` when returning.
Installation is per app and opt-in. Loading saved settings or checking a link
only reads local state. The updater knows only the fixed catalog endpoints.

| Data | Matching | Update while app is active | Maximum age for a warning |
| --- | --- | --- | --- |
| Bundled PhishDestroy starter (up to 128 recently DNS-active primary domains) | Exact host | Ships with releases | 7 days after the pinned source timestamp |
| PhishDestroy primary DNS-active download | Exact host | Daily | 7 days after last successful fetch or HTTP revalidation |
| CERT Polska active-domain text download | Listed host and its subdomains | Every 5 minutes | 24 hours after last successful fetch or HTTP revalidation |

The built-in rules continue after lists expire. Small starter data cannot cover
most threats. Full snapshots replace their predecessors so removed entries drop
out. Installing the full primary list supersedes the starter. Removing the full
list returns to the minimal profile. Opting out of warnings pauses scheduled
refresh, and the parser still restricts this API to unambiguous web links.

Native platforms stage validated data beside the destination and rename it
into place. Web stores one entry per feed in browser Cache Storage (secure
context). Web offers PhishDestroy. The direct CERT Polska endpoint did not
provide a cross-origin response header during integration, so the catalog
offers it on native platforms only. Web applications on the same origin
should deploy under distinct application base paths.

Updates use HTTPS and upstream fixed URLs. Downloads require a successful,
size-limited response, UTF-8 and a valid source-specific format. A rejected
replacement leaves the previous snapshot intact. On native platforms ETags
enable conditional requests. A successful fetch records local verification
time, not a claim about when any particular domain was first found malicious.
An expired snapshot is retained for update/removal but does not trigger
warnings. The API does not resolve shortened links or follow redirects from
messages. Offline or service errors can leave coverage limited to the built-in rules.

The pure Dart checker, portable JSON schema, executable usage and reproducible
starter generator are in [crisp_link_safety](../crisp_link_safety).
Code is MIT. The primary PhishDestroy data is CC0. CERT Polska permits
commercial use under its own policy. Attribution identifies sources only.
See [PhishDestroy](https://phishdestroy.io/dataset) and
[CERT Polska](https://cert.pl/en/warning-list/).
