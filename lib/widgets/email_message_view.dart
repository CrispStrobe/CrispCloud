import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:flutter_widget_from_html_core/flutter_widget_from_html_core.dart';

import '../l10n/email_viewer_strings.dart';
import '../services/email_message_service.dart';
import 'preview_web_link.dart';

/// A saved-message preview. Attachments open through the host's bounded viewer;
/// web links open only after a tap and remote resources stay disabled.
class EmailMessageView extends StatefulWidget {
  const EmailMessageView({
    super.key,
    required this.message,
    this.fontScale = 1,
    this.onOpenAttachment,
    this.scrollController,
  });

  final EmailMessageDocument message;
  final double fontScale;
  final ValueChanged<EmailAttachment>? onOpenAttachment;
  final ScrollController? scrollController;

  @override
  State<EmailMessageView> createState() => _EmailMessageViewState();
}

class _EmailMessageViewState extends State<EmailMessageView> {
  bool _formatted = true;
  List<({int start, int end, TapGestureRecognizer tap})>? _plainLinks;

  void _discardRecognizers() {
    if (_plainLinks case final links?) {
      for (final link in links) {
        link.tap.dispose();
      }
    }
    _plainLinks = null;
  }

  @override
  void didUpdateWidget(EmailMessageView oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (widget.message != oldWidget.message) _discardRecognizers();
  }

  @override
  void dispose() {
    _discardRecognizers();
    super.dispose();
  }

  Future<bool> _tapHtmlLink(String token) {
    const prefix = 'crisp-email-link:';
    if (token.startsWith(prefix)) {
      final index = int.tryParse(token.substring(prefix.length));
      final links = widget.message.webLinks;
      if (index != null && index >= 0 && index < links.length) {
        final link = links[index];
        return openPreviewWebLink(
          context,
          link.destination,
          displayedText: link.displayedText,
        );
      }
    }
    return Future.value(true);
  }

  Widget _plainBody(String text, TextStyle style) {
    final links = _plainLinks ??= [
      for (final link in _plainWebLinks(text))
        (
          start: link.start,
          end: link.end,
          tap: TapGestureRecognizer()
            ..onTap = () => openPreviewWebLink(
              context,
              text.substring(link.start, link.end),
            ),
        ),
    ];
    if (links.isEmpty) return Text(text, style: style);

    var cursor = 0;
    final spans = <TextSpan>[];
    final linkStyle = TextStyle(
      color: Theme.of(context).colorScheme.primary,
      decoration: TextDecoration.underline,
    );
    for (final link in links) {
      spans.add(TextSpan(text: text.substring(cursor, link.start)));
      spans.add(
        TextSpan(
          text: text.substring(link.start, link.end),
          style: linkStyle,
          recognizer: link.tap,
        ),
      );
      cursor = link.end;
    }
    spans.add(TextSpan(text: text.substring(cursor)));
    return Text.rich(TextSpan(children: spans), style: style);
  }

