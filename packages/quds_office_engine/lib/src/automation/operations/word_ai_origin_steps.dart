import '../../office/office_ai_origin.dart';
import '../../word/model/wml_document.dart';
import 'step_input.dart';

/// Attaches a declaration only to the exact current body and UTF-16 range.
/// Historical entries retain their original full-body bindings; a later edit
/// cannot silently move an earlier claim to identical text elsewhere.
void recordWordAiOrigin(WmlDocument document, StepInput input) {
  final entry = OfficeAiOriginEntry.fromJson(input.object('entry'));
  final body = document.aiOriginBodyText;
  if (!entry.matchesBody(body)) {
    throw ArgumentError(
      'AI-origin entry must match the current body and exact text range.',
    );
  }
  final previous = document.aiOrigin;
  final manifest = previous?.manifest;
  if (previous != null && manifest == null) {
    throw UnsupportedError(
      'Existing malformed or unsupported AI-origin data must be retained.',
    );
  }
  final updated = OfficeAiOriginManifest.create(
    bodyText: body,
    entries: <OfficeAiOriginEntry>[...?manifest?.entries, entry],
  );
  // Every check, including aggregate bounds and exact duplicate refusal,
  // completes before changing the model's immutable snapshot.
  document.aiOrigin = OfficeAiOriginData.fromManifest(updated);
}
