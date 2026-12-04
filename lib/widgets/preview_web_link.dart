import 'package:crisp_link_safety_flutter/crisp_link_safety_flutter.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/email_viewer_strings.dart';

/// Handles a renderer's link callback completely, including cancellation.
/// Returning true prevents an HTML renderer from trying another launcher.
Future<bool> openPreviewWebLink(
  BuildContext context,
  String? target, {
  String? displayedText,
}) async {
  if (target == null || !_webLink.hasMatch(target)) return true;
  try {
    final approved = await LinkSafetyGuard.approve(
      context,
      target,
      displayedText: displayedText,
    );
    if (approved == null || !context.mounted) return true;
    if (await launchUrl(approved, mode: LaunchMode.externalApplication)) {
      return true;
    }
  } catch (_) {
    // Include neither the URL nor platform exceptions in diagnostics.
  }
  if (context.mounted) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(EmailViewerStrings(context).text('openLinkError')),
      ),
    );
  }
  return true;
}

final _webLink = RegExp(r'^https?://', caseSensitive: false);

/// Mirrors the PDF viewer's existing external scheme policy while routing
/// web destinations through the same local review as mail links.
Future<bool> openPdfLink(BuildContext context, String target) async {
  final uri = Uri.tryParse(target);
  if (uri == null) return false;
  if (uri.isScheme('https') || uri.isScheme('http')) {
    return openPreviewWebLink(context, target);
  }
  if (!const {'mailto', 'tel', 'sms'}.contains(uri.scheme)) return false;
  try {
    return await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {
    return false;
  }
}

/// Keeps each HTML anchor's visible label with its own target, including when
/// several anchors share one target. Non-web schemes remain inert.
class PreviewHtmlWidgetFactory extends WidgetFactory {
  PreviewHtmlWidgetFactory([this.previewContext]);

  final BuildContext? previewContext;

  @override
  GestureRecognizer? buildGestureRecognizer(
    BuildTree tree, {
    GestureTapCallback? onTap,
  }) {
    final element = tree.element;
    final context = previewContext;
    if (context != null &&
        element.localName == 'a' &&
        element.attributes['href'] != null) {
      return super.buildGestureRecognizer(
        tree,
        onTap: () => openPreviewWebLink(
          context,
          element.attributes['href'],
          displayedText: element.text,
        ),
      );
    }
    return super.buildGestureRecognizer(tree, onTap: onTap);
  }
}
