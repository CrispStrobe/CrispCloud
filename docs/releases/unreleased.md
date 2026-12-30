# CrispCloud development notes

See the [1.3.15 candidate notes](1.3.15.md).

## Local drives and image conversion

- Refresh and Refresh All rescan drives in the Local menu. On macOS, a
  disconnected volume offers Retry and Open Local Folder. Picking a different
  location in the access dialog opens it in the pane.
- Select images in the file list and choose **Convert / resize copies**.
  Desktop users can save numbered JPEG or PNG copies directly into a folder.
  ZIP export remains available. Resizing is now optional and off by default.
- HEIC and HEIF conversion uses the Apple or Windows system codecs. Windows
  may need the HEIF and HEVC extensions. The export saves one still image per
  file and strips EXIF, IPTC and XMP. Completed folder copies survive cancellation.
- **Convert to folder…** now accepts selections larger than 100 images.
  On macOS and Windows, HEIC, HEIF, JPEG and PNG exports support 64 MP,
  64 MiB input and 256 MiB output per file. These limits also cover
  rotation, flips, enlargement, brightness, contrast and saturation. Other
  folder conversions support 40 MP, 64 MiB input and 160 MiB output.
- **Reset edits** restores the original size, orientation and colors without
  changing your chosen format or JPEG quality. Cancelling during a read skips
  the pending native conversion.
- Desktop **Save ZIP…** uses the same limits as folder export and streams
  photos into a ZIP64 archive. Choose a folder to save `crispcloud-images.zip`.
  Existing names receive a number. The archive appears after writing finishes.
  Cancel to discard it. Mobile, web and contact sheet limits are unchanged.
- Batch photo export can preview the first selected image and give its
  output dimensions. Use a built-in JPEG preset or save a named preset.

## CLI cloud drives and editor tabs

- The CLI supports Google Drive and OneDrive browser login with a registered
  desktop OAuth client. The setup guide covers client registration and CLI
  token storage.
- Text and hex editor tabs let you return to the file manager and open another
  file while keeping previous edits available. Each tab saves to the account
  and path captured when it opened.
