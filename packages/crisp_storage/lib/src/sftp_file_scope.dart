import 'package:dartssh2/dartssh2.dart';

/// Own an already-open SFTP handle until [action] and its cleanup complete.
/// A failed CLOSE must not replace the error or stack from a failed transfer.
/// When the transfer succeeds, a failed CLOSE still makes the operation fail.
Future<T> withSftpFile<T>(
  SftpFile file,
  Future<T> Function(SftpFile) action,
) async {
  var succeeded = false;
  try {
    final result = await action(file);
    succeeded = true;
    return result;
  } finally {
    try {
      await file.close();
    } catch (_) {
      if (succeeded) rethrow;
    }
  }
}
