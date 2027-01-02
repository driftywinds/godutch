import 'dart:async';
import 'dart:convert';
import 'dart:math' as math;

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter/rendering.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/main.dart' show goDutchAppBuilder;
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/activity_screen.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/widgets/grouped_section.dart';

import '../support/error_log.dart';

// Flat testWidgets calls throughout this file, not group() -- `group` is
// also the name of the fixture constant below, and flutter_test's
// group() would be shadowed by it if used here (see
// group_settings_screen_test.dart / expense_screen_test.dart for the
// same pattern).

void main() {
  const group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );

  Future<AppDatabase> newDb() async => AppDatabase(NativeDatabase.memory());

  // Built from DateTime.now() rather than a fixed calendar date, so the
  // Today/Yesterday grouping this test asserts on doesn't go stale the
  // day after it's written.
  final now = DateTime.now();
  String isoToday(int hour) =>
      DateTime(now.year, now.month, now.day, hour).toUtc().toIso8601String();

  String pageBody({
    required List<Map<String, dynamic>> activities,
    required bool hasMore,
    required int nextCursor,
  }) {
    return jsonEncode([
      {
        'result': {
          'data': {
            'json': {
              'activities': activities,
              'hasMore': hasMore,
              'nextCursor': nextCursor,
            },
          },
        },
      },
    ]);
  }

  Map<String, dynamic> activityJson(String id, String isoTime) => {
        'id': id,
        'time': isoTime,
        'activityType': 'UPDATE_GROUP',
        'participantId': null,
        'expenseId': null,
        'data': null,
      };

  /// A fake server paging [pages] by cursor: each is (activities, hasMore,
  /// nextCursor). Records every requested cursor. [before] can hold a
  /// response back (a Completer) or throw to fail it.
  ({SpliitClient client, List<int> cursors}) pagedServer(
    Map<int, (List<Map<String, dynamic>>, bool, int)> pages, {
    Future<void> Function(int cursor)? before,
  }) {
    final cursors = <int>[];
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        final input = jsonDecode(req.url.queryParameters['input']!) as Map<String, dynamic>;
        final cursor = ((input['0'] as Map)['json'] as Map)['cursor'] as int;
        cursors.add(cursor);
        if (before != null) await before(cursor);
        final (activities, hasMore, nextCursor) = pages[cursor]!;
        return http.Response(
            pageBody(activities: activities, hasMore: hasMore, nextCursor: nextCursor), 200);
      }),
    );
    return (client: client, cursors: cursors);
  }

  Future<void> pumpActivity(
    WidgetTester tester,
    SpliitClient client,
    AppDatabase db, {
    Locale locale = const Locale('en'),
    DateTime Function()? now,
    DateTime Function(DateTime)? toLocal,
    TransitionBuilder? builder,
    bool use24HourFormat = true,
  }) async {
    await tester.pumpWidget(MaterialApp(
      locale: locale,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      // The device's own 12/24-hour setting (#233): 24-hour unless a test
      // says otherwise, so times read the same in every language.
      builder: (context, child) => MediaQuery(
        data: MediaQuery.of(context).copyWith(alwaysUse24HourFormat: use24HourFormat),
        child: builder?.call(context, child) ?? child!,
      ),
      home: ActivityScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: group,
        now: now ?? DateTime.now,
        toLocal: toLocal ?? (t) => t.toLocal(),
      ),
    ));
    await tester.pumpAndSettle();
  }

  /// New York time, pinned regardless of the test machine's own zone:
  /// UTC-4, or UTC-5 from 06:00 UTC on 1 Nov 2026 (clocks go back).
  DateTime newYork(DateTime t) {
    final utc = t.toUtc();
    final offset = utc.isBefore(DateTime.utc(2026, 11, 1, 6)) ? 4 : 5;
    final w = utc.subtract(Duration(hours: offset));
    return DateTime(w.year, w.month, w.day, w.hour, w.minute);
  }

  /// Reads a UTC moment's own fields as local time: "UTC is local".
  DateTime wallClock(DateTime t) {
    final u = t.toUtc();
    return DateTime(u.year, u.month, u.day, u.hour, u.minute);
  }

  testWidgets('shows an empty state when there is no activity', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient(
        (req) async => http.Response(
          pageBody(activities: [], hasMore: false, nextCursor: 0),
          200,
        ),
      ),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text('There is not yet any activity in your group.'), findsOneWidget);
    expect(find.text('New expenses, payments and changes will show up here.'), findsOneWidget);
  });

  testWidgets('shows an error with a retry button when the fetch fails', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    expectUnexpectedError<SpliitApiException>('Loading activity for g1');
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response('server error', 500)),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.text("Couldn't load activity."), findsOneWidget);
    expect(find.text('Retry'), findsOneWidget);
  });

  testWidgets('renders a summary row per activity, resolving the participant name', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient(
        (req) async => http.Response(
          pageBody(
            activities: [
              {
                'id': 'a1',
                'time': isoToday(12),
                'activityType': 'CREATE_EXPENSE',
                'participantId': 'alex',
                'expenseId': 'e1',
                'data': 'Groceries',
                'expense': {'id': 'e1'},
              },
              {
                'id': 'a2',
                'time': isoToday(9),
                'activityType': 'UPDATE_GROUP',
                'participantId': null,
                'expenseId': null,
                'data': null,
              },
            ],
            hasMore: false,
            nextCursor: 2,
          ),
          200,
        ),
      ),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Alex added “Groceries”.'), findsOneWidget);
    // No participantId on the group-settings activity -- falls back to
    // "Someone" rather than a blank or an id.
    expect(find.textContaining('Someone changed the group settings.'), findsOneWidget);
    // Active voice, as spliit-ios (#189), each with its kind's icon.
    Icon iconOf(String sentence) => tester.widget<Icon>(find.descendant(
        of: find.ancestor(of: find.textContaining(sentence), matching: find.byType(ListTile)),
        matching: find.byType(Icon)));
    expect(iconOf('Alex added “Groceries”.').icon, LucideIcons.plus);
    expect(iconOf('Someone changed the group settings.').icon, LucideIcons.settings);
    // Both activities happened today, so they share a single "Today"
    // header rather than one each.
    expect(find.text('Today'), findsOneWidget);
    // An expense opens in a sheet, not a screen, so no row promises one
    // with a chevron (#186 review).
    expect(find.byIcon(Icons.chevron_right), findsNothing);
  });

  testWidgets('who did what, in the active voice, with an icon per kind, in en/fr/zh (#189)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    Map<String, Object?> entry(String id, int hour, String type, String? data) => {
          'id': id,
          'time': isoToday(hour),
          'activityType': type,
          'participantId': 'alex',
          'expenseId': data == null ? null : 'e$id',
          'data': data,
        };
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response(
            pageBody(activities: [
              entry('1', 12, 'CREATE_EXPENSE', 'Taxi'),
              entry('2', 11, 'UPDATE_EXPENSE', 'Taxi'),
              entry('3', 10, 'DELETE_EXPENSE', 'Taxi'),
              entry('4', 9, 'UPDATE_GROUP', null),
            ], hasMore: false, nextCursor: 4),
            200,
          )),
    );
    final outbox = Outbox(db, client, groupId: 'g1');
    const expected = {
      'en': ['Alex added “Taxi”.', 'Alex updated “Taxi”.', 'Alex deleted “Taxi”.',
          'Alex changed the group settings.'],
      'fr': ['Alex a ajouté «\u00a0Taxi\u00a0».', 'Alex a mis à jour «\u00a0Taxi\u00a0».',
          'Alex a supprimé «\u00a0Taxi\u00a0».', 'Alex a modifié les paramètres du groupe.'],
      'zh': ['Alex 添加了“Taxi”。', 'Alex 更新了“Taxi”。', 'Alex 删除了“Taxi”。', 'Alex 更改了群组设置。'],
    };
    const icons = [LucideIcons.plus, LucideIcons.pencil, LucideIcons.trash2, LucideIcons.settings];
    for (final MapEntry(key: lang, value: sentences) in expected.entries) {
      await tester.pumpWidget(const SizedBox());
      await tester.pumpWidget(MaterialApp(
        locale: Locale(lang),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
      ));
      await tester.pumpAndSettle();
      for (var i = 0; i < sentences.length; i++) {
        final row =
            find.ancestor(of: find.textContaining(sentences[i]), matching: find.byType(ListTile));
        expect(row, findsOneWidget, reason: '$lang: ${sentences[i]}');
        expect(
            tester.widget<Icon>(find.descendant(of: row, matching: find.byType(Icon)).first).icon,
            icons[i],
            reason: '$lang: ${sentences[i]}');
        // Centered on the sentence's first line, not on the whole row.
        final icon = find.descendant(of: row, matching: find.byType(Icon)).first;
        final sentence = tester.getRect(find.textContaining(sentences[i]));
        final style = Theme.of(tester.element(icon)).textTheme.bodyLarge!;
        expect(tester.getCenter(icon).dy,
            closeTo(sentence.top + style.fontSize! * style.height! / 2, 1),
            reason: '$lang: ${sentences[i]}');
      }
    }
  });

  // #249: a row that opens its expense says so with a tonal emerald
  // circle; the others keep the plain gray icon, in the same column.
  for (final (name, theme, scale) in [
    ('light', goDutchLightTheme, 1.0),
    ('dark', goDutchDarkTheme, 1.0),
    // A line taller than the circle (#250 review).
    ('light, 2x text', goDutchLightTheme, 2.0),
  ]) {
    testWidgets('an openable row\'s icon on a tonal emerald circle ($name)', (tester) async {
      final db = await newDb();
      addTearDown(db.close);
      final client = SpliitClient(
        baseUrl: 'https://example.test',
        httpClient: MockClient((req) async => http.Response(
              pageBody(activities: [
                {
                  'id': 'a1', 'time': isoToday(12), 'activityType': 'UPDATE_EXPENSE',
                  'participantId': 'alex', 'expenseId': 'e1', 'data': 'Taxi',
                  'expense': {'id': 'e1'},
                },
                {
                  'id': 'a2', 'time': isoToday(11), 'activityType': 'DELETE_EXPENSE',
                  'participantId': 'alex', 'expenseId': 'e2', 'data': 'Bus', 'expense': null,
                },
              ], hasMore: false, nextCursor: 2),
              200,
            )),
      );
      final outbox = Outbox(db, client, groupId: 'g1');
      await tester.pumpWidget(MaterialApp(
        theme: theme,
        locale: const Locale('en'),
        localizationsDelegates: AppLocalizations.localizationsDelegates,
        supportedLocales: AppLocalizations.supportedLocales,
        builder: (context, child) => MediaQuery(
              data: MediaQuery.of(context).copyWith(textScaler: TextScaler.linear(scale)),
              child: child!,
            ),
        home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
      ));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull);

      Finder rowOf(String sentence) =>
          find.ancestor(of: find.textContaining(sentence), matching: find.byType(ListTile));
      Finder circleIn(Finder row) => find.descendant(
          of: row,
          matching: find.byWidgetPredicate((w) =>
              w is Container && (w.decoration as BoxDecoration?)?.shape == BoxShape.circle));
      final scheme = theme.colorScheme;

      final opens = rowOf('Alex updated “Taxi”.');
      expect(tester.widget<ListTile>(opens).onTap, isNotNull);
      final circle = circleIn(opens);
      expect(circle, findsOneWidget);
      // 28 at the usual text size, growing by the square root of the
      // text's growth (#294).
      expect(tester.getSize(circle), Size.square(28 * math.sqrt(scale)),
          reason: 'round, not squashed to the line');
      expect((tester.widget<Container>(circle).decoration! as BoxDecoration).color, scheme.primaryContainer);
      final icon = find.descendant(of: circle, matching: find.byType(Icon));
      expect(tester.widget<Icon>(icon).color, scheme.onPrimaryContainer);

      final gone = rowOf('Alex deleted “Bus”.');
      expect(circleIn(gone), findsNothing);
      expect(tester.widget<Icon>(find.descendant(of: gone, matching: find.byType(Icon))).color,
          SpliitColors.of(tester.element(gone)).secondaryContent);

      // The sentences still line up, circle or not.
      expect(tester.getRect(find.textContaining('Alex updated')).left,
          tester.getRect(find.textContaining('Alex deleted')).left);
    });
  }

  testWidgets('an activity for a since-deleted expense is not tappable', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient(
        (req) async => http.Response(
          pageBody(
            activities: [
              {
                'id': 'a1',
                'time': isoToday(12),
                'activityType': 'DELETE_EXPENSE',
                'participantId': 'alex',
                'expenseId': 'e1',
                'data': 'Dinner',
                'expense': null,
              },
            ],
            hasMore: false,
            nextCursor: 1,
          ),
          200,
        ),
      ),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    final tile = tester.widget<ListTile>(find.byType(ListTile).first);
    expect(tile.onTap, isNull);
    expect(tile.trailing, isNull);
  });

  List<Map<String, dynamic>> todays(List<String> ids, {int hour = 12}) =>
      [for (final id in ids) activityJson(id, isoToday(hour))];

  testWidgets('pages load on their own until the screen is full or the log ends (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: (todays(['a1', 'a2']), true, 2),
      2: (todays(['a3', 'a4']), true, 4),
      4: (todays(['a5']), false, 5),
    });

    await pumpActivity(tester, server.client, db);

    expect(server.cursors, [0, 2, 4]);
    expect(find.byType(ListTile), findsNWidgets(5));
    expect(find.text('Load more'), findsNothing);
    // A section continuing across pages keeps a single heading.
    expect(find.text('Today'), findsOneWidget);
  });

  testWidgets('scrolling near the end loads the next page, one request at a time (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final gate = Completer<void>();
    final server = pagedServer({
      0: (todays([for (var i = 0; i < 30; i++) 'first-$i']), true, 30),
      30: (todays(['last']), false, 31),
    }, before: (cursor) => cursor == 30 ? gate.future : Future.value());

    await pumpActivity(tester, server.client, db);
    expect(server.cursors, [0], reason: 'a full first page waits for scrolling');

    for (var i = 0; i < 4; i++) {
      await tester.drag(find.byType(ListView), const Offset(0, -2000));
      await tester.pump();
    }
    expect(server.cursors, [0, 30], reason: 'repeated scrolling while loading asks once');

    gate.complete();
    await tester.pumpAndSettle();
    await tester.drag(find.byType(ListView), const Offset(0, -2000));
    await tester.pumpAndSettle();
    expect(find.byType(CircularProgressIndicator), findsNothing);
    expect(server.cursors, [0, 30], reason: 'nothing more once the log ends');
  });

  testWidgets('a failed page keeps what is shown, waits for Retry, then asks for the same page (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    var failNext = true;
    final server = pagedServer({
      0: (todays(['a1']), true, 1),
      1: (todays(['a2']), false, 2),
    }, before: (cursor) async {
      if (cursor == 1 && failNext) {
        failNext = false;
        throw http.ClientException('offline');
      }
    });

    await pumpActivity(tester, server.client, db);
    expect(server.cursors, [0, 1]);
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.text("Couldn't reach the server. Check your connection and try again."), findsOneWidget);

    // No automatic retry, however the list is poked.
    await tester.drag(find.byType(ListView), const Offset(0, -300));
    await tester.pumpAndSettle();
    expect(server.cursors, [0, 1]);

    await tester.tap(find.text('Retry'));
    await tester.pumpAndSettle();
    expect(server.cursors, [0, 1, 1]);
    expect(find.byType(ListTile), findsNWidgets(2));
    expect(find.text('Retry'), findsNothing);
  });

  testWidgets('overlapping pages show each activity once; the next cursor still comes from the server (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: (todays(['a1', 'a2']), true, 2),
      2: (todays(['a2', 'a3']), true, 5),
      5: (todays(['a4']), false, 6),
    });

    await pumpActivity(tester, server.client, db);

    expect(server.cursors, [0, 2, 5]);
    expect(find.byType(ListTile), findsNWidgets(4));
  });

  testWidgets('a page that does not move the cursor stops loading instead of looping (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({0: (todays(['a1']), true, 0)});

    await pumpActivity(tester, server.client, db);

    expect(server.cursors, [0]);
    expect(find.byType(ListTile), findsOneWidget);
    expect(find.byType(CircularProgressIndicator), findsNothing);
  });

  testWidgets('leaving the screen while a page is loading is harmless (#91)', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final gate = Completer<void>();
    final server = pagedServer({0: (todays(['a1']), false, 1)}, before: (_) => gate.future);

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(
          client: server.client, db: db, outbox: Outbox(db, server.client, groupId: 'g1'), group: group),
    ));
    await tester.pump();
    await tester.pumpWidget(const SizedBox.shrink());
    gate.complete();
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
  });

  testWidgets('times are shown and grouped in local time, either side of UTC midnight (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([
        activityJson('after', '2026-09-24T04:30:00.000Z'), // 00:30 on the 24th in New York
        activityJson('before', '2026-09-24T03:30:00.000Z'), // 23:30 on the 23rd
      ], false, 2),
    });

    await pumpActivity(tester, server.client, db,
        now: () => DateTime(2026, 9, 24, 12), toLocal: newYork);

    double top(Finder f) => tester.getTopLeft(f).dy;
    expect(top(find.text('Today')), lessThan(top(find.text('00:30'))));
    expect(top(find.text('00:30')), lessThan(top(find.text('Yesterday'))));
    expect(top(find.text('Yesterday')), lessThan(top(find.text('23:30'))));
  });

  testWidgets('the night clocks go back, both 01:30s are yesterday (#91)', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([
        activityJson('second', '2026-11-01T06:30:00.000Z'), // 01:30 EST
        activityJson('first', '2026-11-01T05:30:00.000Z'), // 01:30 EDT
      ], false, 2),
    });

    await pumpActivity(tester, server.client, db,
        now: () => DateTime(2026, 11, 2, 9), toLocal: newYork);

    expect(find.text('Yesterday'), findsOneWidget);
    expect(find.text('01:30'), findsNWidgets(2));
  });

  testWidgets('rows outside Today and Yesterday show the date as well as the time (#91)',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([
        activityJson('today', '2026-09-24T09:05:00.000Z'),
        activityJson('earlier', '2026-09-10T09:05:00.000Z'),
      ], false, 2),
    });

    await pumpActivity(tester, server.client, db,
        now: () => DateTime(2026, 9, 24, 12), toLocal: wallClock);

    expect(find.text('09:05'), findsOneWidget);
    expect(find.text('Earlier this month'), findsOneWidget);
    // Within ten months: no year (#233).
    expect(find.text('Sep 10 09:05'), findsOneWidget);
  });

  // #233: the time is read by people, so their clock, their region's date
  // order, and no year unless it's needed.
  testWidgets('the device\'s clock, the region\'s date order, a year only past ten months',
      (tester) async {
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([
        activityJson('today', '2026-09-24T21:05:00.000Z'),
        activityJson('month', '2026-09-10T21:05:00.000Z'),
        activityJson('old', '2025-11-10T21:05:00.000Z'),
      ], false, 3),
    });
    // A device not set to 24-hour: its region's own clock, as Flutter's
    // own formatTimeOfDay does. The app's English with the device's
    // region: the US's month first and 12-hour, the UK's day first and
    // 24-hour.
    for (final (region, expected) in [
      ('US', ['9:05\u202fPM', 'Sep 10 9:05\u202fPM', 'Nov 10, 2025 9:05\u202fPM']),
      ('GB', ['21:05', '10 Sept 21:05', '10 Nov 2025 21:05']),
    ]) {
      tester.platformDispatcher.localeTestValue = Locale('en', region);
      await tester.pumpWidget(const SizedBox());
      await pumpActivity(tester, server.client, db,
          now: () => DateTime(2026, 9, 24, 23), toLocal: wallClock, use24HourFormat: false);
      for (final text in expected) {
        expect(find.text(text), findsOneWidget, reason: region);
      }
    }
  });

  // #233: the time ends the sentence's last line, right-aligned, where it
  // fits, and is read once, after the sentence.
  testWidgets('the time trails the sentence, right-aligned, on its own line only when it must',
      (tester) async {
    final semantics = tester.ensureSemantics();
    // Roboto, as on a phone (flutter_test_config.dart). At 800 the
    // sentence has 708.
    tester.view.physicalSize = const Size(800, 800);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    final db = await newDb();
    addTearDown(db.close);
    // "Alex added “…”." with this still fits a line, but not the time with it.
    final full = 'X' * 58;
    Map<String, dynamic> added(String id, String time, String title) => activityJson(id, time)
      ..['activityType'] = 'CREATE_EXPENSE'
      ..['participantId'] = 'alex'
      ..['data'] = title;
    final server = pagedServer({
      0: ([
        added('short', '2026-09-24T10:05:00.000Z', 'Groceries'),
        added('long', '2026-09-24T09:05:00.000Z', full),
      ], false, 2),
    });

    await pumpActivity(tester, server.client, db,
        now: () => DateTime(2026, 9, 24, 12), toLocal: wallClock, builder: (context, child) =>
            Theme(data: goDutchLightTheme, child: child!));

    for (final (time, sentence, ownLine) in [
      ('10:05', 'Alex added “Groceries”.', false),
      ('09:05', 'Alex added “$full”.', true),
    ]) {
      final sentenceBox = tester.getRect(find.textContaining(sentence));
      final timeBox = tester.getRect(find.text(time));
      // At the row's right edge: the card's 16 and the row's 16 in.
      expect(timeBox.right, 800 - 32, reason: time);
      final lines = (sentenceBox.height / 24).round();
      expect(lines, ownLine ? 2 : 1, reason: '$time: the sentence\'s lines, with its time');
      expect(timeBox.bottom, closeTo(sentenceBox.bottom, 3), reason: time);

      // In the captions' size and secondary color, as the icon is.
      final style = tester.widget<Text>(find.text(time)).style!;
      final secondary = SpliitColors.of(tester.element(find.text(time))).secondaryContent;
      expect(style.fontSize, 14);
      expect(style.color, secondary);
      final row = find.ancestor(of: find.text(time), matching: find.byType(ListTile));
      expect(tester.widget<Icon>(find.descendant(of: row, matching: find.byType(Icon))).color,
          secondary);
    }
    expect(find.bySemanticsLabel(RegExp('^Alex added “Groceries”.\u2003 ?10:05\$')), findsOneWidget);
    expect(find.bySemanticsLabel('10:05'), findsNothing);
    semantics.dispose();
  });

  // #235 review: an older date with AM/PM at a large text size is wider
  // than the sentence's column, so it can't trail the sentence.
  testWidgets('a time wider than the column wraps under the sentence, inside it', (tester) async {
    tester.view.physicalSize = const Size(320, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    tester.platformDispatcher.localeTestValue = const Locale('en', 'US');
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    addTearDown(tester.platformDispatcher.clearLocaleTestValue);
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([activityJson('old', '2025-09-12T21:05:00.000Z')], false, 1),
    });

    await pumpActivity(tester, server.client, db,
        now: () => DateTime(2026, 9, 24, 12),
        toLocal: wallClock,
        use24HourFormat: false,
        builder: goDutchAppBuilder);

    expect(tester.takeException(), isNull);
    final sentence = tester.getRect(find.text('Someone changed the group settings.'));
    final time = find.text('Sep 12, 2025 9:05\u202fPM');
    final timeBox = tester.getRect(time);
    expect(timeBox.left, sentence.left);
    expect(timeBox.right, sentence.right);
    expect(timeBox.top, sentence.bottom, reason: 'under the sentence');
    expect(tester.widget<Text>(time).textAlign, TextAlign.end);
    // Each line within the column: wrapped, not one line pushed out left.
    final paragraph = tester.renderObject<RenderParagraph>(
        find.descendant(of: time, matching: find.byType(RichText)));
    expect(paragraph.size.width, lessThanOrEqualTo(timeBox.width));
    expect(paragraph.didExceedMaxLines, isFalse);
    // No line starts outside the column, as one pushed out left did. (A
    // line's trailing space hangs past its end, drawing nothing.)
    expect(paragraph.getBoxesForSelection(
            TextSelection(baseOffset: 0, extentOffset: paragraph.text.toPlainText().length))
        .every((box) => box.left >= 0), isTrue);
    expect(timeBox.height, greaterThan(28 * 1.5), reason: 'more than one line');
  });

  testWidgets('French at double text size on a narrow phone, in the real app wrapper (#91)',
      (tester) async {
    final semantics = tester.ensureSemantics();
    tester.view.physicalSize = const Size(360, 800);
    tester.view.devicePixelRatio = 1;
    tester.platformDispatcher.textScaleFactorTestValue = 2.0;
    addTearDown(tester.view.reset);
    addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
    final db = await newDb();
    addTearDown(db.close);
    final server = pagedServer({
      0: ([
        activityJson('week', '2026-09-22T09:05:00.000Z'),
        activityJson('year', '2026-02-10T09:05:00.000Z'),
      ], false, 2),
    });

    await pumpActivity(tester, server.client, db,
        locale: const Locale('fr'),
        now: () => DateTime(2026, 9, 24, 12),
        toLocal: wallClock,
        builder: goDutchAppBuilder);

    expect(tester.takeException(), isNull);
    expect(find.text('Plus tôt cette semaine'), findsOneWidget);
    // Read as a heading, in its natural case.
    expect(find.bySemanticsLabel('Plus tôt cette semaine'), findsOneWidget);
    semantics.dispose();
  });

  testWidgets('each kind says what happened: comments, payments, imports, members, unknown types',
      (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response(
            pageBody(activities: [
              {
                'id': 'a8', 'time': isoToday(15), 'type': 'SOME_FUTURE_TYPE',
                'actorId': 'alex', 'actorName': 'Alex', 'data': {'kind': 'mystery'},
              },
              {
                'id': 'a7', 'time': isoToday(14), 'type': 'EXPENSES_IMPORTED',
                'actorId': 'alex', 'actorName': 'Alex',
                'data': {'kind': 'import_summary', 'count': 12, 'sourceProvider': 'splitwise'},
              },
              {
                'id': 'a6', 'time': isoToday(13), 'type': 'INVITATION_CREATED',
                'actorId': 'alex', 'actorName': 'Alex',
                'data': {'kind': 'invitation', 'displayLabel': 'bea@example.test'},
              },
              {
                'id': 'a5', 'time': isoToday(12), 'type': 'PARTICIPANT_REMOVED',
                'actorId': 'alex', 'actorName': 'Alex',
                'data': {'kind': 'group', 'summary': 'Participant Bea was removed'},
              },
              {
                'id': 'a4', 'time': isoToday(11), 'type': 'EXPENSE_CREATED',
                'actorId': 'alex', 'actorName': 'Alex', 'subjectType': 'EXPENSE', 'subjectId': 'e1',
                'expense': {'id': 'e1', 'categoryId': 'settlement'},
                'data': {'kind': 'expense', 'title': 'Settlement'},
              },
              {
                'id': 'a3', 'time': isoToday(10), 'type': 'EXPENSE_COMMENTED',
                'actorId': 'alex', 'actorName': 'Alex', 'subjectType': 'EXPENSE', 'subjectId': 'e1',
                'expense': {'id': 'e1'},
                'data': {'kind': 'expense_comment', 'commentId': 'c1', 'expenseTitle': 'Lunch',
                    'authorName': 'Alex', 'excerpt': 'Looks right to me'},
              },
              {
                'id': 'a2', 'time': isoToday(9), 'type': 'EXPENSE_UPDATED',
                'actorId': 'alex', 'actorName': 'Alex', 'subjectType': 'EXPENSE', 'subjectId': 'e1',
                'expense': null,
                'data': {'kind': 'expense', 'title': 'Lunch', 'changes': [
                  {'field': 'amount', 'before': '12.00', 'after': '15.00'},
                  {'field': 'notes', 'before': null, 'after': 'Split two ways'},
                  {'field': 'title', 'before': 'Dinner', 'after': 'Lunch'},
                  {'field': 'payers', 'before': 'Alex', 'after': 'Alex, Bea'},
                ]},
              },
            ], hasMore: false, nextCursor: 8),
            200,
          )),
    );
    final outbox = Outbox(db, client, groupId: 'g1');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    // The list is lazily built; scroll each row into view as it's checked.
    Future<void> see(Finder finder) =>
        tester.scrollUntilVisible(finder, 120, scrollable: find.byType(Scrollable).first);
    final update = find.textContaining('Alex updated “Lunch”.');
    await see(update);
    // At most three change lines, then "and 1 more".
    expect(find.textContaining('Amount: 12.00 → 15.00'), findsOneWidget);
    expect(find.textContaining('Notes: Not set → Split two ways'), findsOneWidget);
    expect(find.textContaining('Title: Dinner → Lunch'), findsOneWidget);
    expect(find.textContaining('Paid by:'), findsNothing);
    expect(find.text('and 1 more'), findsOneWidget);
    // A deleted expense's edit (expense: null) is not tappable.
    final updateRow = find.ancestor(of: update, matching: find.byType(GroupedRow));
    expect(tester.widget<GroupedRow>(updateRow).onTap, isNull);
    // A comment whose expense still exists opens it.
    await see(find.textContaining('Alex commented on'));
    expect(find.textContaining('Alex commented on “Lunch”: “Looks right to me”'), findsOneWidget);
    final commentRow = find.ancestor(
        of: find.textContaining('Alex commented on “Lunch”'), matching: find.byType(GroupedRow));
    expect(tester.widget<GroupedRow>(commentRow).onTap, isNotNull);
    await see(find.textContaining('Alex recorded a payment for “Settlement”.'));
    await see(find.textContaining('Alex removed Bea from the group.'));
    await see(find.textContaining('Alex invited bea@example.test.'));
    await see(find.textContaining('Alex imported 12 expenses.'));
    await see(find.textContaining('Something changed in the group.'));
    // Nothing says "changed the group settings" unless the settings changed.
    expect(find.textContaining('changed the group settings'), findsNothing);
  });

  testWidgets('a payload of an unexpected shape still shows the plain sentence', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => http.Response(
            pageBody(activities: [
              {'id': 'a1', 'time': isoToday(12), 'type': 'EXPENSE_COMMENTED', 'actorId': 'alex', 'actorName': 'Alex',
                  'data': {'kind': 'expense_comment', 'expenseTitle': 'Lunch', 'excerpt': 7, 'authorName': null}},
              {'id': 'a2', 'time': isoToday(11), 'type': 'EXPENSE_UPDATED', 'actorId': 'alex', 'actorName': 'Alex',
                  'data': {'kind': 'expense', 'title': 'Lunch', 'changes': {'amount': 5}}},
              {'id': 'a3', 'time': isoToday(10), 'type': 'MEMBER_LEFT', 'actorId': 'alex', 'actorName': 'Alex', 'data': null},
            ], hasMore: false, nextCursor: 3),
            200,
          )),
    );
    final outbox = Outbox(db, client, groupId: 'g1');
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    expect(tester.takeException(), isNull);
    expect(find.textContaining('Alex commented on “Lunch”.'), findsOneWidget);
    expect(find.textContaining('Alex updated “Lunch”.'), findsOneWidget);
    expect(find.textContaining('Alex left the group.'), findsOneWidget);
    // No raw JSON anywhere.
    expect(find.textContaining('{"'), findsNothing);
  });

  // Issue #90: opens the details sheet, not the edit form. This expense
  // isn't cached, so the sheet fetches it from the server.
  testWidgets('tapping an activity with a surviving expense opens its details', (tester) async {
    final db = await newDb();
    addTearDown(db.close);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (req.url.toString().contains('groups.activities.list')) {
          return http.Response(
            pageBody(
              activities: [
                {
                  'id': 'a1',
                  'time': isoToday(12),
                  'activityType': 'CREATE_EXPENSE',
                  'participantId': 'alex',
                  'expenseId': 'e1',
                  'data': 'Groceries',
                  'expense': {'id': 'e1'},
                },
              ],
              hasMore: false,
              nextCursor: 1,
            ),
            200,
          );
        }
        if (req.url.toString().contains('groups.expenses.get')) {
          return http.Response(
            jsonEncode([
              {
                'result': {
                  'data': {
                    'json': {
                      'expense': {
                        'id': 'e1',
                        'title': 'Groceries',
                        'amount': 9000,
                        'paidBy': 'alex',
                        'paidFor': [
                          {'participant': 'alex', 'shares': 1},
                          {'participant': 'bea', 'shares': 1},
                        ],
                        'expenseDate': '2026-09-16T00:00:00.000Z',
                        'category': 0,
                      },
                    },
                  },
                },
              },
            ]),
            200,
          );
        }
        return http.Response('not found', 404);
      }),
    );
    final outbox = Outbox(db, client, groupId: 'g1');

    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ActivityScreen(client: client, db: db, outbox: outbox, group: group),
    ));
    await tester.pumpAndSettle();

    await tester.tap(find.textContaining('Alex added “Groceries”.'));
    await tester.pumpAndSettle();

    expect(find.byType(BottomSheet), findsOneWidget);
    expect(find.text('\$90.00'), findsOneWidget);
    expect(find.widgetWithText(FilledButton, 'Edit'), findsOneWidget);
    expect(find.text('Edit expense'), findsNothing);

    // The sheet watches the db (see group_screen_test's teardown note).
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  });
}
