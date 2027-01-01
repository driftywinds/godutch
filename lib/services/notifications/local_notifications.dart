import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';

import '../error_reporting.dart';
import 'notification_message.dart';

/// This phone's notifications: the four channels, the permission, and what a
/// tap asks the app to open.
///
/// A single instance, because a tapped notification arrives long after the
/// screen that posted it has gone. Nothing here is ever fatal: a desktop
/// build and a widget test have no plugin behind it, which is a normal state
/// rather than an error, and losing a notification is never worth losing the
/// app over.
class LocalNotifications implements NotificationSink {
  LocalNotifications._();

  static final instance = LocalNotifications._();

  final _plugin = FlutterLocalNotificationsPlugin();
  final _channelNames = <NotificationCategory, String>{};
  bool _initialized = false;

  /// What a tap asked for, for the app root to open; cleared once it has.
  final openRequest = ValueNotifier<NotificationTarget?>(null);

  static bool get _supported =>
      defaultTargetPlatform == TargetPlatform.android ||
      defaultTargetPlatform == TargetPlatform.iOS;

  Future<void>? _initializing;

  /// Creates the channels and picks up a notification that launched the app.
  /// [channelNames] are the localized names the system's settings list;
  /// calling it again with others (the app's language changed) renames them.
  Future<void> initialize({
    required Map<NotificationCategory, String> channelNames,
  }) async {
    if (!_supported) return;
    if (_initialized && mapEquals(channelNames, _channelNames)) return;
    // The app and a check it starts on opening both ask.
    final running = _initializing;
    if (running != null) return running;
    return _initializing = _initialize(channelNames)
        .whenComplete(() => _initializing = null);
  }

  Future<void> _initialize(Map<NotificationCategory, String> channelNames) async {
    try {
      if (!_initialized) {
        await _plugin.initialize(
          settings: const InitializationSettings(
            android: AndroidInitializationSettings('ic_stat_godutch'),
            // Asked for when the user turns notifications on, not at launch.
            iOS: DarwinInitializationSettings(
              requestAlertPermission: false,
              requestBadgePermission: false,
              requestSoundPermission: false,
            ),
          ),
          onDidReceiveNotificationResponse: (response) => _tapped(response.payload),
        );
      }
      for (final category in NotificationCategory.values) {
        // The system keeps a channel once it exists: only its name and
        // description can change later, never its id or importance.
        await _android?.createNotificationChannel(AndroidNotificationChannel(
          category.id,
          channelNames[category] ?? category.id,
          importance: Importance.defaultImportance,
        ));
      }
      _channelNames
        ..clear()
        ..addAll(channelNames);
      if (_initialized) return;
      _initialized = true;
      final launch = await _plugin.getNotificationAppLaunchDetails();
      if (launch?.didNotificationLaunchApp ?? false) {
        _tapped(launch?.notificationResponse?.payload);
      }
    } catch (e, st) {
      // Without a plugin (desktop, tests) there's nothing to post. With
      // one, no notification would ever show, which has to be findable.
      _reportUnlessUnsupported(e, st, 'Setting up notifications');
    }
  }

  AndroidFlutterLocalNotificationsPlugin? get _android =>
      _plugin.resolvePlatformSpecificImplementation<
          AndroidFlutterLocalNotificationsPlugin>();

  IOSFlutterLocalNotificationsPlugin? get _ios =>
      _plugin.resolvePlatformSpecificImplementation<
          IOSFlutterLocalNotificationsPlugin>();

  static void _reportUnlessUnsupported(Object e, StackTrace st, String operation) {
    // The plugin's platform instance is a late field nothing set in tests.
    if (isMissingPlugin(e) || e is UnimplementedError || '$e'.contains('LateInitializationError')) {
      return;
    }
    ErrorReporter.instance.report(e, st, operation: operation);
  }

  void _tapped(String? payload) {
    final target = NotificationTarget.fromPayload(payload);
    if (target != null) openRequest.value = target;
  }

  /// Android 13's runtime permission (and iOS's alert). True when the phone
  /// will show notifications.
  Future<bool> requestPermission() async {
    try {
      final android = _android;
      if (android != null) {
        return await android.requestNotificationsPermission() ?? true;
      }
      return await _ios?.requestPermissions(alert: true, badge: true, sound: true) ??
          true;
    } catch (_) {
      // No plugin: there is no permission to ask for.
      return true;
    }
  }

  /// Whether the phone allows any notification from this app at all: the
  /// user may have turned them off in the system settings.
  Future<bool> enabledOnDevice() async {
    try {
      if (_android case final android?) {
        return await android.areNotificationsEnabled() ?? true;
      }
      return (await _ios?.checkPermissions())?.isEnabled ?? true;
    } catch (_) {
      return true;
    }
  }

  @override
  Future<Set<NotificationCategory>?> allowedCategories() async {
    if (!await enabledOnDevice()) return null;
    try {
      final channels = await _android?.getNotificationChannels() ?? const [];
      final off = {
        for (final channel in channels)
          if (channel.importance == Importance.none) channel.id,
      };
      return {
        for (final category in NotificationCategory.values)
          if (!off.contains(category.id)) category,
      };
    } catch (e, st) {
      _reportUnlessUnsupported(e, st, 'Reading the notification channels');
      return NotificationCategory.values.toSet();
    }
  }

  /// The phone's own notification settings for this app. False when they
  /// couldn't be opened.
  Future<bool> openSystemSettings() async {
    try {
      return await (_android?.openAppNotificationSettings() ??
              _ios?.openAppNotificationSettings()) ??
          false;
    } catch (e, st) {
      _reportUnlessUnsupported(e, st, 'Opening the notification settings');
      return false;
    }
  }

  /// Signed out: what's in the shade names groups and expenses, and a tap
  /// has nothing to open any more.
  Future<void> clear() async {
    openRequest.value = null;
    try {
      await _plugin.cancelAll();
    } catch (e, st) {
      _reportUnlessUnsupported(e, st, 'Clearing notifications');
    }
  }

  @override
  Future<bool> show(NotificationMessage message) async {
    // Only Android groups by a summary; iOS does by the thread.
    if (message.isSummary && defaultTargetPlatform != TargetPlatform.android) {
      return true;
    }
    try {
      await _plugin.show(
        id: message.id,
        title: message.title,
        body: message.body,
        notificationDetails: NotificationDetails(
          android: AndroidNotificationDetails(
            message.category.id,
            _channelNames[message.category] ?? message.category.id,
            importance: Importance.defaultImportance,
            priority: Priority.defaultPriority,
            groupKey: message.groupId,
            setAsGroupSummary: message.isSummary,
            silent: message.silent,
            // The whole sentence, even where the shade has one line for it.
            styleInformation: BigTextStyleInformation(message.body),
          ),
          iOS: DarwinNotificationDetails(
            threadIdentifier: message.groupId,
            presentSound: !message.silent,
          ),
        ),
        payload: message.payload,
      );
      return _initialized;
    } catch (e, st) {
      _reportUnlessUnsupported(e, st, 'Showing a notification');
      return false;
    }
  }
}
