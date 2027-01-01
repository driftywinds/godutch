import 'package:flutter/services.dart';

import '../error_reporting.dart';

/// How much Android lets the app do while it's closed, which decides
/// whether the notification check runs on time, late, or not at all.
enum BackgroundAccess {
  /// The user, or the phone's battery saver, stopped background work: the
  /// check never runs.
  restricted,

  /// Android's default: the check runs when Android sees fit.
  optimized,

  /// Exempt from battery optimization.
  unrestricted,
}

const _channel = MethodChannel('com.dwprod.godutch/background');

/// What the phone allows now, or null where it can't be told (iOS, tests).
Future<BackgroundAccess?> readBackgroundAccess() async {
  try {
    final state = await _channel.invokeMethod<String>('access');
    return BackgroundAccess.values.where((a) => a.name == state).firstOrNull;
  } catch (e, st) {
    if (!isMissingPlugin(e)) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the battery settings');
    }
    return null;
  }
}

/// The phone's settings page for this app, where battery use is set.
Future<void> openBackgroundAccessSettings() async {
  try {
    await _channel.invokeMethod<void>('openSettings');
  } catch (e, st) {
    if (!isMissingPlugin(e)) {
      ErrorReporter.instance.report(e, st, operation: 'Opening the battery settings');
    }
  }
}
