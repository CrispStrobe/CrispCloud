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
  On macOS and Windows, converting or downsizing HEIC, HEIF, JPEG and PNG
  photos supports 64 MP, 64 MiB input and 256 MiB output per file. Rotation,
  flips, color adjustments, enlargement and other folder conversions use the
  40 MP path with 64 MiB input and 160 MiB output. ZIP and contact sheet
  limits are unchanged.
