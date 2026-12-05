# Document printing

File → Print and Cmd/Ctrl+P print the current visible document. The command
is disabled while loading, saving or capturing, behind another modal, and
while a print request is already active. Print commits pending inline fields
but does not save the source or mark it clean. Errors return control to the
document; the user can retry.

Every viewer and editor publishes the same guarded print action, a Print
button in its own toolbar, and File → Print in the desktop menu: PDF, Office
documents, text/code, images, EPUB, internal F3 previews, image galleries,
diffs, hex/binary editors, the log viewer, archive workspaces, media editors
and KeePass databases. The macOS PDF window toolbar also carries Print beside
Save and Export.

Supported F3 modes: PDF, supported Office documents, text/code/XML, CSV,
images, Markdown, HTML, saved email, hex/ASCII/binary dumps, LRC lyrics,
media metadata, font specimens, archive member lists and 3D preview summaries.
Unsupported modes do not offer an image/screenshot fallback. CSV prints as a
table with literal cell values. Images preserve aspect ratio. Text uses the
bundled monospace font. Hex dumps are bounded to the first 1 MiB and state the
original size when truncation occurs.

KeePass printing lists entry titles, usernames and groups only. Passwords are
never included in printed output. Archive workspaces print the current member
listing; the log viewer prints the currently filtered rows.

Markdown, HTML and EPUB print a reflowed **text layout**, labelled explicitly
in the job title. This is not a browser or publisher layout: CSS, scripts and
remote resources are not executed or fetched; images are labelled placeholders.
Animated images print their first frame. Large inputs have explicit limits;
printing does not silently truncate a streamed file to its cached viewport.

The Apache-2.0 `dart_pdf_printing` plugin is pinned to 0.11.0, compatible with
the maintained PDF 14.0.0 packages. It uses system print facilities on native
targets and browser PDF printing on web, without introducing another PDF
engine. Sandboxed macOS builds include the printing entitlement. The preview
is cancellable; tests never submit a physical print job.

## Checks

`test/document_printing_test.dart` independently reopens generated PDFs.
`test/widget/document_print_scope_test.dart` checks menus, shortcuts, duplicate
requests, printer failure/retry and covered/disposed routes.
`integration_test/image_text_lifecycle_test.dart` checks native plugin
registration with an invalid request that cannot create a print job.
