import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/app_name.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/main.dart';
import 'package:godutch/screens/app_settings_screen.dart';
import 'package:godutch/screens/group_list_screen.dart';
import 'package:godutch/screens/join_group_screen.dart';
import 'package:godutch/services/app_settings.dart';
import 'package:godutch/services/exchange_rates.dart';
import 'package:godutch/services/receipt_cache.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:godutch/widgets/segmented_pill.dart';

import '../support/error_log.dart';

class FailingSettingsService extends SettingsService {
  @override
  Future<void> setThemeMode(ThemeMode mode) async =>
      throw StateError('disk unavailable');
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));

  testWidgets(
      'settings switches theme live, follows system, and preserves navigation',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    addTearDown(tester.platformDispatcher.clearPlatformBrightnessTestValue);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: GroupListScreen(db: db)));
    await tester.pumpAndSettle();

    expect(
        find.descendant(
            of: find.byType(AppBar), matching: find.byIcon(Icons.add)),
        findsNothing);
    expect(find.byType(FloatingActionButton), findsOneWidget);
    await tester.tap(find.byTooltip('App settings'));
    await tester.pumpAndSettle();

    Brightness brightness() =>
        Theme.of(tester.element(find.byType(SegmentedPill<ThemeMode>))).brightness;
    expect(brightness(), Brightness.light);
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    expect(await SettingsService().themeMode(), ThemeMode.dark);
    expect(find.byType(AppSettingsScreen), findsOneWidget);

    tester.platformDispatcher.platformBrightnessTestValue = Brightness.dark;
    await tester.tap(find.text('Light'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);
    expect(await SettingsService().themeMode(), ThemeMode.light);

    await tester.tap(find.text('Follow System'));
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.dark);
    expect(await SettingsService().themeMode(), ThemeMode.system);
    tester.platformDispatcher.platformBrightnessTestValue = Brightness.light;
    await tester.pumpAndSettle();
    expect(brightness(), Brightness.light);

    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text(appName), findsOneWidget);
    await tester.tap(find.byType(FloatingActionButton));
    await tester.pumpAndSettle();
    // The add button's sheet: joining with a link or code is one of its rows.
    await tester.tap(find.text('Join with a link or code').first);
    await tester.pumpAndSettle();
    expect(find.byType(JoinGroupScreen), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  testWidgets('restores dark mode when a fresh app starts', (tester) async {
    await SettingsService().setThemeMode(ThemeMode.dark);
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: const AppSettingsScreen()));
    await tester.pumpAndSettle();
    expect(Theme.of(tester.element(find.byType(SegmentedPill<ThemeMode>))).brightness,
        Brightness.dark);
    expect(
        tester
            .widget<SegmentedPill<ThemeMode>>(find.byType(SegmentedPill<ThemeMode>))
            .selected,
        ThemeMode.dark);
  });

  testWidgets('failed persistence restores selection and reports error',
      (tester) async {
    expectUnexpectedError<StateError>('Saving an app setting');
    final settings = await AppSettings.load(FailingSettingsService());
    addTearDown(settings.dispose);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: const AppSettingsScreen()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Dark'));
    await tester.pumpAndSettle();
    expect(settings.themeMode, ThemeMode.system);
    expect(find.text('Could not save your setting. Please try again.'),
        findsOneWidget);
  });

  // #123: stored receipts are only copies, so they can be cleared.
  testWidgets('Storage shows the receipts stored here, and Clear removes them', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final receipts = _NoFilesReceiptCache(db);
    await tester.runAsync(() async {
      for (final (i, bytes) in [(1, 3 * 1024 * 1024), (2, 512 * 1024)]) {
        await db.saveReceiptFile(ReceiptFilesCompanion.insert(
          url: 'https://bucket.test/$i.jpg',
          groupId: 'g1',
          fileName: '$i.img',
          bytes: bytes,
          kind: ReceiptFileKind.viewing,
          lastUsedAt: DateTime(2026, 9, 27),
        ));
      }
    });
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: AppSettingsScreen(receipts: receipts)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Receipts on this device'), findsOneWidget);
    expect(find.text('3.5 MB'), findsOneWidget);

    await tester.tap(find.text('Clear'));
    await tester.pumpAndSettle();
    expect(find.text('Clear stored receipts?'), findsOneWidget);
    await tester.tap(find.text('Clear').last);
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Stored receipts cleared.'), findsOneWidget);
    expect(find.text('None'), findsOneWidget);
    expect(await tester.runAsync(db.allReceiptFiles), isEmpty);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // #127: downloading favorite groups' receipts, and the storage limit.
  testWidgets('favorite downloads default to Wi-Fi only, and the limit to 500 MB; both can change',
      (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    final receipts = _NoFilesReceiptCache(db);
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: AppSettingsScreen(receipts: receipts)));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.textContaining('Wi-Fi only ·'), findsOneWidget);
    expect(find.text('500 MB'), findsOneWidget);

    await tester.tap(find.text('Download receipts of starred groups'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Off'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(await SettingsService().receiptDownloadMode(), ReceiptDownloadMode.off);
    expect(find.textContaining('Off ·'), findsOneWidget);

    await tester.tap(find.text('Receipt storage limit'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('1,000 MB'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(await SettingsService().receiptStorageLimitMb(), 1000);
    expect(receipts.limit, 1000 * 1024 * 1024);
    expect(find.text('1,000 MB'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  // #301: how often the open group refreshes on its own.
  testWidgets('auto refresh defaults to every 10 minutes, and can be turned off', (tester) async {
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    await tester.pumpWidget(GoDutchApp(settings: settings, home: const AppSettingsScreen()));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();

    expect(find.text('Sync'), findsOneWidget);
    expect(find.textContaining('Every 10 minutes ·'), findsOneWidget);

    await tester.tap(find.text('Refresh the open group'));
    await tester.pumpAndSettle();
    for (final choice in ['Every 5 minutes', 'Every 10 minutes', 'Every 30 minutes', 'Every hour', 'Off']) {
      expect(find.text(choice), findsOneWidget, reason: choice);
    }
    await tester.tap(find.text('Off'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(await SettingsService().autoRefresh(), AutoRefresh.off);
    expect(find.textContaining('Off ·'), findsOneWidget);
  });

  // #252: exchange rates saved for offline use, with Update.
  Future<AppDatabase> pumpRates(WidgetTester tester, {required bool offline}) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    ExchangeRates.use(ExchangeRates(
      db,
      now: () => DateTime.utc(2026, 10, 9, 12),
      client: MockClient((req) async {
        if (offline) throw http.ClientException('offline');
        return http.Response(
            '[{"date":"2026-10-09","base":"EUR","quote":"USD","rate":1.1279},'
            '{"date":"2026-10-09","base":"EUR","quote":"JPY","rate":173.1}]',
            200);
      }),
    ));
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    tester.view.physicalSize = const Size(800, 2000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(GoDutchApp(
        settings: settings, home: AppSettingsScreen(receipts: _NoFilesReceiptCache(db))));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    return db;
  }

  testWidgets('Exchange rates: none saved, then Update saves every currency', (tester) async {
    final db = await pumpRates(tester, offline: false);
    expect(find.text('Exchange rates'), findsOneWidget);
    expect(find.text('None saved'), findsOneWidget);

    await tester.tap(find.text('Update'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 200)));
    await tester.pumpAndSettle();
    expect(find.text('Exchange rates updated.'), findsOneWidget);
    expect(find.text('Saved for offline use: rates of Oct 9 · 3 currencies'), findsOneWidget);
    expect(await tester.runAsync(db.allRateDays), hasLength(16));
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('Exchange rates: Update offline says so', (tester) async {
    await pumpRates(tester, offline: true);
    await tester.tap(find.text('Update'));
    await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
    await tester.pumpAndSettle();
    expect(find.text("Couldn't reach the exchange rate service."), findsOneWidget);
    expect(find.text('None saved'), findsOneWidget);
    await tester.pumpWidget(const SizedBox.shrink());
  });

  testWidgets('without a receipt cache there is no Storage section', (tester) async {
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    await tester.pumpWidget(
        GoDutchApp(settings: settings, home: const AppSettingsScreen()));
    await tester.pumpAndSettle();
    expect(find.text('Storage'), findsNothing);
  });

  test('unknown stored theme falls back to system', () async {
    SharedPreferences.setMockInitialValues({'theme_mode': 'future-mode'});
    expect(await SettingsService().themeMode(), ThemeMode.system);
  });

  testWidgets('ends above the system\'s bottom bar, padding its list for it once (#283)', (tester) async {
    tester.view.devicePixelRatio = 1;
    tester.view.physicalSize = const Size(400, 800);
    tester.view.padding = const FakeViewPadding(bottom: 48);
    tester.view.viewPadding = const FakeViewPadding(bottom: 48);
    addTearDown(tester.view.reset);
    final settings = await AppSettings.load(SettingsService());
    addTearDown(settings.dispose);
    await tester.pumpWidget(GoDutchApp(settings: settings, home: const AppSettingsScreen()));
    await tester.pumpAndSettle();
    final list = find.byType(ListView);
    expect(tester.getRect(list).bottom, 800 - 48);
    expect(tester.widget<ListView>(list).padding, const EdgeInsets.symmetric(vertical: 16));
  });
}

/// The real cache, minus deleting files (there are none in this test).
class _NoFilesReceiptCache extends ReceiptCache {
  _NoFilesReceiptCache(super.db);

  @override
  Future<void> sweep() async {}
}
