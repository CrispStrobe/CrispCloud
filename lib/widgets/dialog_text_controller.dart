import 'package:flutter/widgets.dart';

/// Owns a [TextEditingController] for the lifetime of a dialog route.
///
/// A controller created by the caller and disposed as soon as `showDialog`
/// returns is still referenced by the route during its reverse animation.
/// Disposing it there can deactivate an inherited element while its text field
/// still depends on it. Keeping the controller in dialog state ties disposal to
/// the route's actual teardown.
class DialogTextController extends StatefulWidget {
  const DialogTextController({
    super.key,
    required this.builder,
    this.initialText = '',
    this.selectAll = false,
  });

  final Widget Function(BuildContext context, TextEditingController controller)
  builder;
  final String initialText;
  final bool selectAll;

  @override
  State<DialogTextController> createState() => _DialogTextControllerState();
}

class _DialogTextControllerState extends State<DialogTextController> {
  late final TextEditingController _controller;

  @override
  void initState() {
    super.initState();
    _controller = TextEditingController(text: widget.initialText);
    if (widget.selectAll) {
      _controller.selection = TextSelection(
        baseOffset: 0,
        extentOffset: _controller.text.length,
      );
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _controller);
}

/// Owns an arbitrary disposable dialog resource until the route is gone.
///
/// Use this for dialogs with several controllers or other resources that must
/// outlive the dialog's reverse transition.
class DialogControllerSet<T> extends StatefulWidget {
  const DialogControllerSet({
    super.key,
    required this.create,
    required this.disposeValue,
    required this.builder,
  });

  final T Function() create;
  final void Function(T value) disposeValue;
  final Widget Function(BuildContext context, T value) builder;

  @override
  State<DialogControllerSet<T>> createState() => _DialogControllerSetState<T>();
}

class _DialogControllerSetState<T> extends State<DialogControllerSet<T>> {
  late final T _value;

  @override
  void initState() {
    super.initState();
    _value = widget.create();
  }

  @override
  void dispose() {
    widget.disposeValue(_value);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => widget.builder(context, _value);
}
