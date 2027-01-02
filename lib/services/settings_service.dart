import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Device-wide settings, plus read-only access to the single
/// server/group/active-user values this app used to store before
/// multi-group support (backlog #4, see decisions/multi-group-design.md)
/// -- kept only so main.dart's one-time startup migration can read them
/// and fold them into the new AppDatabase-backed joined-groups list.
/// Nothing writes the legacy keys anymore; a fresh install simply never
/// has them, and the migration is a no-op for it.
/// Whether favorite groups' receipts download ahead (#127).
enum ReceiptDownloadMode { off, wifiOnly, always }

/// How often the open group refreshes on its own (#301), or never.
enum AutoRefresh {
  minutes5(Duration(minutes: 5)),
  minutes10(Duration(minutes: 10)),
  minutes30(Duration(minutes: 30)),
  hour1(Duration(hours: 1)),
  off(null);

  const AutoRefresh(this.interval);
  final Duration? interval;
}

/// The receipt storage limit's choices, in MB, and its default (#127).
const receiptStorageLimitChoicesMb = [250, 500, 1000, 2000];
const defaultReceiptStorageLimitMb = 500;

class SettingsService {
  static const _keyDefaultActiveUserName = 'default_active_user_name';
  static const _keyThemeMode = 'theme_mode';
  static const _keyPreferredLocaleTag = 'preferred_locale_tag';
  static const _keyGroupTabOrder = 'group_tab_order';
  static const _keyHiddenGroupTabs = 'hidden_group_tabs';

  Future<String?> groupListSort() async =>
      (await SharedPreferences.getInstance()).getString('group_list_sort');

  Future<void> setGroupListSort(String value) async {
    final prefs = await SharedPreferences.getInstance();
    try {
      if (!await prefs.setString('group_list_sort', value)) {
        throw StateError('Could not save group sort');
      }
    } catch (_) {
      // The plugin updates its cache before attempting persistence. Restore
      // the persisted view so a later screen reload cannot apply a failed write.
      await prefs.reload();
      rethrow;
    }
  }

  /// Whether a launch reopens the last opened group (#316): on while a
  /// group is open, off once the group list is back in front, so the app
  /// starts where it was left. Unset, as on an install from before #316,
  /// it reopens the group, as before.
  Future<bool> reopenLastGroup() async =>
      (await SharedPreferences.getInstance()).getBool('reopen_last_group') ?? true;

  Future<void> setReopenLastGroup(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (prefs.getBool('reopen_last_group') == value) return;
    await prefs.setBool('reopen_last_group', value);
  }

  /// Whether favorite groups' receipts download ahead for offline
  /// (#127). Wi-Fi only by default: a receipt uploaded from the web can
  /// be up to 5 MB.
  Future<ReceiptDownloadMode> receiptDownloadMode() async {
    final value = (await SharedPreferences.getInstance()).getString('receipt_download_mode');
    return ReceiptDownloadMode.values.asNameMap()[value] ?? ReceiptDownloadMode.wifiOnly;
  }

