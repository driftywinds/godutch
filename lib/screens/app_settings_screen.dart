import 'dart:async';

import 'package:flutter/material.dart';
import 'package:intl/intl.dart';

import '../api/spliit_client.dart';
import '../l10n/app_localizations.dart';
import '../l10n/app_locales.dart';
import '../l10n/context_l10n.dart';
import '../services/app_settings.dart';
import '../services/error_reporting.dart';
import '../services/exchange_rates.dart';
import '../services/notifications/background.dart';
import '../services/notifications/background_access.dart';
import '../services/notifications/local_notifications.dart';
import '../services/notifications/notification_message.dart';
import '../services/notifications/notification_prefs.dart';
import '../services/receipt_cache.dart';
import '../services/receipt_downloader.dart';
import '../services/settings_service.dart';
import '../theme.dart';
import '../utils/byte_size.dart';
import '../utils/date_format.dart';
import '../widgets/error_message.dart';
import 'about_screen.dart';
import '../widgets/app_switch.dart';
import '../widgets/grouped_section.dart';
import '../widgets/bottom_inset.dart';
import '../widgets/confirm_dialog.dart';
import '../widgets/segmented_pill.dart';

/// App-wide preferences, separate from an individual group's settings.
class AppSettingsScreen extends StatelessWidget {
  const AppSettingsScreen({super.key, this.receipts, this.client});

  /// The receipts stored on this device, for the Storage section (#123).
  /// Without it, the section isn't shown.
  final ReceiptCache? receipts;

  /// The app's own, for "Check now" to use its session; without it, the
  /// check reads the session itself, as the background task does.
  final SpliitClient? client;

  @override
  Widget build(BuildContext context) {
    final settings = AppSettingsScope.of(context);
    final l10n = context.l10n;
    return Scaffold(
      appBar: AppBar(title: Text(l10n.appSettingsTitle)),
      body: AboveBottomBar(child: GroupedScrollClip(
        child: ListView(
        padding: const EdgeInsets.symmetric(vertical: 16),
        children: [
          GroupedSection(caption: l10n.appSettingsAppearance, dividerIndent: 56, children: [
            _ThemeChoice(
              settings: settings,
              onSelected: (mode) => _save(context, () => settings.setThemeMode(mode)),
            ),
            GroupedRow(
              leading: const Icon(Icons.translate),
              title: Text(l10n.appSettingsLanguage),
              value: Text(_localeName(context, settings.locale)),
              enabled: !settings.saving,
              onTap: () => _chooseLanguage(context, settings),
            ),
          ]),
          GroupedSection(caption: l10n.appSettingsSync, children: const [_AutoRefreshTile()]),
          GroupedSection(caption: l10n.notificationsTitle, children: [
            _NotificationsSettings(receipts: receipts, client: client),
          ]),
          if (receipts case final receipts?)
            GroupedSection(caption: l10n.appSettingsStorage, dividerIndent: 56, children: [
              _ReceiptStorageTile(receipts),
              _ReceiptDownloadSettings(receipts),
              _ExchangeRatesTile(ExchangeRates.of(receipts.db)),
            ]),
          GroupedSection(caption: l10n.aboutTitle, children: [
            GroupedRow(
              leading: const Icon(Icons.info_outline),
              title: Text(l10n.appSettingsAbout),
              navigates: true,
              onTap: () => Navigator.of(context)
                  .push(MaterialPageRoute(builder: (_) => const AboutScreen())),
            ),
          ]),
        ],
      ))),
    );
  }

  String _localeName(BuildContext context, Locale? locale) =>
      appLocaleOptions.where((o) => o.locale == locale).firstOrNull?.nativeName ??
      context.l10n.appSettingsLanguageSystem;

