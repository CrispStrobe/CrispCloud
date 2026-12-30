/// Provider endpoints shared by GUI and CLI. No embedded app credentials.
enum DriveProvider {
  google,
  microsoft;

  static const googleAuthorizationUrl =
      'https://accounts.google.com/o/oauth2/v2/auth';
  static const googleTokenUrl = 'https://oauth2.googleapis.com/token';
  static const microsoftAuthorizationUrl =
      'https://login.microsoftonline.com/common/oauth2/v2.0/authorize';
  static const microsoftTokenUrl =
      'https://login.microsoftonline.com/common/oauth2/v2.0/token';

  String get authorizationUrl =>
      this == google ? googleAuthorizationUrl : microsoftAuthorizationUrl;
  String get tokenUrl => this == google ? googleTokenUrl : microsoftTokenUrl;
  String get scope => this == google
      ? 'https://www.googleapis.com/auth/drive'
      : 'Files.ReadWrite offline_access';
  String get configType => this == google ? 'gdrive' : 'onedrive';
}

/// Encode each component, retaining Graph's path delimiters.
String graphDrivePath(String path) {
  if (path == '/' || path.isEmpty) return '/me/drive/root';
  final clean = path.startsWith('/') ? path : '/$path';
  final encoded = clean.split('/').map(Uri.encodeComponent).join('/');
  return '/me/drive/root:$encoded:';
}

String escapeDriveQuery(String value) =>
    value.replaceAll(r'\', r'\\').replaceAll("'", r"\'");

/// Google Drive allows `/` and `\` inside item names, but CrispCloud addresses
/// items by path. Like rclone, names are shown with the full-width look-alikes
/// U+FF0F and U+FF3C, and mapped back whenever a name goes to Drive.
class GDriveNameCodec {
  const GDriveNameCodec._();

  static const _slash = '\uFF0F';
  static const _backslash = '\uFF3C';

  static String fromDrive(String name) =>
      name.replaceAll('/', _slash).replaceAll('\\', _backslash);

  static String toDrive(String name) =>
      name.replaceAll(_slash, '/').replaceAll(_backslash, '\\');
}
