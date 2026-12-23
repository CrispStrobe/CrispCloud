import 'dart:math' as math;

import 'package:flutter/material.dart';

import '../l10n/commander_strings.dart';

/// Page and zoom controls for a document viewer. They sit in a rail to the
/// left of the page where the window is wider than a portrait page, so the
/// page can use the full height, and below the page otherwise.
class DocumentPageControlsLayout extends StatelessWidget {
  const DocumentPageControlsLayout({
    super.key,
    required this.controls,
    required this.child,
  });

  final List<Widget> controls;
  final Widget child;

  static const railWidth = 56.0;

  static bool useRail(BoxConstraints box) =>
      box.maxWidth >= 600 &&
      box.maxWidth - railWidth >= box.maxHeight / math.sqrt2;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, box) {
      final rail = useRail(box);
      final theme = Theme.of(context);
      final line = BorderSide(color: theme.dividerColor);
      // One Flex for both layouts keeps the page's state when resizing.
      return Flex(
        direction: rail ? Axis.horizontal : Axis.vertical,
        verticalDirection: VerticalDirection.up,
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Container(
            key: ValueKey(rail ? 'document-page-rail' : 'document-page-bar'),
            width: rail ? railWidth : null,
            padding: EdgeInsets.symmetric(
              horizontal: rail ? 0 : 8,
              vertical: rail ? 8 : 2,
            ),
            decoration: BoxDecoration(
              color: theme.colorScheme.surfaceContainerHighest,
              border: rail
                  ? BorderDirectional(end: line)
                  : BorderDirectional(top: line),
            ),
            child: rail
                ? SingleChildScrollView(
                    child: Column(
                      children: [
                        for (final control in controls)
                          FittedBox(fit: BoxFit.scaleDown, child: control),
                      ],
                    ),
                  )
                : Wrap(
                    alignment: WrapAlignment.center,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: controls,
                  ),
          ),
          Expanded(key: const ValueKey('document-page-area'), child: child),
        ],
      );
    },
  );
}

/// Icon buttons that fit the page's width or the whole page.
List<Widget> documentFitButtons(
  BuildContext context, {
  required VoidCallback onWidth,
  required VoidCallback onPage,
}) => [
  IconButton(
    key: const ValueKey('document-fit-width'),
    tooltip: context.commanderTr('Fit width'),
    onPressed: onWidth,
    icon: const RotatedBox(quarterTurns: 1, child: Icon(Icons.expand)),
  ),
  IconButton(
    key: const ValueKey('document-fit-page'),
    tooltip: context.commanderTr('Fit page'),
    onPressed: onPage,
    icon: const Icon(Icons.fit_screen_outlined),
  ),
];