  /// Issue #51: "System default" first (clears the override); the language
  /// names are each language's own name for itself, deliberately
  /// untranslated, so the list stays findable from any UI language.
  Future<void> _chooseLanguage(BuildContext context, AppSettings settings) async {
    final choices = [null, for (final option in appLocaleOptions) option.locale];
    final chosen = await showDialog<int>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(dialogContext.l10n.appSettingsLanguage),
        children: [
          for (final (index, locale) in choices.indexed)
            ListTile(
              contentPadding: const EdgeInsets.symmetric(horizontal: 24),
              title: Text(_localeName(dialogContext, locale)),
              trailing: locale == settings.locale ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, index),
            ),
        ],
      ),
    );
    if (chosen == null || !context.mounted) return;
    await _save(context, () => settings.setLocale(choices[chosen]));
  }

  /// Runs [save] and, if persisting the choice fails (the setting reverts
  /// itself before rethrowing), tells the user.
  Future<void> _save(BuildContext context, Future<void> Function() save) async {
    try {
      await save();
    } catch (e, st) {
      // Saving a setting to the device's storage has no expected
      // failure: logged, with details (#119 review).
      final error = ErrorReporter.instance.report(e, st, operation: 'Saving an app setting');
      if (!context.mounted) return;
      showErrorSnackBar(context, context.l10n.appSettingsSaveError,
          diagnostics: error.diagnostics);
    }
  }
}

/// Light, dark or the phone's: a segmented control, or rows where the
/// labels don't fit one (large text).
class _ThemeChoice extends StatelessWidget {
  const _ThemeChoice({required this.settings, required this.onSelected});

  final AppSettings settings;
  final ValueChanged<ThemeMode> onSelected;

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final choices = {
      ThemeMode.light: l10n.appSettingsThemeLight,
      ThemeMode.dark: l10n.appSettingsThemeDark,
      ThemeMode.system: l10n.appSettingsThemeSystem,
    };
    return LayoutBuilder(builder: (context, constraints) {
      final pill = SegmentedPill<ThemeMode>(
        segments: choices,
        selected: settings.themeMode,
        onChanged: (mode) {
          if (!settings.saving) onSelected(mode);
        },
        tapPadding: const EdgeInsets.fromLTRB(16, 12, 16, 12),
      );
      if (pill.fits(context, constraints.maxWidth)) return pill;
      return Column(children: [
        for (final MapEntry(key: mode, value: label) in choices.entries)
          GroupedRow(
            title: Text(label),
            selected: settings.themeMode == mode,
            trailing: settings.themeMode == mode ? const Icon(Icons.check) : null,
            enabled: !settings.saving,
            onTap: () => onSelected(mode),
          ),
      ]);
    });
  }
}

/// The exchange rates saved for offline use, with Update (#252): the
/// "before I go offline" button. One update covers every currency.
class _ExchangeRatesTile extends StatefulWidget {
  const _ExchangeRatesTile(this.rates);
  final ExchangeRates rates;

  @override
  State<_ExchangeRatesTile> createState() => _ExchangeRatesTileState();
}

class _ExchangeRatesTileState extends State<_ExchangeRatesTile> {
  SavedRates? _saved;
  bool _loaded = false;
  bool _updating = false;

  @override
  void initState() {
    super.initState();
    _read();
  }

  Future<void> _read() async {
    try {
      final saved = await widget.rates.saved();
      if (!mounted) return;
      setState(() {
        _saved = saved;
        _loaded = true;
      });
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading saved exchange rates');
    }
  }

  Future<void> _update() async {
    setState(() => _updating = true);
    try {
      await widget.rates.downloadAhead(force: true);
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(context.l10n.appSettingsExchangeRatesUpdated)));
    } catch (e, st) {
      // Offline says so; anything else was logged by the fetch, with
      // details.
      final error = ErrorReporter.instance.report(e, st, operation: 'Updating exchange rates');
      if (mounted) {
        showErrorSnackBar(
            context,
            error.isUnexpected
                ? context.l10n.appSettingsExchangeRatesFailed
                : context.l10n.appSettingsExchangeRatesOffline,
            diagnostics: error.diagnostics);
      }
    } finally {
      if (mounted) setState(() => _updating = false);
      await _read();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final saved = _saved;
    return GroupedRow(
      leading: const Icon(Icons.currency_exchange),
      title: Text(l10n.appSettingsExchangeRates),
      subtitle: Text(!_loaded
          ? ''
          : saved == null
              ? l10n.appSettingsExchangeRatesNone
              : l10n.appSettingsExchangeRatesSaved(
                  formatDate(saved.publishedOn, locale: context.appLocale, withYear: false),
                  saved.currencies)),
      // Under the name, at the end, when they don't fit (#296).
      value: TextButton(
        onPressed: _updating ? null : _update,
        child: Text(l10n.appSettingsExchangeRatesUpdate),
      ),
    );
  }
}

