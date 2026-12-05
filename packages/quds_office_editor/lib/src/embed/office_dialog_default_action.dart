import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';

/// Routes Return to the primary action of a dialog with single-line fields.
class OfficeDialogDefaultAction extends StatelessWidget {
  const OfficeDialogDefaultAction({
    super.key,
    required this.onApply,
    required this.child,
  });

  final VoidCallback? onApply;
  final Widget child;

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.enter, includeRepeats: false):
          _apply,
      const SingleActivator(
        LogicalKeyboardKey.numpadEnter,
        includeRepeats: false,
      ): _apply,
    },
    child: child,
  );

  void _apply() => onApply?.call();
}
