import 'dart:async';
import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/cupertino.dart';
import 'package:flutter_slidable/flutter_slidable.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:shared_preferences_platform_interface/shared_preferences_platform_interface.dart';
import 'package:godutch/app_name.dart';
import 'package:godutch/widgets/grouped_section.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/models/group_organization.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/screens/group_list_screen.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:godutch/services/receipt_downloader.dart';
import 'package:godutch/api/spliit_client.dart';

import '../support/error_log.dart';

class _FailingSortStore extends InMemorySharedPreferencesStore {
  _FailingSortStore(this.throwsError)
      : super.withData({'flutter.group_list_sort': 'lastOpened'});
  final bool throwsError;
  @override
  Future<bool> setValue(String type, String key, Object value) async {
    if (throwsError) throw StateError('disk unavailable');
    return false;
  }
}

/// Mock database that simulates a database failure on setGroupOrganization.
class _FailingOrganizationDatabase extends AppDatabase {
  _FailingOrganizationDatabase() : super(NativeDatabase.memory());

  @override
  Future<void> setGroupOrganization(
      String id, GroupOrganization organization) async {
    throw StateError('Database write failed');
  }
}

class _DelayedSettings extends SettingsService {
  final write = Completer<void>();
  int reads = 0;
  @override
  Future<String?> groupListSort() async {
    reads++;
    return 'lastOpened';
  }

  @override
  Future<void> setGroupListSort(String value) => write.future;
}

class _DelayedRemovalDatabase extends AppDatabase {
  _DelayedRemovalDatabase() : super(NativeDatabase.memory());
  final removal = Completer<void>();
  int reads = 0;
  @override
  Future<List<GroupRow>> allJoinedGroups() {
    reads++;
    return super.allJoinedGroups();
  }

  @override
  Future<void> leaveGroup(String id) async {
    await removal.future;
    await super.leaveGroup(id);
  }
}

