import 'dart:async';
import 'dart:convert';
import 'package:connectivity_plus/connectivity_plus.dart';
import 'package:drift/native.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:godutch/app_name.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/main.dart' show goDutchAppBuilder;
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/models/group_organization.dart';
import 'package:godutch/screens/activity_screen.dart';
import 'package:godutch/screens/balances_screen.dart';
import 'package:godutch/screens/expense_search_screen.dart';
import 'package:godutch/widgets/expense_list.dart';
import 'package:godutch/screens/group_screen.dart';
import 'package:godutch/screens/group_settings_screen.dart';
import 'package:godutch/screens/stats_screen.dart';
import 'package:godutch/services/settings_service.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/grouped_section.dart';
import 'package:godutch/widgets/category_icon.dart';
import '../support/error_log.dart';


/// The expense details' top bar icon buttons (Retry, Discard), by their
/// tooltip: still there while one shows a spinner.
Finder actionButton(String tooltip) =>
    find.ancestor(of: find.byTooltip(tooltip), matching: find.byType(IconButton));

/// The labelled Edit action at the bottom of the details sheet.
Finder editButton() => find.descendant(
    of: find.byType(BottomSheet), matching: find.widgetWithText(FilledButton, 'Edit'));

/// The sheet's overflow menu button, and its Delete entry: the labelled
/// actions are at the bottom now (#226).
Finder moreButton() => find.ancestor(
    of: find.byTooltip('Group actions'), matching: find.byType(IconButton));

Future<void> tapDeleteInSheet(WidgetTester tester) async {
  await tester.tap(find.descendant(of: find.byType(BottomSheet), matching: moreButton()));
  await tester.pumpAndSettle();
  await tester.tap(find.text('Delete').last);
  await tester.pumpAndSettle();
}