  Future<void> setReceiptDownloadMode(ReceiptDownloadMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('receipt_download_mode', mode.name)) {
      throw StateError('Could not save the receipt download setting');
    }
  }

  /// How often the open group refreshes on its own (#301): every 10
  /// minutes by default.
  Future<AutoRefresh> autoRefresh() async {
    final value = (await SharedPreferences.getInstance()).getString('auto_refresh');
    return AutoRefresh.values.asNameMap()[value] ?? AutoRefresh.minutes10;
  }

  Future<void> setAutoRefresh(AutoRefresh value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('auto_refresh', value.name)) {
      throw StateError('Could not save the auto refresh setting');
    }
  }

  /// Whether the app may notify about new activity at all. Off until it is
  /// turned on: Android 13 asks for its permission at that moment, not at
  /// launch.
  Future<bool> notificationsEnabled() async =>
      (await SharedPreferences.getInstance()).getBool('notifications_enabled') ??
      false;

  Future<void> setNotificationsEnabled(bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('notifications_enabled', value)) {
      throw StateError('Could not save the notification setting');
    }
  }

  /// Whether [categoryId] (a `NotificationCategory.id`) is one to notify
  /// about: on by default.
  Future<bool> notificationCategoryEnabled(String categoryId) async =>
      (await SharedPreferences.getInstance())
          .getBool('notification_category.$categoryId') ??
      true;

  Future<void> setNotificationCategoryEnabled(
      String categoryId, bool value) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('notification_category.$categoryId', value)) {
      throw StateError('Could not save the notification setting');
    }
  }

  /// How often the background poll runs, in minutes: 15 by default, the
  /// least Android allows.
  Future<int> notificationIntervalMinutes() async =>
      (await SharedPreferences.getInstance())
          .getInt('notification_interval_minutes') ??
      15;

  Future<void> setNotificationIntervalMinutes(int minutes) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setInt('notification_interval_minutes', minutes)) {
      throw StateError('Could not save the notification interval');
    }
  }

  /// The groups that never notify, by id: a device-local choice, never sent
  /// to the server and kept apart from the group's own settings.
  Future<Set<String>> notificationMutedGroups() async =>
      ((await SharedPreferences.getInstance())
              .getStringList('notification_muted_groups') ??
          const [])
          .toSet();

  Future<void> setNotificationGroupMuted(String groupId, bool muted) async {
    final prefs = await SharedPreferences.getInstance();
    final groups = await notificationMutedGroups();
    muted ? groups.add(groupId) : groups.remove(groupId);
    if (!await prefs.setStringList('notification_muted_groups', groups.toList())) {
      throw StateError('Could not save the notification setting');
    }
  }

  /// When the notification poll last ran to the end, what it found, and
  /// whether it was the background task rather than the app itself, so the
  /// settings screen can say which: a background task that never runs is
  /// otherwise silent by nature.
  Future<({DateTime at, int groups, int shown, bool background})?>
      lastNotificationCheck() async {
    final prefs = await SharedPreferences.getInstance();
    // The background task writes these from its own isolate, and this one
    // would keep showing what it read first.
    await prefs.reload();
    final at = prefs.getInt('notification_last_check_at');
    if (at == null) return null;
    return (
      at: DateTime.fromMillisecondsSinceEpoch(at),
      groups: prefs.getInt('notification_last_check_groups') ?? 0,
      shown: prefs.getInt('notification_last_check_shown') ?? 0,
      background: prefs.getBool('notification_last_check_background') ?? false,
    );
  }

  /// The latest check, if it didn't get through: when, and why (a
  /// `PollProblem`'s name). Null once one has since.
  Future<({DateTime at, String problem})?> lastNotificationProblem() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.reload();
    final at = prefs.getInt('notification_last_problem_at');
    final problem = prefs.getString('notification_last_problem');
    if (at == null || problem == null) return null;
    return (at: DateTime.fromMillisecondsSinceEpoch(at), problem: problem);
  }

  /// Notes a check. One with a [problem] doesn't count as the last one: a
  /// phone offline all day would otherwise read as checked a minute ago,
  /// with nothing new.
  Future<void> recordNotificationCheck({
    required int groups,
    required int shown,
    required bool background,
    String? problem,
  }) async {
    final prefs = await SharedPreferences.getInstance();
    if (problem != null) {
      await prefs.setString('notification_last_problem', problem);
      await prefs.setInt('notification_last_problem_at',
          DateTime.now().millisecondsSinceEpoch);
      return;
    }
    await prefs.remove('notification_last_problem');
    await prefs.remove('notification_last_problem_at');
    await prefs.setInt('notification_last_check_at',
        DateTime.now().millisecondsSinceEpoch);
    await prefs.setInt('notification_last_check_groups', groups);
    await prefs.setInt('notification_last_check_shown', shown);
    await prefs.setBool('notification_last_check_background', background);
  }

  /// Whose turn it is in the next check, when there are more groups than
  /// one check asks (`ActivityPoller.maxGroups`).
  Future<int> notificationPollCursor() async =>
      (await SharedPreferences.getInstance()).getInt('notification_poll_cursor') ?? 0;

  Future<void> setNotificationPollCursor(int value) async =>
      (await SharedPreferences.getInstance()).setInt('notification_poll_cursor', value);

  /// The most space stored receipts may take, in MB (#127): one limit
  /// for every kind; see ReceiptCache.
  Future<int> receiptStorageLimitMb() async =>
      (await SharedPreferences.getInstance()).getInt('receipt_storage_limit_mb') ??
      defaultReceiptStorageLimitMb;

  Future<void> setReceiptStorageLimitMb(int mb) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setInt('receipt_storage_limit_mb', mb)) {
      throw StateError('Could not save the receipt storage limit');
    }
  }

  /// Whether the phone's language's receipt text model was downloaded at
  /// launch (#153). Once only: removing it in the picker doesn't bring it
  /// back.
  Future<bool> receiptScriptAutoDownloaded() async =>
      (await SharedPreferences.getInstance()).getBool('receipt_script_auto_downloaded') ?? false;

  Future<void> setReceiptScriptAutoDownloaded() async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setBool('receipt_script_auto_downloaded', true)) {
      throw StateError('Could not save the receipt language download');
    }
  }

  /// The receipt languages the user removed (#153), as [ReceiptScript]
  /// names. Google Play services only frees a released model later, and
  /// until then still reports it installed; these stay hidden until the
  /// user downloads them again.
  Future<Set<String>> receiptScriptsRemoved() async =>
      ((await SharedPreferences.getInstance()).getStringList('receipt_scripts_removed') ?? const []).toSet();

  Future<void> setReceiptScriptRemoved(String script, bool removed) async {
    final prefs = await SharedPreferences.getInstance();
    final scripts = await receiptScriptsRemoved();
    removed ? scripts.add(script) : scripts.remove(script);
    if (!await prefs.setStringList('receipt_scripts_removed', scripts.toList())) {
      throw StateError('Could not save the removed receipt language');
    }
  }

  /// The receipt language last picked in [groupId]'s expense form (#153),
  /// as a [ReceiptScript] name, or null when none was.
  Future<String?> receiptScript(String groupId) async =>
      (await SharedPreferences.getInstance()).getString('receipt_script.$groupId');

  Future<void> setReceiptScript(String groupId, String script) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString('receipt_script.$groupId', script)) {
      throw StateError('Could not save the receipt language');
    }
  }

  /// Which of [a] and [b] an exchange rate between them is written
  /// with first, once swapped on this device (#261), or null when it
  /// never was: then the more valuable one goes first.
  Future<String?> rateBase(String a, String b) async =>
      (await SharedPreferences.getInstance()).getString(_rateBaseKey(a, b));

  Future<void> setRateBase(String a, String b, String first) async {
    final prefs = await SharedPreferences.getInstance();
    if (!await prefs.setString(_rateBaseKey(a, b), first)) {
      throw StateError('Could not save the exchange rate order');
    }
  }

  /// The same for both orders of the pair.
  static String _rateBaseKey(String a, String b) => 'rate_base.${([a, b]..sort()).join('/')}';

  Future<ThemeMode> themeMode() async {
    final value =
        (await SharedPreferences.getInstance()).getString(_keyThemeMode);
    return switch (value) {
      'light' => ThemeMode.light,
      'dark' => ThemeMode.dark,
      _ => ThemeMode.system,
    };
  }

  Future<void> setThemeMode(ThemeMode mode) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = mode == ThemeMode.system
        ? await prefs.remove(_keyThemeMode)
        : await prefs.setString(_keyThemeMode, mode.name);
    if (!saved) throw StateError('Could not save theme preference');
  }

  /// The explicit language override chosen in App settings (issue #51),
  /// as a tag from `appLocaleOptions` (e.g. `fr`, `zh`); null means "System
  /// default" -- follow the device locale. Device-wide and never synced to
  /// the server, same as [defaultActiveUserName]. Turning it into a
  /// `Locale` (and ignoring a tag this build doesn't know) is
  /// `localeFromTag`'s job, not this store's.
  Future<String?> preferredLocaleTag() async =>
      (await SharedPreferences.getInstance()).getString(_keyPreferredLocaleTag);

  /// Saves [tag], or clears the override when null. Throws if the write
  /// fails, like [setThemeMode], so the caller can revert what it showed.
  Future<void> setPreferredLocaleTag(String? tag) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = tag == null
        ? await prefs.remove(_keyPreferredLocaleTag)
        : await prefs.setString(_keyPreferredLocaleTag, tag);
    if (!saved) throw StateError('Could not save language preference');
  }

  /// The device-wide preferred display name used to auto-match a newly
  /// opened or joined group's active participant without prompting --
  /// see [resolveActiveParticipant] in lib/services/active_user.dart and
  /// decisions/multi-group-design.md, decision 2. Never synced to the
  /// server; purely a local convenience, same as the per-group choice it
  /// helps seed. Set from the first person picked in "Who are you?"
  /// (issue #85).
  Future<String?> defaultActiveUserName() async =>
      (await SharedPreferences.getInstance())
          .getString(_keyDefaultActiveUserName);

  Future<void> setDefaultActiveUserName(String? name) async {
    final prefs = await SharedPreferences.getInstance();
    if (name == null) {
      await prefs.remove(_keyDefaultActiveUserName);
    } else {
      await prefs.setString(_keyDefaultActiveUserName, name);
    }
  }

  /// The account's group tab order and the tabs it hid, as last read from
  /// Cloud. Kept on this device so a group opened offline still has the bar
  /// the account chose; null until Cloud has answered once.
  Future<({List<String>? order, List<String>? hidden})?> groupTabs() async {
    final prefs = await SharedPreferences.getInstance();
    final order = prefs.getStringList(_keyGroupTabOrder);
    final hidden = prefs.getStringList(_keyHiddenGroupTabs);
    if (order == null && hidden == null) return null;
    return (order: order, hidden: hidden);
  }

  Future<void> setGroupTabs({required List<String> order, required List<String> hidden}) async {
    final prefs = await SharedPreferences.getInstance();
    final saved = await prefs.setStringList(_keyGroupTabOrder, order) &&
        await prefs.setStringList(_keyHiddenGroupTabs, hidden);
    if (!saved) throw StateError('Could not save the group tabs');
  }

  /// The signed-in account's preferences left this phone: nothing of theirs
  /// should decide another account's bar.
  Future<void> clearGroupTabs() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_keyGroupTabOrder);
    await prefs.remove(_keyHiddenGroupTabs);
  }
}