  @override
  Widget build(BuildContext context) {
    final strings = EmailViewerStrings(context);
    final message = widget.message;
    final theme = Theme.of(context);
    final textStyle = theme.textTheme.bodyMedium!.copyWith(
      fontSize: 14 * widget.fontScale,
      height: 1.5,
    );
    final showHtml = _formatted && message.safeHtml != null;
    return SelectionArea(
      child: ListView(
        controller: widget.scrollController,
        key: const ValueKey('email-message-view'),
        padding: const EdgeInsets.all(20),
        children: [
          Text(
            message.subject.isEmpty
                ? strings.text('noSubject')
                : message.subject,
            style: theme.textTheme.headlineSmall?.copyWith(
              fontSize: 23 * widget.fontScale,
            ),
          ),
          const SizedBox(height: 16),
          for (final header in [
            ('from', message.from),
            ('to', message.to),
            ('cc', message.cc),
            ('bcc', message.bcc),
            ('date', message.date),
          ])
            if (header.$2.isNotEmpty)
              Padding(
                padding: const EdgeInsets.only(bottom: 6),
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    SizedBox(
                      width: 90,
                      child: Text(
                        strings.text(header.$1),
                        style: theme.textTheme.labelLarge,
                      ),
                    ),
                    Expanded(child: Text(header.$2, style: textStyle)),
                  ],
                ),
              ),
          if (message.attachments.isNotEmpty) ...[
            const Divider(height: 28),
            Text(
              '${strings.text('attachments')} (${message.attachments.length})',
              style: theme.textTheme.titleSmall,
            ),
            const SizedBox(height: 8),
            for (final attachment in message.attachments)
              ListTile(
                contentPadding: EdgeInsets.zero,
                leading: const Icon(Icons.attach_file),
                title: Text(attachment.name),
                subtitle: Text(
                  attachment.bytes == null
                      ? strings.text('embedded')
                      : '${attachment.contentType} · ${_size(attachment.bytes!.length)}',
                ),
                trailing:
                    attachment.bytes != null && widget.onOpenAttachment != null
                    ? IconButton(
                        tooltip: strings.text('openAttachment'),
                        icon: const Icon(Icons.open_in_new),
                        onPressed: () => widget.onOpenAttachment!(attachment),
                      )
                    : null,
                onTap:
                    attachment.bytes != null && widget.onOpenAttachment != null
                    ? () => widget.onOpenAttachment!(attachment)
                    : null,
              ),
          ],
          for (final warning in message.warnings)
            Padding(
              padding: const EdgeInsets.only(top: 8),
              child: Text(
                strings.warning(warning),
                style: textStyle.copyWith(
                  color: theme.colorScheme.onSurfaceVariant,
                ),
              ),
            ),
          const Divider(height: 28),
          if (message.safeHtml != null) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: SegmentedButton<bool>(
                segments: [
                  ButtonSegment(
                    value: false,
                    label: Text(strings.text('text')),
                  ),
                  ButtonSegment(
                    value: true,
                    label: Text(strings.text('formatted')),
                  ),
                ],
                selected: {_formatted},
                onSelectionChanged: (selection) =>
                    setState(() => _formatted = selection.single),
              ),
            ),
            const SizedBox(height: 10),
            Text(strings.text('safeHtml'), style: theme.textTheme.bodySmall),
            const SizedBox(height: 16),
          ],
          if (showHtml)
            HtmlWidget(
              message.safeHtml!,
              textStyle: textStyle,
              factoryBuilder: _EmailHtmlFactory.new,
              onTapUrl: _tapHtmlLink,
              customWidgetBuilder: (element) =>
                  const {
                    'img',
                    'iframe',
                    'audio',
                    'video',
                    'object',
                    'embed',
                  }.contains(element.localName)
                  ? const SizedBox.shrink()
                  : null,
            )
          else
            _plainBody(
              message.plainText.isEmpty
                  ? strings.text('emptyBody')
                  : message.plainText,
              textStyle,
            ),
        ],
      ),
    );
  }

  String _size(int bytes) {
    if (bytes < 1024) return '$bytes B';
    if (bytes < 1024 * 1024) return '${(bytes / 1024).toStringAsFixed(1)} KiB';
    return '${(bytes / (1024 * 1024)).toStringAsFixed(1)} MiB';
  }
}

// Only locally generated numeric markers become tappable. The real URL stays
// outside the renderer, including when the user copies or selects mail text.
class _EmailHtmlFactory extends WidgetFactory {
  @override
  void parse(BuildTree tree) {
    final element = tree.element;
    if (element.localName == 'a') {
      final marker = element.attributes['data-crisp-link'];
      element.attributes.remove('href');
      if (marker != null) {
        element.attributes['href'] = 'crisp-email-link:$marker';
      }
    }
    super.parse(tree);
  }
}

final _plainUrl = RegExp(r'''\bhttps?://[^\s<>"']+''', caseSensitive: false);

Iterable<({int start, int end})> _plainWebLinks(String text) sync* {
  var count = 0;
  for (final match in _plainUrl.allMatches(text)) {
    if (match.end - match.start > 8192) continue;
    var end = match.end;
    // Prose often surrounds a URL with parentheses or ends it with a period.
    final target = match[0]!;
    var extraClose =
        ')'.allMatches(target).length - '('.allMatches(target).length;
    while (end > match.start) {
      final last = text[end - 1];
      if (last == ')' && extraClose > 0) {
        extraClose--;
      } else if (!'.,;:!?'.contains(last)) {
        break;
      }
      end--;
    }
    yield (start: match.start, end: end);
    if (++count == 1024) break;
  }
}