void main() {
  setUp(() => SharedPreferences.setMockInitialValues({}));
  Future<AppDatabase> seed({AppDatabase? database}) async {
    final db = database ?? AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    for (final id in ['Alpha', 'Beta']) {
      await db.cacheGroup(Group(
          id: id,
          name: id,
          currency: r'$',
          createdAt: DateTime.utc(2025, id == 'Alpha' ? 2 : 1),
          participants: const [Participant(id: 'p', name: 'Person')]));
      await db.recordGroupOpened(id,
          serverUrl: 'https://example.test',
          at: DateTime.utc(2026, id == 'Alpha' ? 1 : 2));
    }
    return db;
  }

  /// A Cloud that accepts every group action. The screen's sync is off
  /// without an account, so the list stays the test's own.
  SpliitClient fakeCloud() => SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => http.Response(
            '[{"result":{"data":{"json":{}}}}]', 200)),
      );

  Future<void> pump(WidgetTester tester, AppDatabase db,
      {Locale locale = const Locale('en'),
      double scale = 1,
      SettingsService? settings,
      TargetPlatform? platform}) async {
    await tester.pumpWidget(MaterialApp(
        theme: ThemeData(platform: platform),
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
            data: MediaQuery.of(context)
                .copyWith(textScaler: TextScaler.linear(scale)),
            child: child!),
        home: GroupListScreen(db: db, settings: settings, client: fakeCloud())));
    await tester.pumpAndSettle();
  }

  Future<void> action(WidgetTester tester, String group, String label) async {
    await tester.longPress(find.text(group));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<int>, label));
    await tester.pumpAndSettle();
  }

  /// Opens the folded Archived section, by the count beside its caption.
  Future<void> openArchived(WidgetTester tester) async {
    // The whole Archived caption row is the toggle button.
    await tester.tap(find.text('Archived'));
    await tester.pumpAndSettle();
  }

  // Where the group screen's tab bar ends: above the whole inset on
  // Android, over its lower part on iPhone, clear of the home indicator.
  for (final (platform, gap) in [
    (TargetPlatform.android, 34.0),
    (TargetPlatform.iOS, 20.0),
  ]) {
    testWidgets('the list stops above the gesture bar, its end rounded, on ${platform.name} (#222)',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      final db = await seed();
      await pump(tester, db, platform: platform);

      final clip = find.byType(GroupedScrollClip);
      expect(tester.getRect(clip).bottom, 800 - gap);
      // The list itself ends there too: nothing scrolls under the bar.
      expect(tester.getRect(find.descendant(of: clip, matching: find.byType(ListView))).bottom,
          800 - gap);
    });
  }

  testWidgets(
      'long press switches exclusive states; unarchive returns to Active',
      (tester) async {
    final db = await seed();
    await pump(tester, db);
    expect(find.text('Groups'), findsOneWidget);
    expect(find.text('Starred'), findsNothing);
    await action(tester, 'Alpha', 'Star');
    expect(find.text('Starred'), findsOneWidget);
    expect(tester.getTopLeft(find.text('Alpha')).dy,
        lessThan(tester.getTopLeft(find.text('Beta')).dy));
    await action(tester, 'Alpha', 'Archive');
    expect(find.text('Starred'), findsNothing);
    expect(find.text('Archived'), findsOneWidget);
    // Folded away: its row shows once the section is opened.
    expect(find.text('Alpha'), findsNothing);
    await openArchived(tester);
    expect(find.text('Alpha'), findsOneWidget);
    expect((await db.mostRecentlyOpenedGroup())!.id, 'Beta');
    await action(tester, 'Alpha', 'Unarchive');
    expect(find.text('Starred'), findsNothing);
    expect(
        (await db.groupRow('Alpha'))!.organization, GroupOrganization.active);
    expect(find.text('Archived'), findsNothing);
    await action(tester, 'Alpha', 'Star');
    await action(tester, 'Alpha', 'Unstar');
    expect(find.text('Starred'), findsNothing);
    await action(tester, 'Alpha', 'Archive');
    await action(tester, 'Alpha', 'Star');
    expect(find.text('Archived'), findsNothing);
    expect(
        (await db.groupRow('Alpha'))!.organization, GroupOrganization.favorite);
  });

  testWidgets(
      'failed full swipe displays error, restores row, and does not crash on reload',
      (tester) async {
    expectUnexpectedError<StateError>('Updating group Alpha');
    final db = _FailingOrganizationDatabase();
    await seed(database: db);
    await pump(tester, db);

    // Initial state: Alpha is under Active.
    expect(find.text('Groups'), findsOneWidget);
    expect(find.text('Starred'), findsNothing);

    // 1. Perform a full swipe right to trigger Favorite:
    final gesture =
        await tester.startGesture(tester.getCenter(find.text('Alpha')));
    await gesture.moveBy(const Offset(30, 0));
    await tester.pump();
    await gesture.moveBy(const Offset(430, 0)); // Crosses threshold
    await tester.pump();
    await gesture.up();
    await tester.pumpAndSettle();

    // 2. The database write threw an error: verify SnackBar is shown.
    expect(find.byType(SnackBar), findsOneWidget);

    // 3. Verify Alpha did NOT transition to Starred because the write failed.
    expect(find.text('Starred'), findsNothing);
    expect(find.text('Alpha'), findsOneWidget);

    // 4. Trigger another reload (the exact scenario Juno identified:
    // sorting, navigating, or refreshing after a failed dismissal).
    await tester.tap(find.byTooltip('Sort groups'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<int>, 'Creation date'));
    await tester.pumpAndSettle();

    // 5. Critical assertion: verify no "A dismissed Slidable widget is still part of the tree" exception was thrown.
    expect(tester.takeException(), isNull);
    expect(find.text('Alpha'), findsOneWidget);
  });

  for (final throwsError in [false, true]) {
    testWidgets(
        'failed sort save preserves selection, order, and reload ($throwsError)',
        (tester) async {
      expectUnexpectedError<StateError>('Saving the group list sort');
      SharedPreferences.resetStatic();
      SharedPreferencesStorePlatform.instance = _FailingSortStore(throwsError);
      addTearDown(() => SharedPreferences.setMockInitialValues({}));
      final db = await seed();
      await pump(tester, db);
      await tester.tap(find.byTooltip('Sort groups'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(PopupMenuItem<int>, 'Creation date'));
      await tester.pumpAndSettle();
      expect(find.byType(SnackBar), findsOneWidget);
      expect(tester.getTopLeft(find.text('Beta')).dy,
          lessThan(tester.getTopLeft(find.text('Alpha')).dy));
      await tester.tap(find.byTooltip('Sort groups'));
      await tester.pumpAndSettle();
      // The one check mark is on the saved choice.
      expect(find.byIcon(Icons.check), findsOneWidget);
      expect(
          find.descendant(
              of: find.widgetWithText(PopupMenuItem<int>, 'Last opened'),
              matching: find.byIcon(Icons.check)),
          findsOneWidget);
      await tester.pumpWidget(const SizedBox());
      await tester.pumpAndSettle();
      // Reopening must not pick up a failed write from the plugin's cache.
      await pump(tester, db);
      expect(await SettingsService().groupListSort(), 'lastOpened');
      expect(tester.getTopLeft(find.text('Beta')).dy,
          lessThan(tester.getTopLeft(find.text('Alpha')).dy));
    });
  }

  testWidgets('sort completing after disposal causes no reload or UI access',
      (tester) async {
    final settings = _DelayedSettings();
    final db = await seed();
    await pump(tester, db, settings: settings);
    await tester.tap(find.byTooltip('Sort groups'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<int>, 'Creation date'));
    await tester.pumpAndSettle();
    final reads = settings.reads;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    settings.write.complete();
    await tester.pumpAndSettle();
    expect(settings.reads, reads);
    expect(tester.takeException(), isNull);
  });

  testWidgets(
      'swipe removal finishing after disposal avoids another database read',
      (tester) async {
    final db = _DelayedRemovalDatabase();
    await seed(database: db);
    await pump(tester, db);
    await tester.drag(find.text('Alpha'), const Offset(-400, 0));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(CustomSlidableAction, 'Leave group'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(TextButton, 'Leave'));
    await tester.pumpAndSettle();
    final reads = db.reads;
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    db.removal.complete();
    await tester.pumpAndSettle();
    expect(await db.groupRow('Alpha'), isNull);
    expect(db.reads, reads);
    expect(tester.takeException(), isNull);
  });

  testWidgets('the actions button opens an anchored menu without opening the group',
      (tester) async {
    final semantics = tester.ensureSemantics();
    final db = await seed();
    await pump(tester, db);
    final before = (await db.groupRow('Alpha'))!.lastOpenedAt;
    await tester.tap(find.byTooltip('Actions for Alpha'));
    await tester.pumpAndSettle();
    expect(find.byType(PopupMenuItem<int>), findsNWidgets(3));
    expect(find.byType(BottomSheet), findsNothing);
    expect((await db.groupRow('Alpha'))!.lastOpenedAt, before);
    await tester.tap(find.widgetWithText(PopupMenuItem<int>, 'Star'));
    await tester.pumpAndSettle();
    expect(
        (await db.groupRow('Alpha'))!.organization, GroupOrganization.favorite);
    semantics.dispose();
  });

  testWidgets(
      'swipe actions support all organization transitions and preserve pending expenses',
      (tester) async {
    final db = await seed();
    await db.insertPending(Expense(
        id: 'pending',
        groupId: 'Alpha',
        title: 'Offline',
        amountCents: 100,
        paidBy: 'p',
        paidFor: const [],
        pending: true,
        date: DateTime(2026)));
    await pump(tester, db);
    Future<void> swipe(String label, bool start) async {
      await tester.drag(find.text('Alpha'), Offset(start ? 200 : -300, 0));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(CustomSlidableAction, label));
      await tester.pumpAndSettle();
    }

    for (final step in [
      ('Star', true, GroupOrganization.favorite),
      ('Unstar', true, GroupOrganization.active),
      ('Archive', false, GroupOrganization.archived),
      ('Unarchive', false, GroupOrganization.active),
      ('Archive', false, GroupOrganization.archived),
      ('Star', true, GroupOrganization.favorite),
    ]) {
      // Archived rows sit in the folded Archive section: open it to swipe
      // them. The section closes again when the row is archived again, and
      // the list is redrawn fresh after each step.
      if (find.text('Alpha').evaluate().isEmpty) await openArchived(tester);
      await swipe(step.$1, step.$2);
      expect((await db.groupRow('Alpha'))!.organization, step.$3);
    }
    expect(await db.pendingExpensesForGroup('Alpha'), hasLength(1));
  });

  testWidgets('full swipes toggle organization without removing the group',
      (tester) async {
    final db = await seed();
    await pump(tester, db);
    for (final step in [
      (460.0, GroupOrganization.favorite),
      (460.0, GroupOrganization.active),
      (-460.0, GroupOrganization.archived),
      (-460.0, GroupOrganization.active),
    ]) {
      if (find.text('Alpha').evaluate().isEmpty) await openArchived(tester);
      final gesture =
          await tester.startGesture(tester.getCenter(find.text('Alpha')));
      await gesture.moveBy(Offset(step.$1.sign * 30, 0));
      await tester.pump();
      await gesture.moveBy(Offset(step.$1 - step.$1.sign * 30, 0));
      await tester.pump();
      await gesture.up();
      await tester.pumpAndSettle();
      expect((await db.groupRow('Alpha'))!.organization, step.$2);
      expect(find.byWidgetPredicate((w) => w is AlertDialog), findsNothing);
      expect(tester.takeException(), isNull);
    }
  });

  testWidgets('menus size to content with comfortable horizontal padding',
      (tester) async {
    final db = await seed();
    await pump(tester, db);
    final widths = <double>[];
    for (final organization in GroupOrganization.values) {
      await db.setGroupOrganization('Alpha', organization);
      await tester.pumpWidget(const SizedBox());
      await pump(tester, db);
      if (organization == GroupOrganization.archived) await openArchived(tester);
      await tester.longPress(find.text('Alpha'));
      await tester.pumpAndSettle();
      widths.add(tester.getSize(find.byType(PopupMenuItem<int>).first).width);
      for (final item in tester
          .widgetList<PopupMenuItem<int>>(find.byType(PopupMenuItem<int>))) {
        expect(item.padding, const EdgeInsets.symmetric(horizontal: 20));
      }
      await tester.tapAt(const Offset(790, 590));
      await tester.pumpAndSettle();
    }
    expect(widths.every((width) => width < 320), isTrue);
  });

  for (final platform in [TargetPlatform.android, TargetPlatform.iOS]) {
    testWidgets(
        'removal uses adaptive confirmation and cancel is safe on $platform',
        (tester) async {
      final db = await seed();
      await pump(tester, db, platform: platform);
      await action(tester, 'Alpha', 'Leave group');
      if (platform == TargetPlatform.iOS) {
        expect(find.byType(CupertinoAlertDialog), findsOneWidget);
        final remove = tester.widget<CupertinoDialogAction>(
            find.widgetWithText(CupertinoDialogAction, 'Leave'));
        expect(remove.isDestructiveAction, isTrue);
        await tester.tap(find.widgetWithText(CupertinoDialogAction, 'Cancel'));
      } else {
        expect(find.byWidgetPredicate((w) => w is AlertDialog), findsOneWidget);
        await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
      }
      await tester.pumpAndSettle();
      expect(await db.groupRow('Alpha'), isNotNull);
      await action(tester, 'Alpha', 'Leave group');
      await tester.tap(find.widgetWithText(
          platform == TargetPlatform.iOS ? CupertinoDialogAction : TextButton,
          'Leave'));
      await tester.pumpAndSettle();
      expect(await db.groupRow('Alpha'), isNull);
    });
  }

  testWidgets(
      'all archived groups remain visible with working unarchive actions',
      (tester) async {
    final db = await seed();
    for (final id in ['Alpha', 'Beta']) {
      await db.setGroupOrganization(id, GroupOrganization.archived);
    }
    await pump(tester, db);
    expect(find.text('Archived'), findsOneWidget);
    expect(find.text('Groups'), findsNothing);
    // Folded, with its count: two archived groups.
    expect(find.text('2'), findsOneWidget);
    expect(find.text('Alpha'), findsNothing);
    await openArchived(tester);
    expect(find.text('Alpha'), findsOneWidget);
    expect(find.text('Beta'), findsOneWidget);
    await action(tester, 'Alpha', 'Unarchive');
    expect(find.text('Groups'), findsOneWidget);
  });

  testWidgets('remove requires confirmation and cancel preserves group',
      (tester) async {
    final db = await seed();
    await pump(tester, db);
    await action(tester, 'Alpha', 'Leave group');
    expect(find.byWidgetPredicate((w) => w is AlertDialog), findsOneWidget);
    await tester.tap(find.widgetWithText(TextButton, 'Cancel'));
    await tester.pumpAndSettle();
    expect(await db.groupRow('Alpha'), isNotNull);
    await action(tester, 'Alpha', 'Leave group');
    await tester.tap(find.widgetWithText(TextButton, 'Leave'));
    await tester.pumpAndSettle();
    expect(await db.groupRow('Alpha'), isNull);
  });
  testWidgets('shared sort selection persists after screen recreation',
      (tester) async {
    final db = await seed();
    await pump(tester, db);
    expect(tester.getTopLeft(find.text('Beta')).dy,
        lessThan(tester.getTopLeft(find.text('Alpha')).dy));
    await tester.tap(find.byTooltip('Sort groups'));
    await tester.pumpAndSettle();
    await tester.tap(find.widgetWithText(PopupMenuItem<int>, 'Creation date'));
    await tester.pumpAndSettle();
    expect(await SettingsService().groupListSort(), 'created');
    expect(tester.getTopLeft(find.text('Alpha')).dy,
        lessThan(tester.getTopLeft(find.text('Beta')).dy));
    await tester.pumpWidget(const SizedBox());
    await tester.pumpAndSettle();
    await pump(tester, db);
    expect(tester.getTopLeft(find.text('Alpha')).dy,
        lessThan(tester.getTopLeft(find.text('Beta')).dy));
  });
  for (final locale in [
    const Locale('en'),
    const Locale('fr'),
    const Locale('zh')
  ]) {
    testWidgets('narrow layout with large text in $locale', (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.resetPhysicalSize);
      addTearDown(tester.view.resetDevicePixelRatio);
      final db = await seed();
      await db.cacheGroup(const Group(
          id: 'Alpha',
          name: 'A very long group name for our holiday together',
          currency: r'$',
          participants: [Participant(id: 'p', name: 'Person')]));
      await db.replaceServerExpenses('Alpha', [
        for (final year in [2025, 2026])
          Expense(
              id: '$year',
              groupId: 'Alpha',
              title: 'Trip',
              amountCents: 100,
              paidBy: 'p',
              paidFor: const [],
              date: DateTime(year, 12, 31)),
      ]);
      await pump(tester, db, locale: locale, scale: 1.5);
      expect(find.text(appName), findsOneWidget);
      expect(find.text(r'$'), findsNothing);
      expect(tester.takeException(), isNull);
    });
  }

  // #127: a favorite's receipts download ahead for offline.
  testWidgets('favoriting starts its receipts downloading; unfavoriting, archiving and '
      'removing stop them', (tester) async {
    final db = await seed();
    final downloads = _RecordingDownloader(db);
    ReceiptDownloader.use(downloads);
    await pump(tester, db);

    await action(tester, 'Alpha', 'Star');
    expect(downloads.calls, ['run Alpha https://example.test']);

    await action(tester, 'Alpha', 'Unstar');
    await action(tester, 'Beta', 'Star');
    await action(tester, 'Beta', 'Archive');
    expect(downloads.calls.skip(1),
        ['unfavorited Alpha', 'run Beta https://example.test', 'unfavorited Beta']);

    await action(tester, 'Alpha', 'Leave group');
    await tester.tap(find.widgetWithText(TextButton, 'Leave'));
    await tester.pumpAndSettle();
    expect(downloads.calls.last, 'removed Alpha');
  });
}

/// Records what the group list asks of the downloader (#127).
class _RecordingDownloader extends ReceiptDownloader {
  _RecordingDownloader(super.db);
  final calls = <String>[];

  @override
  Future<void> run(String groupId, SpliitClient client, {bool retry = false}) async =>
      calls.add('run $groupId ${client.baseUrl}${retry ? ' retry' : ''}');

  @override
  Future<void> unfavorited(String groupId) async => calls.add('unfavorited $groupId');

  @override
  void removed(String groupId) => calls.add('removed $groupId');
}
