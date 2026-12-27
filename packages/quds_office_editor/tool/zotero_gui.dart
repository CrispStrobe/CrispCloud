// Single entry point for the offline, low-memory Flutter tester.
import 'package:flutter_test/flutter_test.dart';

import '../test/word_zotero_dialog_test.dart' as dialog;
import '../test/word_zotero_format_test.dart' as format;
import '../test/word_zotero_transfer_test.dart' as transfer;

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  transfer.main();
  format.main();
  dialog.main();
}