void main() {
  // GroupScreen's _resolveActiveUser awaits
  // SettingsService.defaultActiveUserName() -> SharedPreferences.
  // getInstance(); without this it hangs forever in a widget test.
  // "Ken" auto-matches every group here, so the one-time "Who are you?"
  // prompt (issue #85, tested in group_screen_active_user_test.dart)
  // stays out of the way.
  SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});

  // Every request throws, simulating no connectivity -- matches what a
  // real network failure looks like to SpliitClient's callers.
  SpliitClient offlineClient() => SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );

  // Regression test for the headline bug found 2026-09-16: before the
  // Groups table was actually wired up, _group only ever came from a
  // live fetchGroup() call in _refresh(), which throws when offline --
  // so a cold offline start left the add button permanently disabled,
  // with no way to recover, even though the expense list loaded fine
  // from its own (already-working) cache.
  testWidgets(
    'add button is enabled on a cold offline start, as long as the group '
    'was cached from an earlier successful fetch',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      await db.cacheGroup(const Group(
        id: 'g1',
        name: 'Banff Trip',
        currency: '\$',
        participants: [Participant(id: 'p1', name: 'Ken')],
      ));

      final client = offlineClient();
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      final fab = tester.widget<FloatingActionButton>(find.byType(FloatingActionButton));
      expect(fab.onPressed, isNotNull);
      // Drift's watch() stream (issue #47) schedules an internal
      // debounce/reconnect Timer when a subscriber cancels, which
      // happens when this widget is disposed. flutter_test's automatic
      // end-of-test teardown doesn't give that Timer a chance to fire
      // before its "no pending timers" invariant check, so we force
      // disposal ourselves here and pump once more to drain it.
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    },
  );

  testWidgets(
    'no add button offline when nothing has ever been cached',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      final client = offlineClient();
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      expect(find.byType(FloatingActionButton), findsNothing);
      // No group name yet: the title falls back to the app's name (#105).
      expect(find.widgetWithText(AppBar, appName), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    },
  );

  testWidgets(
    'a long group name is set a little smaller in the title bar, and scrolls rather than cut off',
    (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);

      const name =
          'The Banff Trip with everyone from the office and all of their partners, dogs included';
      await db.cacheGroup(const Group(
        id: 'g1',
        name: name,
        currency: '\$',
        participants: [Participant(id: 'p1', name: 'Ken')],
      ));

      final client = offlineClient();
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      // Not pumpAndSettle: a title that scrolls is meant never to settle.
      for (var i = 0; i < 10; i++) {
        await tester.pump(const Duration(milliseconds: 20));
      }

      final title = find.descendant(of: find.byType(AppBar), matching: find.text(name));
      // 20 rather than Material's 22, so more of the name fits before it
      // starts over.
      expect(tester.widget<Text>(title.first).style?.fontSize, 20);
      // Drawn twice and travelling, rather than ending in an ellipsis.
      expect(title, findsNWidgets(2));

      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    },
  );

  // Issue #90: a tap opens the details sheet; editing (issue #17) is an
  // explicit action inside it.
  group('tap to view, then edit (issues #17, #90)', () {
    const cachedGroup = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    );

    // Read in full already (#237), so viewing it needs nothing more.
    Expense syncedExpense() => Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Coffee',
          amountCents: 500,
          paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
          date: DateTime.utc(2026, 9, 16),
          detailsFetchedAt: DateTime(2026, 10, 1),
        );

    testWidgets('tapping a synced expense shows its details; Edit fetches it fresh and opens the form',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await db.replaceServerExpenses('g1', [syncedExpense()]);

      var fetches = 0;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.toString().contains('groups.expenses.get')) {
            fetches++;
            return http.Response(
              '[{"result":{"data":{"json":{"expense":{'
              '"id":"e1","title":"Coffee","amount":500,"paidBy":"p1",'
              '"paidFor":[{"participant":"p1","shares":1}],"splitMode":"EVENLY",'
              '"category":0,"notes":"","expenseDate":"2026-09-16T00:00:00.000Z",'
              '"isReimbursement":false}}}}}]',
              200,
            );
          }
          throw http.ClientException('offline'); // fetchGroup/fetchExpenses -- _refresh falls back to cache
        }),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Coffee'));
      await tester.pumpAndSettle();

      // Viewing reads the cache: nothing fetched yet, no edit form.
      expect(find.byType(BottomSheet), findsOneWidget);
      expect(fetches, 0);
      expect(find.text('Edit expense'), findsNothing);

      await tester.tap(editButton());
      await tester.pumpAndSettle();

      expect(fetches, 1);
      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Edit expense'), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('offline, the details still show and Edit explains itself inside the sheet',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await db.replaceServerExpenses('g1', [syncedExpense()]);

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        // What the http client actually throws with no connection, which
        // the shared policy (#119) reads as a connection problem.
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Coffee'));
      await tester.pumpAndSettle();
      expect(find.byType(BottomSheet), findsOneWidget);

      await tester.tap(editButton());
      await tester.pumpAndSettle();

      expect(find.text('Edit expense'), findsNothing);
      // Inside the sheet, not a SnackBar hidden behind it.
      expect(
          find.descendant(
              of: find.byType(BottomSheet),
              matching: find.text('Editing an expense needs a connection.')),
          findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a still-pending (not yet synced) expense opens its details, without Edit',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await db.insertPending(Expense(
        id: 'local-1',
        groupId: 'g1',
        title: 'Snacks',
        amountCents: 300,
        paidBy: 'p1',
        paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
        date: DateTime.utc(2026, 9, 16),
        pending: true,
      ));

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Snacks'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsOneWidget);
      expect(find.text('Waiting to sync'), findsOneWidget);
      expect(editButton(), findsNothing);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    // Issue #90 part 2: Delete, end to end through the list.
    String groupJson() =>
        '[{"result":{"data":{"json":{"group":{"id":"g1","name":"Banff Trip",'
        '"currency":"\$","participants":[{"id":"p1","name":"Ken"}]}}}}}]';
    String listJson(List<String> titles) => '[{"result":{"data":{"json":{"expenses":['
        '${titles.map((t) => '{"id":"$t","title":"$t","amount":500,"paidBy":"p1",'
            '"paidFor":[{"participant":"p1","shares":1}],"splitMode":"EVENLY","category":0,'
            '"notes":"","expenseDate":"2026-09-16T00:00:00.000Z","isReimbursement":false}').join(',')}'
        '],"hasMore":false}}}}]';
    Expense cached(String id) => Expense(
          id: id,
          groupId: 'g1',
          title: id,
          amountCents: 500,
          paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
          date: DateTime.utc(2026, 9, 16),
        );

    Future<void> deleteFromList(WidgetTester tester, String title) async {
      await tester.tap(find.text(title));
      await tester.pumpAndSettle();
      await tapDeleteInSheet(tester);
      await tester.tap(find.descendant(
          of: find.byWidgetPredicate((w) => w is AlertDialog), matching: find.text('Delete')));
      await tester.pumpAndSettle();
    }

    testWidgets('Delete removes it from the list even when the refresh after fails',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await db.replaceServerExpenses('g1', [cached('Coffee'), cached('Tea')]);
      http.Request? deleted;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.toString().contains('groups.expenses.delete')) {
            deleted = req;
            return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
          }
          throw http.ClientException('offline'); // every refresh fails
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(
            client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await deleteFromList(tester, 'Coffee');

      expect((jsonDecode(deleted!.body) as Map)['0']['json'],
          {'groupId': 'g1', 'expenseId': 'Coffee'});
      expect(find.text('Coffee'), findsNothing);
      expect(find.text('Tea'), findsOneWidget);
      expect((await db.expensesForGroup('g1')).map((e) => e.id), ['Tea']);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a refresh already in flight when the delete lands does not bring it back',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await db.replaceServerExpenses('g1', [cached('Coffee'), cached('Tea')]);
      final staleList = Completer<http.Response>();
      var lists = 0;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('groups.expenses.delete')) {
            return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
          }
          if (url.contains('groups.expenses.list')) {
            lists++;
            // The first refresh fetched before the delete: held, then
            // answers with the old list.
            if (lists == 1) return staleList.future;
            return http.Response(listJson(['Tea']), 200);
          }
          if (url.contains('groups.get')) return http.Response(groupJson(), 200);
          throw http.ClientException('offline');
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(
            client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();
      expect(lists, 1); // the startup refresh is waiting on its list

      await deleteFromList(tester, 'Coffee');
      // The delete's own refresh waits for the one running, rather than
      // running alongside it (PR #308 review).
      expect(lists, 1);

      staleList.complete(http.Response(listJson(['Coffee', 'Tea']), 200));
      await tester.pumpAndSettle();
      expect(lists, 2); // then came and went

      expect(find.text('Coffee'), findsNothing);
      expect((await db.expensesForGroup('g1')).map((e) => e.id), ['Tea']);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });

  // Issue #44's retry/delete, folded into the details sheet (issue #90).
  group('sync failure retry/discard (issues #44, #90)', () {
    const cachedGroup = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    );

    Expense pendingExpense() => Expense(
          id: 'local-1',
          groupId: 'g1',
          title: 'Snacks',
          amountCents: 300,
          paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
          date: DateTime.utc(2026, 9, 16),
          pending: true,
        );

    // A row only ever becomes syncFailed the way the outbox itself sets
    // it -- via AppDatabase.recordSyncFailure, called from
    // Outbox.flush() -- never by constructing an Expense with
    // syncFailed already set: insertPending's own toCompanion()
    // deliberately doesn't forward that field (or lastError), since a
    // freshly-queued offline add can never have failed a sync attempt
    // yet. Seeding it this way exercises the exact same path
    // production code takes.
    Future<void> insertFailedExpense(AppDatabase db) async {
      await db.insertPending(pendingExpense());
      await db.recordSyncFailure(
        id: 'local-1',
        error: "SpliitApiException(400): participant doesn't exist",
        retryCount: 1,
        failed: true,
      );
    }

    testWidgets('a sync-failed expense shows an error badge instead of "syncing…"',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await insertFailedExpense(db);

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        // Offline: the screen's refresh and the form's categories are
        // attempted, and fall back as they do without a connection.
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      expect(find.text('sync failed'), findsOneWidget);
      expect(find.text('syncing…'), findsNothing);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a sync-failed expense opens its details with the error, Retry and Discard',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await insertFailedExpense(db);

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        // Offline: the screen's refresh and the form's categories are
        // attempted, and fall back as they do without a connection.
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Snacks'));
      await tester.pumpAndSettle();

      expect(find.text('Sync failed'), findsOneWidget);
      expect(actionButton('Retry'), findsOneWidget);
      expect(actionButton('Discard'), findsOneWidget);
      // Deliberately no Edit: it never reached the server, and this app
      // is view+add only offline, never offline edit.
      expect(editButton(), findsNothing);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('Retry re-queues the expense and a subsequent flush can sync it',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await insertFailedExpense(db);

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.toString().contains('expenses.create')) {
            return http.Response('[{"result":{"data":{"json":{"expenseId":"server-1"}}}}]', 200);
          }
          // groups.get / groups.expenses.list follow-up refresh.
          throw http.ClientException('offline');
        }),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Snacks'));
      await tester.pumpAndSettle();
      await tester.tap(actionButton('Retry'));
      await tester.pumpAndSettle();
      // Retry requeues; the flush it triggers is real async database work,
      // which pumpAndSettle doesn't wait for. Run it to completion.
      await tester.runAsync(outbox.flush);
      await tester.pumpAndSettle();

      expect(find.text('sync failed'), findsNothing);
      final rows = await db.expensesForGroup('g1');
      expect(rows.single.id, 'server-1');
      expect(rows.single.pending, isFalse);
      expect(rows.single.syncFailed, isFalse);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('Discard removes the sync-failed expense from the list and the local db',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(cachedGroup);
      await insertFailedExpense(db);

      final client = SpliitClient(
        baseUrl: 'https://example.test',
        // Offline: the screen's refresh and the form's categories are
        // attempted, and fall back as they do without a connection.
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');

      await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      await tester.tap(find.text('Snacks'));
      await tester.pumpAndSettle();
      await tester.tap(actionButton('Discard'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'Discard'));
      await tester.pumpAndSettle();

      expect(find.byType(BottomSheet), findsNothing);
      expect(find.text('Snacks'), findsNothing);
      expect(await db.expensesForGroup('g1'), isEmpty);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });

  // Regression coverage for issue #28: each expense row leads with its
  // category's icon (a banknote here, since this synced expense has no
  // category set and the offline test client never resolves a real
  // categories.list -- see _categoryFor/_loadCategories in
  // group_screen.dart).
  testWidgets('an expense row shows a leading category icon', (tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(const Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    ));
    await db.replaceServerExpenses('g1', [
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Coffee',
        amountCents: 500,
        paidBy: 'p1',
        paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
        date: DateTime.utc(2026, 9, 16),
      ),
    ]);

    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
    ));
    await tester.pumpAndSettle();

    expect(
      find.descendant(
        of: find.widgetWithText(ListTile, 'Coffee'),
        matching: find.byType(CategoryIconGlyph),
      ),
      findsOneWidget,
    );
    // See the first test above for why. (issue #47)
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });

  /// Taps the bar tab with the given name: its destination is the one whose
  /// label is that tab's text.
  Future<void> tapBar(WidgetTester tester, String tab) async {
    const labels = {
      'expenses': 'Expenses',
      'balances': 'Balances',
      'activity': 'Activity',
      'members': 'Members',
      'more': 'More',
    };
    final label = labels[tab]!;
    final destination = tester
        .widgetList<NavigationDestination>(find.byType(NavigationDestination))
        .where((d) => d.label == label);
    expect(destination.length, 1, reason: 'bar tab $tab');
    await tester.tap(find.byTooltip(label));
  }

  /// Opens "More" from the bottom bar.
  Future<void> openMore(WidgetTester tester) async {
    await tapBar(tester, 'more');
    await tester.pumpAndSettle();
  }

  /// Opens Stats, which doesn't fit the default bar, from "More".
  Future<void> openStatsFromMore(WidgetTester tester) async {
    await openMore(tester);
    await tester.tap(find.text('Stats'));
    await tester.pumpAndSettle();
  }

  group('bottom-nav tabs (issue #38)', () {
    const cachedGroup = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    );

    Future<void> pumpGroupScreen(WidgetTester tester, AppDatabase db, {ThemeData? theme}) async {
      await db.cacheGroup(cachedGroup);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      final outbox = Outbox(db, client, groupId: 'g1');
      await tester.pumpWidget(MaterialApp(
      theme: theme,
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();
    }

    testWidgets('shows the four tabs in the bottom nav bar (#197)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      // The first four of the account's tabs (the web's default order:
      // expenses, balances, activity, members) and "More".
      expect(find.byType(NavigationDestination), findsNWidgets(5));
      for (final label in ['Expenses', 'Balances', 'Activity', 'Members', 'More']) {
        expect(find.text(label), findsOneWidget, reason: label);
      }
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('the bar is a card, its selected tab on a tint of the accent (#215)',
        (tester) async {
      for (final theme in [goDutchLightTheme, goDutchDarkTheme]) {
        final db = AppDatabase(NativeDatabase.memory());
        await pumpGroupScreen(tester, db, theme: theme);
        final reason = '${theme.brightness}';
        final bar = tester.widget<Material>(find.ancestor(
            of: find.byType(NavigationBar),
            matching: find.byWidgetPredicate((w) => w is Material && w.shape is StadiumBorder)));
        final card = GroupedSection.cardColor(tester.element(find.byType(NavigationBar)));
        expect(bar.color, card, reason: reason);

        final indicator = tester.widget<NavigationIndicator>(find.byType(NavigationIndicator).first);
        expect(indicator.color, theme.colorScheme.primaryContainer, reason: reason);
        final selected = IconTheme.of(tester.element(find.byIcon(Icons.receipt_long)));
        expect(selected.color, theme.colorScheme.onPrimaryContainer, reason: reason);

        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
        await db.close();
      }
    });

    testWidgets('the list stops above the floating bar (#197, #198 review)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.replaceServerExpenses('g1', [
        Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Dinner',
          amountCents: 500,
          paidBy: 'p1',
          paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
          date: DateTime(2026, 9, 16),
        ),
      ]);
      await pumpGroupScreen(tester, db);

      final barTop = tester.getTopLeft(find.byType(NavigationBar)).dy;
      final list = find.descendant(of: find.byType(ExpenseDateList), matching: find.byType(ListView));
      expect(tester.getRect(list).bottom, barTop - 12);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('the add button only shows on the Expenses tab; search is in the top bar on every tab',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      final searchInAppBar =
          find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.search));
      expect(find.byType(FloatingActionButton), findsOneWidget);
      expect(find.byIcon(Icons.search), findsOneWidget);
      expect(searchInAppBar, findsOneWidget);

      for (final tab in ['balances', 'activity', 'members']) {
        await tapBar(tester, tab);
        await tester.pumpAndSettle();

        expect(find.byType(FloatingActionButton), findsNothing);
        expect(find.byIcon(Icons.search), findsOneWidget);
        expect(searchInAppBar, findsOneWidget);
      }
      await openStatsFromMore(tester);
      expect(find.byType(FloatingActionButton), findsNothing);
      expect(find.byIcon(Icons.search), findsOneWidget);
      expect(searchInAppBar, findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('tapping Balance shows BalancesScreen embedded, without pushing a new route',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      await tapBar(tester, 'balances');
      await tester.pumpAndSettle();

      expect(find.byType(BalancesScreen), findsOneWidget);
      // Embedded (not pushed): still just the one GroupScreen AppBar
      // titled with the group's name, not a second "Balances" AppBar.
      expect(find.widgetWithText(AppBar, 'Balances'), findsNothing);
      expect(find.text('Banff Trip'), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('tapping Stats shows StatsScreen embedded, without pushing a new route',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      // Stats doesn't fit the default bar: it's in More, and opens here.
      await openStatsFromMore(tester);

      expect(find.byType(StatsScreen), findsOneWidget);
      expect(find.text('Banff Trip'), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('tapping Activities shows ActivityScreen embedded, without pushing a new route',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      await tapBar(tester, 'activity');
      await tester.pumpAndSettle();

      expect(find.byType(ActivityScreen), findsOneWidget);
      expect(find.text('Banff Trip'), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('the search button opens search; Back returns to the Expenses tab (#39)',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      expect(find.byType(ExpenseSearchScreen), findsOneWidget);
      expect(find.text('Search this group'), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(ExpenseSearchScreen), findsNothing);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('the search button opens search from another tab too, and Back keeps that tab (#39, #84)',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      await openStatsFromMore(tester);
      await tester.tap(find.byIcon(Icons.search));
      await tester.pumpAndSettle();

      expect(find.byType(ExpenseSearchScreen), findsOneWidget);

      await tester.pageBack();
      await tester.pumpAndSettle();

      expect(find.byType(StatsScreen), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    // Issue #3: a ⋯ menu in place of the settings button, like spliit-ios.
    Future<List<(Uri, String?)>> pumpWithShare(WidgetTester tester, AppDatabase db,
        {bool cacheGroup = true}) async {
      if (cacheGroup) await db.cacheGroup(cachedGroup);
      final shared = <(Uri, String?)>[];
      final invite = Uri.parse('https://spliit.cloud/groups/g1?invite=abcdefghijklmnop1234');
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          if (req.url.path.endsWith('invitations.createSharedLink')) {
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {
                          'invitationId': 'i1',
                          'inviteUrl': invite.toString(),
                        },
                      },
                    },
                  },
                ]),
                200);
          }
          if (req.url.path.endsWith('invitations.list')) {
            return http.Response(
                '[{"result":{"data":{"json":{"invitations":[]}}}}]', 200);
          }
          throw http.ClientException('offline');
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(
          client: client,
          db: db,
          outbox: Outbox(db, client, groupId: 'g1'),
          groupId: 'g1',
          shareLink: (link, subject) async => shared.add((link, subject)),
        ),
      ));
      await tester.pumpAndSettle();
      return shared;
    }

    testWidgets('the top bar has a ⋯ menu with Group settings and Share group (#3)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpWithShare(tester, db);

      // The group's actions are in More now, not behind a ⋯ in the top bar.
      expect(find.descendant(of: find.byType(AppBar), matching: find.byIcon(Icons.settings_outlined)),
          findsNothing);
      expect(find.byTooltip('Group actions'), findsNothing);
      await openMore(tester);
      expect(find.text('Group settings'), findsOneWidget);
      expect(find.text('Share link'), findsOneWidget);

      await tester.tap(find.text('Group settings'));
      await tester.pumpAndSettle();
      expect(find.byType(GroupSettingsScreen), findsOneWidget);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('Share group shares a Cloud invite link with the group name (#3)',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final shared = await pumpWithShare(tester, db);

      await openMore(tester);
      await tester.tap(find.text('Share link'));
      await tester.pumpAndSettle();

      expect(shared, [
        (Uri.parse('https://spliit.cloud/groups/g1?invite=abcdefghijklmnop1234'), 'Banff Trip')
      ]);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('before the group has ever loaded, settings is disabled but sharing still works (#3)',
        (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      final shared = await pumpWithShare(tester, db, cacheGroup: false);

      // Without a group there's no More sheet to open: the bar's items do
      // nothing yet (the web hides the bar's overflow entirely).
      await tapBar(tester, 'more');
      await tester.pumpAndSettle();
      expect(find.text('Settings'), findsNothing);
      expect(find.text('Share link'), findsNothing);
      expect(shared, isEmpty);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    // Whether the bar draws its labels: its destinations show their names when
    // they fit, and hide them (the names stay as each tab's tooltip) when not.
    bool labelsShown(WidgetTester tester) =>
        tester.widget<NavigationBar>(find.byType(NavigationBar)).labelBehavior ==
        NavigationDestinationLabelBehavior.alwaysShow;

    testWidgets('tab labels show when they fit (#84)', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      expect(labelsShown(tester), isTrue);
      final labels = [
        for (final d in tester.widgetList<NavigationDestination>(find.byType(NavigationDestination)))
          d.label,
      ];
      expect(labels, ['Expenses', 'Balances', 'Activity', 'Members', 'More']);
      expect(tester.getSize(find.byType(NavigationBar)).height, 68,
          reason: 'the bottom bar must stay at its own height, not take over the screen');
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('tab labels hide, but stay as tooltips, when a label is too wide for its tab (#84)',
        (tester) async {
      tester.view.physicalSize = const Size(260, 800);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      expect(labelsShown(tester), isFalse);
      // Every tab stays by its icon, with its name as the tooltip and the
      // label a screen reader hears.
      for (final label in ['Expenses', 'Balances', 'Activity', 'Members', 'More']) {
        expect(find.byTooltip(label), findsOneWidget, reason: label);
      }
      await tester.tap(find.byTooltip('Balances'));
      await tester.pumpAndSettle();
      expect(find.byType(BalancesScreen), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('on iPhone the bar sits lower in the home indicator inset; on Android, on it (#198 review)',
        (tester) async {
      tester.view.physicalSize = const Size(400, 800);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(bottom: 34);
      addTearDown(tester.view.reset);
      for (final (platform, gap) in [(TargetPlatform.iOS, 20.0), (TargetPlatform.android, 34.0)]) {
        debugDefaultTargetPlatformOverride = platform;
        final db = AppDatabase(NativeDatabase.memory());
        await pumpGroupScreen(tester, db);
        final bar = tester.getRect(find.ancestor(
            of: find.byType(NavigationBar),
            matching: find.byWidgetPredicate((w) => w is Material && w.shape is StadiumBorder)));
        expect(800 - bar.bottom, gap, reason: '$platform');
        await tester.pumpWidget(const SizedBox.shrink());
        await tester.pump(const Duration(milliseconds: 1));
        await db.close();
      }
      debugDefaultTargetPlatformOverride = null;
    });

    // Landscape on a phone with a side cutout and a home indicator.
    void useLandscapeWithInsets(WidgetTester tester) {
      tester.view.physicalSize = const Size(844, 390);
      tester.view.devicePixelRatio = 1;
      tester.view.padding = const FakeViewPadding(left: 47, right: 47, bottom: 21);
      addTearDown(tester.view.reset);
    }

    Future<void> pumpWithBuilder(WidgetTester tester, AppDatabase db,
        {Locale locale = const Locale('en'), TransitionBuilder? builder}) async {
      await db.cacheGroup(cachedGroup);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => throw http.ClientException('offline')),
      );
      await tester.pumpWidget(MaterialApp(
        locale: locale,
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: builder,
        home: GroupScreen(
            client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();
    }

    void expectBottomBarInsideSafeArea(WidgetTester tester) {
      final bar = tester.getRect(find.ancestor(
          of: find.byType(NavigationBar),
          matching: find.byWidgetPredicate((w) => w is Material && w.shape is StadiumBorder)));
      expect(bar.left, 47 + 16, reason: 'the bar floats 16 off the safe edge, not doubly inset');
      expect(bar.right, 844 - 47 - 16);
      expect(bar.bottom, 390 - 21);
    }

    testWidgets('the whole bottom bar stays inside safe-area insets (#84 review)',
        (tester) async {
      useLandscapeWithInsets(tester);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpWithBuilder(tester, db);

      expectBottomBarInsideSafeArea(tester);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('inside the app-wide SafeArea too, the insets are not applied twice (#84 review)',
        (tester) async {
      useLandscapeWithInsets(tester);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpWithBuilder(tester, db, builder: goDutchAppBuilder);

      expectBottomBarInsideSafeArea(tester);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('French at double text size on a narrow phone hides labels without overflowing (#84 review)',
        (tester) async {
      tester.view.physicalSize = const Size(360, 800);
      tester.view.devicePixelRatio = 1;
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.view.reset);
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpWithBuilder(tester, db, locale: const Locale('fr'));

      expect(tester.takeException(), isNull);
      expect(labelsShown(tester), isFalse);
      for (final label in ['Dépenses', 'Soldes', 'Activité', 'Membres', 'Plus']) {
        expect(find.byTooltip(label), findsOneWidget, reason: label);
      }
      expect(tester.getRect(find.byIcon(Icons.search)).right, lessThanOrEqualTo(360));
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('switching back to Expenses shows the expense list again', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await pumpGroupScreen(tester, db);

      await openStatsFromMore(tester);
      expect(find.byType(StatsScreen), findsOneWidget);

      await tapBar(tester, 'expenses');
      await tester.pumpAndSettle();

      expect(find.byType(StatsScreen), findsNothing);
      expect(find.byType(FloatingActionButton), findsOneWidget);
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });

  group('date sections (issue #88)', () {
    // Relative to the real today, so each lands in the same section
    // whatever day the tests run.
    Expense dated(String title, DateTime date) => Expense(
        id: title,
        groupId: 'g1',
        title: title,
        amountCents: 100,
        paidBy: 'p1',
        paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
        date: date);

    testWidgets('expenses sit under their date headings, in display order', (tester) async {
      final semantics = tester.ensureSemantics();
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(const Group(
          id: 'g1', name: 'Banff Trip', currency: '\$', participants: [Participant(id: 'p1', name: 'Ken')]));
      final now = DateTime.now();
      await db.replaceServerExpenses('g1', [
        dated('Long ago', DateTime(now.year - 3, 1, 1)),
        dated('Tomorrow', DateTime(now.year, now.month, now.day + 1)),
        dated('Today', DateTime(now.year, now.month, now.day)),
      ]);
      final client = offlineClient();
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      double top(String text) => tester.getTopLeft(find.text(text)).dy;
      final order = ['Upcoming', 'Tomorrow', 'This week', 'Today', 'Older', 'Long ago'];
      for (var i = 1; i < order.length; i++) {
        expect(top(order[i]), greaterThan(top(order[i - 1])), reason: '${order[i]} after ${order[i - 1]}');
      }
      expect(find.text('Earlier this month'), findsNothing, reason: 'empty sections are skipped');
      // Read as a heading, in its natural case.
      expect(find.bySemanticsLabel('This week'), findsOneWidget);
      semantics.dispose();
      // See the first test above for why. (issue #47)
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });

  // Kenneth, testing #124 in airplane mode: reconnecting after leaving a
  // group ran its sync and refresh on a closed screen ("Null check
  // operator used on a null value" in setState).
  group('after the group screen closes', () {
    Future<(AppDatabase, StreamController<List<ConnectivityResult>>)> open(WidgetTester tester,
        SpliitClient client) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.runAsync(() => db.cacheGroup(const Group(
            id: 'g1',
            name: 'Banff Trip',
            currency: '\$',
            participants: [Participant(id: 'p1', name: 'Ken')],
          )));
      final changes = StreamController<List<ConnectivityResult>>.broadcast();
      addTearDown(changes.close);
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(
            client: client,
            db: db,
            outbox: Outbox(db, client, groupId: 'g1'),
            groupId: 'g1',
            connectivityChanges: changes.stream),
      ));
      await tester.pumpAndSettle();
      return (db, changes);
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    testWidgets('reconnecting doesn\'t reach it: it stopped listening', (tester) async {
      final (_, changes) = await open(tester, offlineClient());
      expect(changes.hasListener, isTrue);

      await close(tester);

      expect(changes.hasListener, isFalse);
    });

    testWidgets('a sync that finishes after it closed doesn\'t refresh it', (tester) async {
      final syncing = Completer<void>();
      final client = SpliitClient(
          baseUrl: 'https://example.test',
          httpClient: MockClient((req) async {
            if (req.url.path.endsWith('groups.expenses.create')) {
              await syncing.future;
              return http.Response('[{"result":{"data":{"json":{"expenseId":"s1"}}}}]', 200);
            }
            throw http.ClientException('offline');
          }));
      final (db, changes) = await open(tester, client);
      await tester.runAsync(() => db.insertPending(Expense(
            id: 'local-1',
            groupId: 'g1',
            title: 'Coffee',
            amountCents: 500,
            paidBy: 'p1',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
            date: DateTime.utc(2026, 9, 27),
            pending: true,
          )));

      // Back online: a sync starts, and the screen closes while it runs.
      changes.add([ConnectivityResult.wifi]);
      await tester.pump();
      await close(tester);
      syncing.complete();
      await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
      await tester.pump();

      expect(tester.takeException(), isNull);
    });
  });

  // #301: one rule. While a group is open and the app in the foreground,
  // it refreshes once its last refresh is older than the setting's
  // interval: on opening, on resuming, and by a timer meanwhile.
  group('auto refresh (#301)', () {
    const cachedGroup = Group(
      id: 'g1',
      name: 'Banff Trip',
      currency: '\$',
      participants: [Participant(id: 'p1', name: 'Ken')],
    );
    const groupJson = '[{"result":{"data":{"json":{"group":{"id":"g1","name":"Banff Trip",'
        '"currency":"\$","participants":[{"id":"p1","name":"Ken"}]}}}}}]';
    const listJson = '[{"result":{"data":{"json":{"expenses":[],"hasMore":false}}}}]';

    late int refreshes;
    SpliitClient countingClient() => SpliitClient(
          baseUrl: 'https://example.test',
          httpClient: MockClient((req) async {
            final url = req.url.toString();
            if (url.contains('groups.get')) {
              refreshes++;
              return http.Response(groupJson, 200);
            }
            if (url.contains('groups.expenses.list')) return http.Response(listJson, 200);
            throw http.ClientException('offline');
          }),
        );

    setUp(() {
      refreshes = 0;
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
    });

    Future<AppDatabase> open(WidgetTester tester,
        {Duration? refreshedAgo, GroupOrganization? organization}) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await tester.runAsync(() async {
        await db.cacheGroup(cachedGroup);
        if (refreshedAgo != null) {
          await db.setGroupRefreshed('g1', at: DateTime.now().subtract(refreshedAgo));
        }
        if (organization != null) await db.setGroupOrganization('g1', organization);
      });
      final client = countingClient();
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'g1'), groupId: 'g1'),
      ));
      await tester.pumpAndSettle();
      return db;
    }

    Future<void> close(WidgetTester tester) async {
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    }

    testWidgets('never refreshed: refreshes on opening, and remembers when', (tester) async {
      final db = await open(tester);

      expect(refreshes, 1);
      expect((await tester.runAsync(() => db.groupRow('g1')))!.refreshedAt, isNotNull);
      await close(tester);
    });

    testWidgets('refreshed a minute ago: not on opening, but when the 10 minutes are up', (tester) async {
      await open(tester, refreshedAgo: const Duration(minutes: 1));
      expect(refreshes, 0);
      expect(find.byType(CircularProgressIndicator), findsNothing);

      await tester.pump(const Duration(minutes: 8));
      expect(refreshes, 0);
      await tester.pump(const Duration(minutes: 1, seconds: 1));
      await tester.pumpAndSettle();
      expect(refreshes, 1);

      // And again a whole interval after that one.
      await tester.pump(const Duration(minutes: 10));
      await tester.pumpAndSettle();
      expect(refreshes, 2);
      await close(tester);
    });

    testWidgets('stale: refreshes on opening', (tester) async {
      await open(tester, refreshedAgo: const Duration(minutes: 11));

      expect(refreshes, 1);
      await close(tester);
    });

    testWidgets('the setting\'s interval', (tester) async {
      await SettingsService().setAutoRefresh(AutoRefresh.minutes30);
      await open(tester, refreshedAgo: const Duration(minutes: 11));
      expect(refreshes, 0);

      await tester.pump(const Duration(minutes: 19, seconds: 1));
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      await close(tester);
    });

    testWidgets('off: never on its own', (tester) async {
      await SettingsService().setAutoRefresh(AutoRefresh.off);
      await open(tester, refreshedAgo: const Duration(hours: 2));
      await tester.pump(const Duration(hours: 2));
      await tester.pumpAndSettle();

      expect(refreshes, 0);
      await close(tester);
    });

    testWidgets('archived: never on its own, only by hand', (tester) async {
      await open(tester, organization: GroupOrganization.archived);
      await tester.pump(const Duration(hours: 2));
      await tester.pumpAndSettle();
      expect(refreshes, 0);

      await tester.fling(find.byType(Scrollable).first, const Offset(0, 400), 1000);
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      await close(tester);
    });

    testWidgets('in the background: stops; back: refreshes if it\'s due by then', (tester) async {
      final db = await open(tester, refreshedAgo: const Duration(minutes: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.paused);
      await tester.pump(const Duration(minutes: 30));
      await tester.pumpAndSettle();
      expect(refreshes, 0);

      // Back hours later, by the clock.
      await tester.runAsync(
          () => db.setGroupRefreshed('g1', at: DateTime.now().subtract(const Duration(hours: 3))));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.hidden);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      await close(tester);
    });

    // PR #308 review (Ezra): one sync at a time; triggers while one runs
    // join it rather than each reading the whole list.
    group('while a sync is sending', () {
      // [offline]: the held send fails, as one started without a network
      // does, and the next goes through.
      Future<(Completer<void>, StreamController<List<ConnectivityResult>>)> openSending(
          WidgetTester tester, {bool offline = false}) async {
        final sending = Completer<void>();
        var sends = 0;
        final client = SpliitClient(
          baseUrl: 'https://example.test',
          httpClient: MockClient((req) async {
            final url = req.url.toString();
            if (url.contains('groups.expenses.create')) {
              if (sends++ == 0) {
                await sending.future;
                if (offline) throw http.ClientException('offline');
              }
              return http.Response('[{"result":{"data":{"json":{"expenseId":"s1"}}}}]', 200);
            }
            if (url.contains('groups.get')) {
              refreshes++;
              return http.Response(groupJson, 200);
            }
            if (url.contains('groups.expenses.list')) return http.Response(listJson, 200);
            throw http.ClientException('offline');
          }),
        );
        final db = AppDatabase(NativeDatabase.memory());
        addTearDown(db.close);
        await tester.runAsync(() async {
          await db.cacheGroup(cachedGroup);
          await db.insertPending(Expense(
            id: 'local-1',
            groupId: 'g1',
            title: 'Coffee',
            amountCents: 500,
            paidBy: 'p1',
            paidFor: const [ExpenseShare(participantId: 'p1', shares: 1)],
            date: DateTime.utc(2026, 9, 27),
            pending: true,
          ));
        });
        final changes = StreamController<List<ConnectivityResult>>.broadcast();
        addTearDown(changes.close);
        await tester.pumpWidget(MaterialApp(
          locale: const Locale('en'),
          localizationsDelegates: AppLocalizations.localizationsDelegates,
          supportedLocales: AppLocalizations.supportedLocales,
          home: GroupScreen(
              client: client,
              db: db,
              outbox: Outbox(db, client, groupId: 'g1'),
              groupId: 'g1',
              connectivityChanges: changes.stream),
        ));
        await tester.pump();
        return (sending, changes);
      }

      Future<void> release(WidgetTester tester, Completer<void> sending) async {
        sending.complete();
        await tester.runAsync(() => Future<void>.delayed(const Duration(milliseconds: 50)));
        await tester.pumpAndSettle();
      }

      testWidgets('resuming joins it: one refresh', (tester) async {
        final (sending, _) = await openSending(tester);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
        tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
        await tester.pump();

        await release(tester, sending);
        expect(refreshes, 1);
        await close(tester);
      });

      testWidgets('reconnecting joins it: one refresh', (tester) async {
        final (sending, changes) = await openSending(tester);
        changes.add([ConnectivityResult.wifi]);
        await tester.pump();

        await release(tester, sending);
        expect(refreshes, 1);
        await close(tester);
      });

      testWidgets('reconnecting while one sent offline sends again after it fails (#309)', (tester) async {
        final (sending, changes) = await openSending(tester, offline: true);
        changes.add([ConnectivityResult.wifi]);
        await tester.pump();

        await release(tester, sending);
        expect(find.text('syncing…'), findsNothing);
        // The first pass's, due on opening, then the second's: it sent.
        expect(refreshes, 2);
        await close(tester);
      });

      testWidgets('a pull meanwhile refreshes once more after it, not alongside', (tester) async {
        final (sending, _) = await openSending(tester);
        await tester.fling(find.byType(Scrollable).first, const Offset(0, 400), 1000);
        await tester.pump();
        await tester.pump(const Duration(seconds: 1));
        expect(refreshes, 0);

        await release(tester, sending);
        expect(refreshes, 2);
        await close(tester);
      });
    });

    testWidgets('back soon after: not again until it\'s due', (tester) async {
      await open(tester, refreshedAgo: const Duration(minutes: 1));
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
      tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
      await tester.pumpAndSettle();
      expect(refreshes, 0);

      await tester.pump(const Duration(minutes: 9, seconds: 1));
      await tester.pumpAndSettle();
      expect(refreshes, 1);
      await close(tester);
    });
  });

  // B6: a group scheduled for deletion is read-only until its date; an admin
  // sees the date and can keep it.
  group('scheduled for deletion', () {
    final until = DateTime.utc(2026, 11, 10, 8);

    testWidgets('shows the date, adds nothing, and Keep group cancels it', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(Group(
        id: 'g1',
        name: 'Banff Trip',
        currency: '\$',
        role: 'ADMIN',
        participants: const [Participant(id: 'p1', name: 'Ken')],
        scheduledDeletionAt: until,
      ));
      final calls = <String>[];
      var cancelled = false;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          final url = req.url.toString();
          calls.add(url.contains('groups.cancelDeletion') ? 'cancel' : 'other');
          if (url.contains('groups.cancelDeletion')) {
            cancelled = true;
            return http.Response('[{"result":{"data":{"json":{}}}}]', 200);
          }
          if (url.contains('groups.get')) {
            return http.Response(
              jsonEncode([
                {
                  'result': {
                    'data': {
                      'json': {
                        'group': {
                          'id': 'g1',
                          'name': 'Banff Trip',
                          'currency': '\$',
                          'role': 'ADMIN',
                          if (!cancelled) 'scheduledDeletionAt': until.toIso8601String(),
                          'participants': [
                            {'id': 'p1', 'name': 'Ken'}
                          ],
                        }
                      }
                    }
                  }
                }
              ]),
              200,
            );
          }
          if (url.contains('groups.expenses.list')) {
            return http.Response(
              '[{"result":{"data":{"json":{"expenses":[],"hasMore":false,"nextCursor":0}}}}]', 200);
          }
          throw http.ClientException('offline');
        }),
      );
      final outbox = Outbox(db, client, groupId: 'g1');
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      final local = until.toLocal();
      // The day spelled out in the phone's zone, with the year.
      expect(local.year, 2026);
      expect(find.textContaining('This group will be deleted on'), findsOneWidget);
      expect(find.textContaining('2026.'), findsOneWidget);
      expect(find.text('Keep group'), findsOneWidget);
      expect(find.byType(FloatingActionButton), findsNothing, reason: 'read-only');

      await tester.tap(find.text('Keep group'));
      await tester.pumpAndSettle();

      expect(calls, contains('cancel'));
      // Read back and cached without the date: writable again.
      final cached = await db.cachedGroup('g1');
      expect(cached!.scheduledDeletionAt, isNull);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a friend ledger\'s refresh stores Cloud\'s balance adjustment for unlisted shared expenses', (tester) async {
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const friend = Group(
        id: 'f1',
        name: 'Zoe',
        currency: '\$',
        groupType: 'FRIEND',
        participants: [Participant(id: 'me', name: 'Ken'), Participant(id: 'zoe', name: 'Zoe')],
      );
      await db.cacheGroup(friend);
      // A listed expense: Zoe paid 10.00 for Ken, so Ken owes 5.00 more than
      // the listed expenses alone would say once Cloud's figure includes the
      // unlisted "split with friends" ones.
      var balancesCalled = 0;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('groups.get')) {
            return http.Response(
                '[{"result":{"data":{"json":{"displayName":"Zoe","group":{"id":"f1","name":"kx82jd",'
                '"currency":"\$","groupType":"FRIEND","participants":[{"id":"me","name":"Ken"},{"id":"zoe","name":"Zoe"}]}}}}}]',
                200);
          }
          if (url.contains('groups.expenses.list')) {
            return http.Response(
                '[{"result":{"data":{"json":{"expenses":[{"id":"e1","title":"Lunch","amount":1000,'
                '"splitMode":"EVENLY","paidBySplitMode":"EVENLY","expenseDate":"2026-11-01T12:00:00.000Z",'
                '"paidByList":[{"ledgerParticipantId":"zoe","shares":1,"ledgerParticipant":{"id":"zoe","name":"Zoe","removed":false}}],'
                '"paidFor":[{"ledgerParticipantId":"me","shares":1,"ledgerParticipant":{"id":"me","name":"Ken","removed":false}},'
                '{"ledgerParticipantId":"zoe","shares":1,"ledgerParticipant":{"id":"zoe","name":"Zoe","removed":false}}]}],'
                '"hasMore":false,"nextCursor":1}}}}]',
                200);
          }
          if (url.contains('groups.balances.list')) {
            balancesCalled++;
            // Cloud's figure: Ken owes 15.00, i.e. 5.00 more than the listed
            // Lunch alone gives.
            return http.Response(
                jsonEncode([
                  {
                    'result': {
                      'data': {
                        'json': {
                          'balances': {
                            'me': {'paid': 0, 'paidFor': 1500, 'total': -1500},
                            'zoe': {'paid': 1000, 'paidFor': 500, 'total': 500},
                          }
                        }
                      }
                    }
                  }
                ]),
                200);
          }
          throw http.ClientException('offline');
        }),
      );
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'f1'), groupId: 'f1'),
      ));
      await tester.pumpAndSettle();

      expect(balancesCalled, 1);
      final cached = (await db.cachedGroup('f1'))!;
      // Listed expenses give me -500 and zoe +500; Cloud's figure is me
      // -1500 and zoe +500, so only me needs the -1000 adjustment for the
      // unlisted shared expenses. Zero differences are left out.
      expect(cached.balanceAdjustments, {'me': -1000});
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a failed balance read keeps the last adjustment and the refresh still succeeds', (tester) async {
      SharedPreferences.setMockInitialValues({'default_active_user_name': 'Ken'});
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      const friend = Group(
        id: 'f1',
        name: 'Zoe',
        currency: '\$',
        groupType: 'FRIEND',
        participants: [Participant(id: 'me', name: 'Ken'), Participant(id: 'zoe', name: 'Zoe')],
      );
      await db.cacheGroup(friend);
      await db.setBalanceAdjustments('f1', {'me': -700, 'zoe': 700});
      var balancesCalled = 0;
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async {
          final url = req.url.toString();
          if (url.contains('groups.get')) {
            return http.Response(
                '[{"result":{"data":{"json":{"displayName":"Zoe","group":{"id":"f1","name":"kx82jd",'
                '"currency":"\$","groupType":"FRIEND","participants":[{"id":"me","name":"Ken"},{"id":"zoe","name":"Zoe"}]}}}}}]',
                200);
          }
          if (url.contains('groups.expenses.list')) {
            return http.Response('[{"result":{"data":{"json":{"expenses":[],"hasMore":false}}}}]', 200);
          }
          if (url.contains('groups.balances.list')) {
            balancesCalled++;
            return http.Response('server error', 500);
          }
          throw http.ClientException('offline');
        }),
      );
      expectUnexpectedError<SpliitApiException>('Reading a friend ledger\'s balance');
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: Outbox(db, client, groupId: 'f1'), groupId: 'f1'),
      ));
      await tester.pumpAndSettle();

      expect(balancesCalled, 1);
      expect((await db.cachedGroup('f1'))!.balanceAdjustments, {'me': -700, 'zoe': 700});
      // The refresh itself got through: the group was re-read and stored.
      expect((await db.cachedGroup('f1'))!.name, 'Zoe');
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });

    testWidgets('a non-admin sees the date but no Keep group button', (tester) async {
      final db = AppDatabase(NativeDatabase.memory());
      addTearDown(db.close);
      await db.cacheGroup(Group(
        id: 'g1',
        name: 'Banff Trip',
        currency: '\$',
        role: 'MEMBER',
        participants: const [Participant(id: 'p1', name: 'Ken')],
        scheduledDeletionAt: until,
      ));
      final client = offlineClient();
      final outbox = Outbox(db, client, groupId: 'g1');
      await tester.pumpWidget(MaterialApp(
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: GroupScreen(client: client, db: db, outbox: outbox, groupId: 'g1'),
      ));
      await tester.pumpAndSettle();

      expect(find.textContaining('This group will be deleted on'), findsOneWidget);
      expect(find.text('Keep group'), findsNothing);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
    });
  });
}