/// How much space stored receipts use, with Clear (#123). They're only
/// copies: Clear removes them from this device, and they download again
/// when opened.
class _ReceiptStorageTile extends StatefulWidget {
  const _ReceiptStorageTile(this.receipts);
  final ReceiptCache receipts;

  @override
  State<_ReceiptStorageTile> createState() => _ReceiptStorageTileState();
}

class _ReceiptStorageTileState extends State<_ReceiptStorageTile> {
  int? _bytes;
  bool _clearing = false;

  @override
  void initState() {
    super.initState();
    _measure();
  }

  Future<void> _measure() async {
    try {
      final bytes = await widget.receipts.usage();
      if (mounted) setState(() => _bytes = bytes);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Measuring stored receipts');
    }
  }

  Future<void> _clear() async {
    final l10n = context.l10n;
    final confirmed = await showConfirmDialog(context,
        title: l10n.appSettingsReceiptsClearTitle,
        message: [l10n.appSettingsReceiptsClearBody],
        action: l10n.appSettingsReceiptsClear,
        destructive: true);
    if (!confirmed || !mounted) return;
    setState(() => _clearing = true);
    final downloads = ReceiptDownloader.of(widget.receipts.db);
    try {
      // Favorite groups' downloads stop, and start again only at their
      // next refresh (#127).
      downloads.cancelAll();
      await widget.receipts.clear();
      await downloads.refreshAll();
      if (!mounted) return;
      ScaffoldMessenger.maybeOf(context)
          ?.showSnackBar(SnackBar(content: Text(context.l10n.appSettingsReceiptsCleared)));
    } catch (e, st) {
      // Deleting this app's own files has no expected failure (#119).
      final error = ErrorReporter.instance.report(e, st, operation: 'Clearing stored receipts');
      if (mounted) {
        showErrorSnackBar(context, context.l10n.appSettingsReceiptsClearFailed,
            diagnostics: error.diagnostics);
      }
    } finally {
      if (mounted) setState(() => _clearing = false);
      await _measure();
    }
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final bytes = _bytes;
    return GroupedRow(
      leading: const Icon(Icons.receipt_long_outlined),
      title: Text(l10n.appSettingsReceipts),
      subtitle: Text(bytes == null
          ? ''
          : bytes == 0
              ? l10n.appSettingsReceiptsNone
              : formatByteSize(context, bytes)),
      value: TextButton(
        onPressed: bytes == null || bytes == 0 || _clearing ? null : _clear,
        child: Text(l10n.appSettingsReceiptsClear),
      ),
    );
  }
}

/// Downloading favorite groups' receipts ahead, and the limit on what
/// receipts may take (#127).
class _ReceiptDownloadSettings extends StatefulWidget {
  const _ReceiptDownloadSettings(this.receipts);
  final ReceiptCache receipts;

  @override
  State<_ReceiptDownloadSettings> createState() => _ReceiptDownloadSettingsState();
}

