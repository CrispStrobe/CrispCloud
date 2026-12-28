import 'dart:convert';

import 'package:http/http.dart' as http;

/// Only fixture-authored messages may appear in remote test diagnostics.
class FixtureFailure implements Exception {
  const FixtureFailure(this.message);
  final String message;

  @override
  String toString() => message;
}

/// Catch empty runs, incomplete primary or secondary accounts, and malformed
/// endpoints before any provider can create a fixture.
void checkRemoteAccounts(
  Iterable<(List<String>, List<String>)> providers,
  String Function(String) value,
) {
  var configured = false;
  for (final (primary, secondary) in providers) {
    bool check(List<String> fields) {
      final missing = fields.where((field) => value(field).isEmpty).toList();
      if (missing.length == fields.length) return false;
      if (missing.isNotEmpty) {
        throw FixtureFailure(
          'Missing ${missing.map((field) => "CC_ACCEPTANCE_$field").join(", ")}.',
        );
      }
      for (final key in fields.where((field) => field.endsWith('_URL'))) {
        fixtureEndpoint(value(key), loopback: false);
      }
      return true;
    }

    final active = check(primary);
    if (check(secondary) && !active) {
      throw const FixtureFailure('A second account needs a primary account.');
    }
    configured |= active;
  }
  if (!configured) {
    throw const FixtureFailure('Configure at least one remote test account.');
  }
}

String fixtureEndpoint(String value, {required bool loopback}) {
  final uri = Uri.tryParse(value);
  if (uri == null ||
      uri.host.isEmpty ||
      uri.userInfo.isNotEmpty ||
      uri.hasQuery ||
      uri.hasFragment) {
    throw const FixtureFailure(
      'Use an endpoint URL without credentials, query, or fragment.',
    );
  }
  if (loopback) {
    if (uri.scheme != 'http' ||
        uri.host != '127.0.0.1' ||
        !uri.hasPort ||
        uri.path.isNotEmpty) {
      throw const FixtureFailure('Use the separate loopback fixture runner.');
    }
  } else if (uri.scheme != 'https') {
    throw const FixtureFailure('Hosted acceptance endpoints require HTTPS.');
  }
  return uri.toString();
}

Future<void> verifyDriveTestAccount(
  http.Client client,
  String? token,
  String email,
) async {
  if (token == null || token.isEmpty) {
    throw const FixtureFailure('Missing Google Drive access token.');
  }
  final request =
      http.Request(
          'GET',
          Uri.https('www.googleapis.com', '/drive/v3/about', {
            'fields': 'user(emailAddress)',
          }),
        )
        ..headers['Authorization'] = 'Bearer $token'
        ..followRedirects = false;
  final response = await client
      .send(request)
      .then(http.Response.fromStream)
      .timeout(const Duration(seconds: 30));
  if (response.statusCode != 200) {
    throw const FixtureFailure(
      'Google Drive could not verify the refresh token account.',
    );
  }
  final about = jsonDecode(response.body) as Map<String, dynamic>;
  final actual = (about['user'] as Map<String, dynamic>?)?['emailAddress'];
  if (actual is! String || actual.toLowerCase() != email.toLowerCase()) {
    throw const FixtureFailure(
      'Google Drive refresh token belongs to a different account.',
    );
  }
}

/// Reject a partially configured suite before any provider starts a write.
void checkEnhancementAccounts(String Function(String) read) {
  String value(String key) => read(key).trim();
  const accounts = {
    'S3': ['URL', 'BUCKET', 'KEY', 'SECRET'],
    'GDRIVE': ['CLIENT_ID', 'REFRESH_TOKEN', 'EMAIL'],
    'ONEDRIVE': ['CLIENT_ID', 'REFRESH_TOKEN', 'EMAIL'],
    'DROPBOX': ['APP_KEY', 'REFRESH_TOKEN', 'ACCOUNT_ID'],
  };
  checkRemoteAccounts(
    accounts.entries.map(
      (entry) =>
          ([for (final key in entry.value) '${entry.key}_$key'], <String>[]),
    ),
    value,
  );
  if (value('GDRIVE_SHARED_ROOT_FILE_ID').isNotEmpty &&
      value('GDRIVE_SHARED_DRIVE_ID').isEmpty) {
    throw const FixtureFailure(
      'A shared root file needs a designated Google Drive.',
    );
  }
  if (value('DROPBOX_APP_KEY').isNotEmpty) {
    if (value('DROPBOX_DISPOSABLE') != '1') {
      throw const FixtureFailure(
        'Confirm a disposable Dropbox account with CC_ACCEPTANCE_DROPBOX_DISPOSABLE=1.',
      );
    }
    if (value('DROPBOX_SHARED_FOLDER_ID').isEmpty &&
        (value('DROPBOX_HASH_FILE').isEmpty ||
            value('DROPBOX_MOUNT_FIXTURE') == '1')) {
      throw const FixtureFailure(
        'Provide a Dropbox hash file or shared folder. Mount testing requires the folder ID.',
      );
    }
  }
}

Future<void> verifyOneDriveTestAccount(
  http.Client client,
  String? token,
  String email,
) async {
  if (token == null || token.isEmpty) {
    throw const FixtureFailure('Missing OneDrive access token.');
  }
  final request =
      http.Request(
          'GET',
          Uri.https('graph.microsoft.com', '/v1.0/me', {
            r'$select': 'mail,userPrincipalName',
          }),
        )
        ..followRedirects = false
        ..headers['Authorization'] = 'Bearer $token';
  final response = await client
      .send(request)
      .then(http.Response.fromStream)
      .timeout(const Duration(seconds: 30));
  if (response.statusCode != 200) {
    throw const FixtureFailure('Graph account verification failed.');
  }
  final identity = jsonDecode(response.body) as Map<String, dynamic>;
  if (!['mail', 'userPrincipalName'].any((key) {
    final actual = identity[key];
    return actual is String && actual.toLowerCase() == email.toLowerCase();
  })) {
    throw const FixtureFailure(
      'OneDrive refresh token belongs to a different account.',
    );
  }
}
