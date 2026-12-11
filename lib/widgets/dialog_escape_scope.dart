import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// Escape closes the top-most dialog or sheet of [navigatorKey], including
/// routes created with `barrierDismissible: false` that Flutter's own
/// `DismissAction` ignores. A dialog that must stay open (a running operation,
/// unsaved edits) still blocks the pop with its `PopScope`.
///
/// The binding sits above the navigator, so a dialog's own Escape handling (for
/// example closing an inner find bar) runs first. Escape on the main screen is
/// ignored: the first route has no pop disposition.
class DialogEscapeScope extends StatelessWidget {
  const DialogEscapeScope({
    super.key,
    required this.navigatorKey,
    required this.child,
  });

  final GlobalKey<NavigatorState> navigatorKey;
  final Widget child;

  void _dismissTopRoute() {
    final navigator = navigatorKey.currentState;
    if (navigator == null) return;
    unawaited(navigator.maybePop());
  }

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {const SingleActivator(LogicalKeyboardKey.escape): _dismissTopRoute},
    child: child,
  );
}