class _ReceiptDownloadSettingsState extends State<_ReceiptDownloadSettings> {
  final _settings = SettingsService();
  ReceiptDownloadMode? _mode;
  int? _limitMb;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final mode = await _settings.receiptDownloadMode();
      final limit = await _settings.receiptStorageLimitMb();
      if (!mounted) return;
      setState(() {
        _mode = mode;
        _limitMb = limit;
      });
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the receipt settings');
    }
  }

  String _modeLabel(ReceiptDownloadMode mode) => switch (mode) {
        ReceiptDownloadMode.off => context.l10n.appSettingsReceiptDownloadsOff,
        ReceiptDownloadMode.wifiOnly => context.l10n.appSettingsReceiptDownloadsWifiOnly,
        ReceiptDownloadMode.always => context.l10n.appSettingsReceiptDownloadsAlways,
      };

  String _limitLabel(int mb) => context.l10n
      .bytesMegabytes(NumberFormat.decimalPattern(context.appLocale.toString()).format(mb));

  Future<T?> _choose<T>(String title, List<(T, String)> options, T current) =>
      showDialog<T>(
        context: context,
        builder: (dialogContext) => SimpleDialog(
          title: Text(title),
          children: [
            for (final (value, label) in options)
              ListTile(
                title: Text(label),
                trailing: value == current ? const Icon(Icons.check) : null,
                onTap: () => Navigator.pop(dialogContext, value),
              ),
          ],
        ),
      );

  Future<void> _save(Future<void> Function() save) async {
    try {
      await save();
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Saving an app setting');
      if (mounted) {
        showErrorSnackBar(context, context.l10n.appSettingsSaveError,
            diagnostics: error.diagnostics);
      }
    }
    await _load();
  }

  Future<void> _chooseMode() async {
    final current = _mode;
    if (current == null) return;
    final mode = await _choose(context.l10n.appSettingsReceiptDownloads,
        [for (final m in ReceiptDownloadMode.values) (m, _modeLabel(m))], current);
    if (mode == null || mode == current) return;
    await _save(() async {
      await _settings.setReceiptDownloadMode(mode);
      final downloads = ReceiptDownloader.of(widget.receipts.db);
      // Turned off, or narrowed to Wi-Fi: what's running stops, and the
      // next refresh starts again under the new setting.
      downloads.cancelAll();
      await downloads.refreshAll();
    });
  }

  Future<void> _chooseLimit() async {
    final current = _limitMb;
    if (current == null) return;
    final mb = await _choose(context.l10n.appSettingsReceiptLimit,
        [for (final c in receiptStorageLimitChoicesMb) (c, _limitLabel(c))], current);
    if (mb == null || mb == current) return;
    await _save(() async {
      await _settings.setReceiptStorageLimitMb(mb);
      widget.receipts.limit = mb * 1024 * 1024;
      // A lower limit: the viewing cache makes room now.
      await widget.receipts.makeRoom(0);
    });
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final mode = _mode, limit = _limitMb;
    return Column(children: [
      GroupedRow(
        leading: const Icon(Icons.download_outlined),
        title: Text(l10n.appSettingsReceiptDownloads),
        subtitle: Text(mode == null
            ? l10n.appSettingsReceiptDownloadsHint
            : '${_modeLabel(mode)} · ${l10n.appSettingsReceiptDownloadsHint}'),
        onTap: mode == null ? null : _chooseMode,
      ),
      const GroupedDivider(indent: 56),
      GroupedRow(
        leading: const Icon(Icons.storage_outlined),
        title: Text(l10n.appSettingsReceiptLimit),
        subtitle: limit == null ? null : Text(_limitLabel(limit)),
        onTap: limit == null ? null : _chooseLimit,
      ),
    ]);
  }
}

/// How often the open group refreshes on its own (#301).
class _AutoRefreshTile extends StatefulWidget {
  const _AutoRefreshTile();

  @override
  State<_AutoRefreshTile> createState() => _AutoRefreshTileState();
}

class _AutoRefreshTileState extends State<_AutoRefreshTile> {
  final _settings = SettingsService();
  AutoRefresh? _value;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    try {
      final value = await _settings.autoRefresh();
      if (mounted) setState(() => _value = value);
    } catch (e, st) {
      ErrorReporter.instance.report(e, st, operation: 'Reading the auto refresh setting');
    }
  }

  String _label(AutoRefresh value) => switch (value.interval) {
        null => context.l10n.appSettingsAutoRefreshOff,
        final interval when interval.inMinutes < 60 =>
          context.l10n.appSettingsAutoRefreshMinutes(interval.inMinutes),
        _ => context.l10n.appSettingsAutoRefreshHour,
      };

  Future<void> _choose() async {
    final current = _value;
    if (current == null) return;
    final value = await showDialog<AutoRefresh>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(context.l10n.appSettingsAutoRefresh),
        children: [
          for (final v in AutoRefresh.values)
            ListTile(
              title: Text(_label(v)),
              trailing: v == current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, v),
            ),
        ],
      ),
    );
    if (value == null || value == current) return;
    try {
      await _settings.setAutoRefresh(value);
    } catch (e, st) {
      final error = ErrorReporter.instance.report(e, st, operation: 'Saving an app setting');
      if (mounted) {
        showErrorSnackBar(context, context.l10n.appSettingsSaveError, diagnostics: error.diagnostics);
      }
    }
    await _load();
  }

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final value = _value;
    return GroupedRow(
      leading: const Icon(Icons.sync),
      title: Text(l10n.appSettingsAutoRefresh),
      subtitle: Text(value == null
          ? l10n.appSettingsAutoRefreshHint
          : '${_label(value)} · ${l10n.appSettingsAutoRefreshHint}'),
      onTap: value == null ? null : _choose,
    );
  }
}

