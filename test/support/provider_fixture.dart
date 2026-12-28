import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';

import 'provider_acceptance_config.dart';

Future<void> reportFixture(String phase, Future<void> Function() work) async {
  if (Platform.environment['CC_ACCEPTANCE_MODE'] == 'loopback') return work();
  // Provider errors can contain arbitrary server response bodies and SDK
  // diagnostics. Report the failing stage and source stack, without either.
  await runZoned(() async {
    final original = debugPrint;
    debugPrint = (String? _, {int? wrapWidth}) {};
    try {
      await work();
    } catch (error, stack) {
      final summary = error is FixtureFailure
          ? error.message
          : 'Failure type ${error.runtimeType}.';
      Error.throwWithStackTrace(StateError('$phase failed. $summary'), stack);
    } finally {
      debugPrint = original;
    }
  }, zoneSpecification: ZoneSpecification(print: (_, __, ___, ____) {}));
}
