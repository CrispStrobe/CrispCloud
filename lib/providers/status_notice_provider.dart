import 'package:flutter/foundation.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

/// One short notification shown inside the status bar.
class StatusNotice {
  const StatusNotice({
    required this.message,
    required this.onDismiss,
    this.isError = false,
    this.actionLabel,
    this.onAction,
  });
  final String message;
  final bool isError;
  final String? actionLabel;
  final VoidCallback? onAction;
  final VoidCallback onDismiss;
}

/// The status bar attaches itself while it can show a notice. Without a
/// visible host the messenger keeps using ordinary snackbars.
class StatusNoticeNotifier extends StateNotifier<StatusNotice?> {
  StatusNoticeNotifier() : super(null);
  final _hosts = <Object, bool Function()>{};

  bool get hasHost => _hosts.values.any((visible) => visible());
  void attach(Object host, bool Function() visible) => _hosts[host] = visible;
  void detach(Object host) => _hosts.remove(host);

  void show(StatusNotice notice) => state = notice;

  /// A late close of an older notice must not remove its replacement.
  void clear(StatusNotice notice) {
    if (mounted && identical(state, notice)) state = null;
  }
}

final statusNoticeProvider =
    StateNotifierProvider<StatusNoticeNotifier, StatusNotice?>(
      (ref) => StatusNoticeNotifier(),
    );

/// Whether the transfer queue is expanded above the status bar.
final operationsPanelOpenProvider = StateProvider<bool>((ref) => false);
