import 'dart:math' as math;

import 'package:flutter/foundation.dart';
import 'package:flutter/gestures.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/semantics.dart';

/// Frame-driven coarse wheel scrolling and momentum for macOS trackpad pans.
final class ViewportScrollMotion {
  ViewportScrollMotion(
    this._pan,
    this._currentOrigin, {
    Duration? wheelDuration,
  }) : _wheelDurationUs = wheelDuration?.inMicroseconds ?? 0;

  final int _wheelDurationUs;
  int _wheelRemainingUs = 0;
  final Offset Function(Offset delta) _pan;
  final Offset Function() _currentOrigin;
  static const double _coarseStep = 20;
  Ticker? _ticker;
  Offset _pending = Offset.zero;
  Offset _expectedOrigin = Offset.zero;
  Duration _elapsed = Duration.zero;
  VelocityTracker? _trackpadVelocity;
  Offset _trackpadPosition = Offset.zero;
  Duration _lastTrackpadMove = Duration.zero;
  FrictionSimulation? _glide;
  Offset _glideDirection = Offset.zero;
  double _glideDistance = 0;

  void scroll(Offset delta, {required bool precise}) {
    if (delta == Offset.zero) return;
    if (_glide != null || _trackpadVelocity != null) stop();
    final active = _ticker?.isActive ?? false;
    if (precise ||
        SemanticsBinding.instance.disableAnimations ||
        (!active && delta.distanceSquared < _coarseStep * _coarseStep)) {
      stop();
      _pan(delta);
      return;
    }

    double accumulate(double pending, double next) =>
        next != 0 && pending.sign != next.sign ? next : pending + next;
    _pending = Offset(
      accumulate(_pending.dx, delta.dx),
      accumulate(_pending.dy, delta.dy),
    );
    _wheelRemainingUs = _wheelDurationUs;
    if (!active) {
      _start();
    }
  }

  void beginTrackpad(Duration timeStamp) {
    stop();
    if (defaultTargetPlatform != TargetPlatform.macOS ||
        SemanticsBinding.instance.disableAnimations) {
      return;
    }
    _trackpadPosition = Offset.zero;
    _lastTrackpadMove = timeStamp;
    _trackpadVelocity = VelocityTracker.withKind(PointerDeviceKind.trackpad)
      ..addPosition(timeStamp, Offset.zero);
  }

  void panTrackpad(Offset delta, Duration timeStamp) {
    if (delta == Offset.zero) return;
    final moved = _pan(delta);
    final tracker = _trackpadVelocity;
    if (tracker == null) return;
    _trackpadPosition += moved;
    _lastTrackpadMove = timeStamp;
    tracker.addPosition(timeStamp, _trackpadPosition);
  }

  void endTrackpad(Duration timeStamp) {
    final tracker = _trackpadVelocity;
    _trackpadVelocity = null;
    // A finger that stopped before lifting should leave the page in place.
    if (tracker == null ||
        timeStamp - _lastTrackpadMove > const Duration(milliseconds: 40)) {
      return;
    }
    final velocity = tracker.getVelocity().pixelsPerSecond;
    final speed = velocity.distance;
    if (!speed.isFinite || speed < kMinFlingVelocity) return;
    _glideDirection = velocity / speed;
    _glideDistance = 0;
    _glide = FrictionSimulation(
      0.135,
      0,
      math.min(speed, kMaxFlingVelocity),
      constantDeceleration: 1400,
      tolerance: const Tolerance(velocity: 12),
    );
    _start();
  }

  void _start() {
    _elapsed = Duration.zero;
    _expectedOrigin = _currentOrigin();
    (_ticker ??= Ticker(_tick)).start();
  }

  void _tick(Duration elapsed) {
    if (_expectedOrigin != _currentOrigin()) {
      stop();
      return;
    }
    if (_glide case final glide?) {
      final seconds = elapsed.inMicroseconds / Duration.microsecondsPerSecond;
      final distance = glide.x(seconds);
      final delta = _glideDirection * (distance - _glideDistance);
      _glideDistance = distance;
      if (delta != Offset.zero) {
        final moved = _pan(delta);
        _expectedOrigin = _currentOrigin();
        _glideDirection = Offset(
          _blocked(delta.dx, moved.dx) ? 0 : _glideDirection.dx,
          _blocked(delta.dy, moved.dy) ? 0 : _glideDirection.dy,
        );
      }
      if (glide.isDone(seconds) || _glideDirection == Offset.zero) stop();
      return;
    }
    final micros = (elapsed - _elapsed).inMicroseconds.clamp(8000, 32000);
    _elapsed = elapsed;
    final fraction = _wheelFraction(micros);
    double step(double pending) =>
        pending.abs() <= 0.35 ? pending : pending * fraction;
    final delta = Offset(step(_pending.dx), step(_pending.dy));
    final moved = _pan(delta);
    _expectedOrigin = _currentOrigin();
    // Stop accumulating motion along an axis when the viewport hits its edge.
    _pending = Offset(
      _blocked(delta.dx, moved.dx) ? 0 : _pending.dx - delta.dx,
      _blocked(delta.dy, moved.dy) ? 0 : _pending.dy - delta.dy,
    );
    if (_pending == Offset.zero) stop();
  }

  double _wheelFraction(int micros) {
    if (_wheelDurationUs <= 0) return 1 - math.exp(-micros / 24000);
    final remaining = _wheelRemainingUs;
    if (micros >= remaining) return 1;
    _wheelRemainingUs -= micros;
    // Evaluate the remaining quadratic ease-out relative to the pixels
    // still queued. A new input retargets from the current origin.
    final tail = _wheelRemainingUs / remaining;
    return 1 - tail * tail;
  }

  bool _blocked(double requested, double moved) =>
      (requested - moved).abs() >= 0.0001;

  void stop() {
    _trackpadVelocity = null;
    _glide = null;
    _pending = Offset.zero;
    _wheelRemainingUs = 0;
    _ticker?.stop();
  }

  void dispose() {
    stop();
    _ticker?.dispose();
  }
}
