import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import '../providers/notification_provider.dart';
import '../providers/status_notice_provider.dart';

/// Routine confirmations have a fixed deadline, even when actionable or error
/// notifications are configured to remain until dismissed.
class TransientSnackBar extends SnackBar {
  const TransientSnackBar({
    super.key,
    required super.content,
    super.action,
    super.backgroundColor,
  }) : super(duration: const Duration(seconds: 10), persist: false);
}

/// Applies the same dismissal policy to root and editor-local notifications.
/// Flutter otherwise makes snackbars with an Undo action persistent by default.
class AppScaffoldMessenger extends ScaffoldMessenger {
  const AppScaffoldMessenger({
    super.key,
    required super.child,
    this.useStatusBar = false,
  });

  /// The application root shows text notifications in the browser's status bar
  /// when that is visible. Editor-local messengers keep their own snackbars.
  final bool useStatusBar;
  @override
  ScaffoldMessengerState createState() => _AppScaffoldMessengerState();
}

class _AppScaffoldMessengerState extends ScaffoldMessengerState {
  final _timers = <Timer>{};
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason>? _current;

  void _clearTimers() {
    for (final timer in _timers) {
      timer.cancel();
    }
    _timers.clear();
  }

  @override
  ScaffoldFeatureController<SnackBar, SnackBarClosedReason> showSnackBar(
    SnackBar snackBar, {
    AnimationStyle? snackBarAnimationStyle,
  }) {
    final container = ProviderScope.containerOf(context, listen: false);
    final settings = container.read(notificationSettingsProvider);
    final content = snackBar.content;
    final text = switch (content) {
      Text() => content.data ?? content.textSpan?.toPlainText() ?? '',
      SelectableText() => content.data ?? content.textSpan?.toPlainText() ?? '',
      _ => '',
    };
    if (settings.keepHistory && text.isNotEmpty) {
      container.read(notificationHistoryProvider.notifier).add(text);
    }
    final notices = container.read(statusNoticeProvider.notifier);
    final inStatusBar =
        (widget as AppScaffoldMessenger).useStatusBar &&
        text.isNotEmpty &&
        notices.hasHost;
    StatusNotice? notice;
    Timer? timer;
    late ScaffoldFeatureController<SnackBar, SnackBarClosedReason> controller;
    final seconds = snackBar is TransientSnackBar
        ? snackBar.duration.inSeconds
        : settings.seconds;
    final duration = Duration(seconds: seconds == 0 ? 31536000 : seconds);
    void onVisible() {
      // Also time out action bars with accessibility navigation enabled.
      if (seconds > 0) {
        timer = Timer(duration, () {
          // Only the visible notification may be closed. A timer that fires
          // after a newer notification replaced this one would otherwise
          // assert inside ScaffoldMessenger.showSnackBar.
          if (mounted && identical(_current, controller)) controller.close();
        });
        _timers.add(timer!);
      }
      snackBar.onVisible?.call();
    }

    // The status bar draws the text; an empty snackbar keeps the messenger's
    // controller, replacement and timeout behavior without covering anything.
    final replacement = inStatusBar
        ? SnackBar(
            key: snackBar.key,
            content: const SizedBox.shrink(),
            padding: EdgeInsets.zero,
            backgroundColor: Colors.transparent,
            elevation: 0,
            behavior: SnackBarBehavior.fixed,
            duration: duration,
            persist: seconds == 0,
            onVisible: onVisible,
          )
        : SnackBar(
            key: snackBar.key,
            content: DefaultTextStyle.merge(
              // Snackbars use an inverse surface. Copying bodySmall's onSurface
              // colour makes dark-theme text identical to the light bar surface.
              // Keep the snackbar's inherited ink and apply only the compact size.
              style: TextStyle(
                fontSize: Theme.of(context).textTheme.bodySmall?.fontSize,
              ),
              child: snackBar.content,
            ),
            backgroundColor: snackBar.backgroundColor,
            elevation: snackBar.elevation,
            margin: snackBar.margin,
            padding:
                snackBar.padding ?? const EdgeInsets.symmetric(horizontal: 12),
            width: snackBar.width,
            shape: snackBar.shape,
            hitTestBehavior: snackBar.hitTestBehavior,
            behavior: snackBar.behavior,
            action: snackBar.action,
            actionOverflowThreshold: snackBar.actionOverflowThreshold,
            showCloseIcon: true,
            closeIconColor: snackBar.closeIconColor,
            duration: duration,
            persist: seconds == 0,
            animation: snackBar.animation,
            dismissDirection: snackBar.dismissDirection,
            clipBehavior: snackBar.clipBehavior,
            onVisible: onVisible,
          );
    // A new notification replaces the visible one; history retains its text.
    // Drop the previous timer first so it cannot close the replacement.
    _clearTimers();
    clearSnackBars();
    controller = super.showSnackBar(
      replacement,
      snackBarAnimationStyle: snackBarAnimationStyle,
    );
    _current = controller;
    if (inStatusBar) {
      final action = snackBar.action;
      void dismiss() {
        if (mounted && identical(_current, controller)) controller.close();
      }

      notice = StatusNotice(
        message: text,
        isError:
            snackBar.backgroundColor != null &&
            snackBar.backgroundColor == Theme.of(context).colorScheme.error,
        actionLabel: action?.label,
        onAction: action == null
            ? null
            : () {
                action.onPressed();
                dismiss();
              },
        onDismiss: dismiss,
      );
      notices.show(notice);
    }
    unawaited(
      controller.closed.then((_) {
        timer?.cancel();
        _timers.remove(timer);
        if (notice != null) notices.clear(notice);
        if (identical(_current, controller)) _current = null;
      }),
    );
    return controller;
  }

  @override
  void dispose() {
    _clearTimers();
    super.dispose();
  }
}
