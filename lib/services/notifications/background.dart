import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart';
import 'package:workmanager/workmanager.dart';

import '../../api/cloud_connection.dart';
import '../../api/session_secrets.dart';
import '../../api/spliit_client.dart';
import '../../db/app_database.dart';
import '../../db/connection.dart';
import '../../l10n/app_localizations.dart';
import '../../l10n/app_locales.dart';
import '../error_reporting.dart';
import '../settings_service.dart';
import 'activity_poller.dart';
import 'local_notifications.dart';
import 'notification_message.dart';
import 'notification_prefs.dart';

/// The periodic task, under one unique name: registering again replaces the
/// schedule rather than adding a second.
const notificationTaskName = 'godutch-notifications';

/// WorkManager's entry point: a bare isolate, no UI, no screens.
@pragma('vm:entry-point')
void notificationCallbackDispatcher() {
  Workmanager().executeTask((task, inputData) async {
    try {
      await pollForNotifications();
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Checking for new activity');
    }
    // Never retry: a retry would ring twice for the same change, and the
    // next period asks again anyway.
    return true;
  });
}

/// The background isolate's poll, with everything of its own.
Future<PollResult> pollForNotifications() async {
  final settings = SettingsService();
  final prefs = await NotificationPrefs.load(settings);
  if (!prefs.enabled) return const PollResult();
  final connection =
      await CloudConnection.load(secrets: const SecureSessionSecrets());
  if (!connection.hasSession) {
    const result = PollResult(problem: PollProblem.signedOut);
    await recordCheck(settings, result, background: true);
    return result;
  }
  final db = AppDatabase(openConnection());
  try {
    final result = await checkForNotifications(
      db: db,
      client: SpliitClient(baseUrl: connection.baseUrl, connection: connection),
      l10n: await loadNotificationStrings(settings),
      settings: settings,
      background: true,
    );
    // Reading the session can rotate its cookie; keep the rotation even if
    // this isolate is about to end, or the app next opens signed out. Not
    // if the user signed out meanwhile: see [CloudConnection.epoch].
    await connection.save();
    return result;
  } finally {
    await db.close();
  }
}

/// One poll against [db] and [client]: the background task's, what "Check
/// now" runs ([all] groups), and what the app asks on opening when the
/// background task hasn't been round for a while (Android defers it, and a
/// group screen opening would otherwise mark its news seen before it ran).
Future<PollResult> checkForNotifications({
  required AppDatabase db,
  required SpliitClient client,
  required AppLocalizations l10n,
  SettingsService? settings,
  bool all = false,
  bool background = false,
}) async {
  final service = settings ?? SettingsService();
  final notifications = LocalNotifications.instance;
  await notifications.initialize(channelNames: channelNames(l10n));
  final result = await ActivityPoller(
    db: db,
    client: client,
    sink: notifications,
    settings: service,
    l10n: l10n,
  ).run(all: all);
  await recordCheck(service, result, background: background);
  return result;
}

Future<void>? _appCheck;

/// Done once the check the app is running, if any, is: a group on screen
/// waits for it before marking its news seen, or what happened while the
/// app was closed would never be notified.
Future<void> get appNotificationCheck => _appCheck ?? Future.value();

/// Runs [check] as the one [appNotificationCheck] waits for. Set before
/// this returns, so a screen opening in the same frame already sees it.
Future<void> runAppNotificationCheck(Future<void> Function() check) {
  final run = check().catchError((Object e, StackTrace st) {
    ErrorReporter.instance
        .report(e, st, operation: 'Catching up on new activity');
  });
  _appCheck = run;
  return run.whenComplete(() {
    if (identical(_appCheck, run)) _appCheck = null;
  });
}

/// Notes that a poll ran, and how it went, for the settings screen. Losing
/// the note costs nothing but the timestamp, so it never fails a poll.
Future<void> recordCheck(SettingsService settings, PollResult result,
    {required bool background}) async {
  try {
    await settings.recordNotificationCheck(
        groups: result.groups,
        shown: result.shown,
        background: background,
        problem: result.problem?.name);
  } catch (e, st) {
    ErrorReporter.instance
        .report(e, st, operation: 'Recording a notification check');
  }
}

/// The channels' names, as Android's notification settings list them.
Map<NotificationCategory, String> channelNames(AppLocalizations l10n) => {
      NotificationCategory.expenses: l10n.notificationChannelExpenses,
      NotificationCategory.comments: l10n.notificationChannelComments,
      NotificationCategory.settlements: l10n.notificationChannelSettlements,
      NotificationCategory.members: l10n.notificationChannelMembers,
    };

/// The app's language, for a notification built where there is no
/// `BuildContext`: the chosen one, else the phone's, else English.
Future<AppLocalizations> loadNotificationStrings(SettingsService settings) async {
  final tag = await settings.preferredLocaleTag();
  final wanted =
      localeFromTag(tag) ?? WidgetsBinding.instance.platformDispatcher.locale;
  final locale = AppLocalizations.supportedLocales.firstWhere(
    (supported) => supported.languageCode == wanted.languageCode,
    orElse: () => AppLocalizations.supportedLocales.first,
  );
  return AppLocalizations.delegate.load(locale);
}

/// Keeps Android's periodic work in step with the setting: one task while
/// notifications are on, none while they're off.
class NotificationsSchedule {
  const NotificationsSchedule._();

  /// Whether the phone runs a check with the app closed. Not on iOS: the
  /// app doesn't declare a background task there (see
  /// docs/decisions/notifications.md), so it checks whenever it's opened.
  static bool get supported => defaultTargetPlatform != TargetPlatform.iOS;

  /// Registers the poll (or stops it), after the setting or the interval
  /// changed, and at every launch.
  static Future<void> sync() async {
    if (!supported) return;
    try {
      final prefs = await NotificationPrefs.load(SettingsService());
      if (!prefs.enabled) {
        await Workmanager().cancelByUniqueName(notificationTaskName);
        return;
      }
      // Registers the isolate's entry point, and keeps the handle for the
      // task WorkManager runs with the app closed.
      await Workmanager().initialize(notificationCallbackDispatcher);
      await Workmanager().registerPeriodicTask(
        notificationTaskName,
        notificationTaskName,
        frequency: prefs.interval,
        // `update` rather than `keep`: a changed interval takes effect, and
        // a phone with a shorter one already registered is moved to it.
        existingWorkPolicy: ExistingPeriodicWorkPolicy.update,
        // Doze decides the rest; let it wait for a network rather than wake
        // to find none.
        constraints: Constraints(networkType: NetworkType.connected),
      );
    } catch (e, st) {
      // Desktop builds and widget tests have no WorkManager, and scheduling
      // is never worth failing a launch over.
      if (!_unsupported(e)) {
        ErrorReporter.instance
            .report(e, st, operation: 'Scheduling the notification poll');
      }
    }
  }

  /// Signed out: nothing more to check.
  static Future<void> cancel() async {
    if (!supported) return;
    try {
      await Workmanager().cancelByUniqueName(notificationTaskName);
    } catch (e, st) {
      if (!_unsupported(e)) {
        ErrorReporter.instance
            .report(e, st, operation: 'Stopping the notification poll');
      }
    }
  }

  /// No plugin behind the call: the desktop, or a test. WorkManager's own
  /// fallback throws [UnimplementedError] there.
  static bool _unsupported(Object error) =>
      isMissingPlugin(error) ||
      error is UnimplementedError ||
      (error is PlatformException && error.code == 'channel-error');
}