/// Notifications: whether to check at all, what for, and how often. Android
/// decides when exactly it runs the check; the hint says so rather than
/// promising a time.
class _NotificationsSettings extends StatefulWidget {
  const _NotificationsSettings({this.receipts, this.client});

  final ReceiptCache? receipts;
  final SpliitClient? client;

  @override
  State<_NotificationsSettings> createState() => _NotificationsSettingsState();
}

class _NotificationsSettingsState extends State<_NotificationsSettings> {
  final _settings = SettingsService();
  final _notifications = LocalNotifications.instance;
  bool? _enabled;
  Set<NotificationCategory>? _categories;
  Duration? _interval;
  bool _muted = false;
  bool _busy = false;
  bool _checking = false;
  ({DateTime at, int groups, int shown, bool background})? _lastCheck;
  ({DateTime at, String problem})? _lastProblem;
  BackgroundAccess? _access;

  /// Back from the phone's own settings, which the rows here open.
  late final AppLifecycleListener _lifecycle;

  @override
  void initState() {
    super.initState();
    _lifecycle = AppLifecycleListener(onResume: _load);
    _load();
  }

  @override
  void dispose() {
    _lifecycle.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final prefs = await NotificationPrefs.load(_settings);
      final muted = !await _notifications.enabledOnDevice();
      final last = await _settings.lastNotificationCheck();
      final problem = await _settings.lastNotificationProblem();
      if (!mounted) return;
      setState(() {
        _enabled = prefs.enabled;
        _categories = prefs.categories;
        _interval = prefs.interval;
        _muted = muted;
        _lastCheck = last;
        _lastProblem = problem;
      });
      // After the rows are up: they don't wait on the phone for it.
      unawaited(_loadAccess());
    } catch (e, st) {
      ErrorReporter.instance
          .report(e, st, operation: 'Reading the notification settings');
    }
  }

  Future<void> _loadAccess() async {
    final access = await readBackgroundAccess();
    if (mounted && access != _access) setState(() => _access = access);
  }

  /// Runs [save], then re-reads what's stored so the rows show the truth
  /// even when a write failed.
  Future<void> _save(Future<void> Function() save) async {
    try {
      await save();
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Saving an app setting');
      if (mounted) {
        showErrorSnackBar(context, context.l10n.appSettingsSaveError,
            diagnostics: error.diagnostics);
      }
    }
    await _load();
  }

  Future<void> _setEnabled(bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _save(() async {
        if (value) {
          // Android 13 asks here, right after the user said yes, not on
          // launch: a prompt out of nowhere is the quickest way to a no.
          await _notifications.requestPermission();
          await _settings.setNotificationsEnabled(true);
        } else {
          await _settings.setNotificationsEnabled(false);
        }
        // The poll follows the switch without waiting for a restart.
        await NotificationsSchedule.sync();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _setCategory(NotificationCategory category, bool value) async {
    if (_busy) return;
    setState(() => _busy = true);
    try {
      await _save(
          () => _settings.setNotificationCategoryEnabled(category.id, value));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _chooseInterval() async {
    final current = _interval;
    if (current == null || _busy) return;
    final l10n = context.l10n;
    final chosen = await showDialog<Duration>(
      context: context,
      builder: (dialogContext) => SimpleDialog(
        title: Text(l10n.notificationsInterval),
        children: [
          for (final interval in NotificationPrefs.intervals)
            ListTile(
              title: Text(_intervalLabel(l10n, interval)),
              trailing: interval == current ? const Icon(Icons.check) : null,
              onTap: () => Navigator.pop(dialogContext, interval),
            ),
        ],
      ),
    );
    if (chosen == null || chosen == current) return;
    setState(() => _busy = true);
    try {
      await _save(() async {
        await _settings.setNotificationIntervalMinutes(chosen.inMinutes);
        await NotificationsSchedule.sync();
      });
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  /// Runs the poll now, so the feature can be seen working -- or seen
  /// failing -- without waiting on Android to decide.
  Future<void> _checkNow() async {
    if (_checking) return;
    final l10n = context.l10n;
    setState(() => _checking = true);
    try {
      final client = widget.client, db = widget.receipts?.db;
      // The app's own database and session where there are: a second
      // client could rotate the session's cookie under the first.
      final result = client != null && db != null
          ? await checkForNotifications(
              db: db, client: client, l10n: l10n, settings: _settings, all: true)
          : await pollForNotifications();
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(SnackBar(
        content: Text(switch (result.problem) {
          final problem? => _problemText(l10n, problem),
          null when result.shown == 0 => l10n.notificationsCheckedNone,
          null => l10n.notificationsCheckedSome(result.shown),
        }),
      ));
    } catch (e, st) {
      final error = ErrorReporter.instance
          .report(e, st, operation: 'Checking for new activity');
      if (!mounted) return;
      showErrorSnackBar(context, l10n.notificationsCheckFailed,
          diagnostics: error.diagnostics);
    } finally {
      if (mounted) setState(() => _checking = false);
      await _load();
    }
  }

  /// "Background check 14:32 · 2 new", or that none has run. Which of the
  /// two checked matters: a background task that never runs looks exactly
  /// like one that finds nothing, otherwise.
  ///
  /// A later one that failed is said under it, with why.
  String _lastCheckLabel(AppLocalizations l10n) {
    final last = _lastCheck;
    final failed = _lastProblem;
    final problem = PollProblem.fromName(failed?.problem);
    return [
      if (last == null)
        l10n.notificationsCheckNever
      else if (last.background)
        l10n.notificationsCheckLast(_when(last.at), last.shown)
      else
        l10n.notificationsCheckLastInApp(_when(last.at), last.shown),
      if (failed != null && problem != null)
        l10n.notificationsLastProblem(_when(failed.at), _problemText(l10n, problem)),
    ].join('\n');
  }

  String _problemText(AppLocalizations l10n, PollProblem problem) => switch (problem) {
        PollProblem.offline => l10n.errorConnection,
        PollProblem.server => l10n.notificationsProblemServer,
        PollProblem.signedOut => l10n.notificationsProblemSignedOut,
        PollProblem.blocked => l10n.notificationsBlocked,
        PollProblem.notShown => l10n.notificationsProblemNotShown,
      };

  Future<void> _openSystemSettings() async {
    final opened = await _notifications.openSystemSettings();
    if (!opened) await openBackgroundAccessSettings();
  }

  String _when(DateTime at) {
    final local = at.toLocal();
    final now = DateTime.now();
    final today =
        local.year == now.year && local.month == now.month && local.day == now.day;
    final locale = context.appLocale.toString();
    final format =
        today ? DateFormat.jm(locale) : DateFormat.MMMd(locale).add_jm();
    return format.format(local);
  }

  Future<void> _sendTest() async {
    final l10n = context.l10n;
    await _notifications.initialize(channelNames: channelNames(l10n));
    final allowed = await _notifications.allowedCategories();
    final open = allowed?.contains(NotificationCategory.expenses) ?? false;
    final sent = open && await _notifications.show(NotificationMessage(
      id: 1,
      category: NotificationCategory.expenses,
      title: l10n.notificationsTestTitle,
      body: l10n.notificationsTestBody,
    ));
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(
            content: Text(sent
                ? l10n.notificationsTestSent
                : open
                    ? l10n.notificationsProblemNotShown
                    : l10n.notificationsBlocked)));
    await _load();
  }

  String _intervalLabel(AppLocalizations l10n, Duration interval) =>
      interval.inMinutes < 60
          ? l10n.notificationsEveryMinutes(interval.inMinutes)
          : l10n.notificationsEveryHour;

  String _categoryName(AppLocalizations l10n, NotificationCategory category) =>
      switch (category) {
        NotificationCategory.expenses => l10n.notificationChannelExpenses,
        NotificationCategory.comments => l10n.notificationChannelComments,
        NotificationCategory.settlements =>
          l10n.notificationChannelSettlements,
        NotificationCategory.members => l10n.notificationChannelMembers,
      };

  @override
  Widget build(BuildContext context) {
    final l10n = context.l10n;
    final enabled = _enabled;
    final categories = _categories;
    final interval = _interval;
    final ready = enabled != null && categories != null && interval != null;
    return Column(children: [
      GroupedRow(
        leading: const Icon(Icons.notifications_outlined),
        title: Text(l10n.notificationsMaster),
        subtitle: Text(NotificationsSchedule.supported
            ? l10n.notificationsMasterHint
            : l10n.notificationsMasterHintForeground),
        trailing: AppSwitch(
          value: enabled ?? false,
          onChanged: ready && !_busy ? _setEnabled : null,
        ),
      ),
      // The rest only matters once it's on.
      if (enabled == true) ...[
        if (_muted) ...[
          const GroupedDivider(indent: 56),
          _warning(l10n.notificationsBlocked, _openSystemSettings),
        ],
        if (_access == BackgroundAccess.restricted) ...[
          const GroupedDivider(indent: 56),
          _warning(l10n.notificationsBackgroundRestricted, openBackgroundAccessSettings),
        ],
        for (final category in NotificationCategory.values) ...[
          const GroupedDivider(indent: 56),
          GroupedRow(
            leading: Icon(_categoryIcon(category)),
            title: Text(_categoryName(l10n, category)),
            subtitle: category == NotificationCategory.comments
                ? Text(l10n.notificationsCommentsUnsupported)
                : null,
            trailing: AppSwitch(
              value: categories!.contains(category),
              onChanged: ready && !_busy
                  ? (value) => _setCategory(category, value)
                  : null,
            ),
          ),
        ],
        if (NotificationsSchedule.supported) ...[
          const GroupedDivider(indent: 56),
          GroupedRow(
            leading: const Icon(Icons.schedule),
            title: Text(l10n.notificationsInterval),
            value: Text(_intervalLabel(l10n, interval!)),
            subtitle: Text(l10n.notificationsIntervalHint),
            onTap: ready && !_busy ? _chooseInterval : null,
          ),
        ],
        if (_access == BackgroundAccess.optimized) ...[
          const GroupedDivider(indent: 56),
          GroupedRow(
            leading: const Icon(Icons.battery_saver_outlined),
            title: Text(l10n.notificationsBattery),
            subtitle: Text(l10n.notificationsBatteryOptimized),
            navigates: true,
            onTap: openBackgroundAccessSettings,
          ),
        ],
        const GroupedDivider(indent: 56),
        GroupedRow(
          leading: const Icon(Icons.refresh),
          title: Text(l10n.notificationsCheckNow),
          subtitle: Text(
              _checking ? l10n.notificationsChecking : _lastCheckLabel(l10n)),
          onTap: _checking ? null : _checkNow,
        ),
        const GroupedDivider(indent: 56),
        GroupedRow(
            leading: const Icon(Icons.send_outlined),
            title: Text(l10n.notificationsTest),
            onTap: _sendTest),
      ],
    ]);
  }

  /// Why nothing will arrive, and the phone's settings a tap away.
  Widget _warning(String message, VoidCallback onTap) {
    final theme = Theme.of(context);
    return GroupedRow(
      leading: Icon(Icons.warning_amber_rounded, color: SpliitColors.of(context).notice),
      title: Text(message, style: theme.textTheme.bodyMedium),
      subtitle: Text(context.l10n.notificationsOpenSettings,
          style: TextStyle(color: theme.colorScheme.primary, fontWeight: FontWeight.w600)),
      onTap: onTap,
    );
  }

  IconData _categoryIcon(NotificationCategory category) => switch (category) {
        NotificationCategory.expenses => Icons.receipt_outlined,
        NotificationCategory.comments => Icons.chat_bubble_outline,
        NotificationCategory.settlements => Icons.payments_outlined,
        NotificationCategory.members => Icons.group_outlined,
      };
}
