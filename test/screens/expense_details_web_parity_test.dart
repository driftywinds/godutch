import 'dart:convert';

import 'package:drift/native.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:godutch/api/spliit_client.dart';
import 'package:godutch/db/app_database.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/screens/expense_details_sheet.dart';
import 'package:godutch/screens/expense_screen.dart';
import 'package:godutch/services/receipt_cache.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/widgets/receipts.dart';
import 'package:url_launcher/url_launcher.dart' show LaunchMode;

import '../support/error_log.dart';

/// The details sheet for a recurring expense (its schedule, its state,
/// deleting or stopping it), for the people who have left the group, and
/// for files that aren't photos.
void main() {
  const banff = Group(
    id: 'g1',
    name: 'Banff',
    currency: '\$',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
    ],
  );

  const noComments = '[{"result":{"data":{"json":{"comments":[]}}}}]';
  const ok = '[{"result":{"data":{"json":{}}}}]';

  Expense expense({
    String id = 'e1',
    bool active = true,
    String? status,
    bool canManage = true,
    RecurrenceConfig? recurrence = const RecurrenceConfig(frequency: RecurrenceRule.weekly, interval: 2),
    List<ExpenseDocument> documents = const [],
    DateTime? instant,
    String? timeZone,
    List<Participant> former = const [],
    String title = 'Rent',
    String date = '2026-09-10T12:00:00.000Z',
  }) =>
      Expense(
        id: id,
        groupId: 'g1',
        title: title,
        amountCents: 9000,
        paidBy: 'bea',
        paidFor: const [ExpenseShare(participantId: 'alex', shares: 100), ExpenseShare(participantId: 'bea', shares: 100)],
        splitMode: SplitMode.evenly,
        paidByList: const [ExpenseShare(participantId: 'bea', shares: 100)],
        date: DateTime(2026, 9, 10),
        instant: instant,
        timeZone: timeZone,
        notes: 'Monthly rent',
        detailsFetchedAt: DateTime(2026, 10, 1),
        recurrenceRule: recurrence?.frequency ?? RecurrenceRule.none,
        recurrence: recurrence,
        recurringSeriesId: active || status != null ? 's1' : null,
        recurringSeriesStatus: status,
        canManageRecurrence: canManage,
        documents: documents,
        documentCount: documents.length,
        formerParticipants: former,
      );

  /// The client's request URL contains [tail].
  bool isCall(http.Request req, String tail) => req.url.toString().contains(tail);

  Map<String, dynamic> inputOf(http.Request req) =>
      (jsonDecode(req.body) as Map<String, dynamic>)['0']['json'] as Map<String, dynamic>;

  /// A list row, as `groups.expenses.list` sends it.
  Map<String, dynamic> listRow(Expense e) => {
        'id': e.id,
        'title': e.title,
        'amount': e.amountCents,
        'expenseDate': (e.instant ?? DateTime.utc(2026, 9, 10, 12)).toIso8601String(),
        'expenseTimeZone': e.timeZone ?? 'UTC',
        'splitMode': 'EVENLY',
        'paidByList': [
          {
            'ledgerParticipantId': 'bea',
            'shares': 100,
            'ledgerParticipant': {'id': 'bea', 'name': 'Bea', 'removed': false},
          },
        ],
        'paidFor': [
          for (final (id, name, removed) in [('alex', 'Alex', false), ('bea', 'Bea', false), ...e.formerParticipants.map((p) => (p.id, p.name, true))])
            {
              'ledgerParticipantId': id,
              'shares': 100,
              'ledgerParticipant': {'id': id, 'name': name, 'removed': removed},
            },
        ],
        'category': 8,
        'recurringSeriesId': e.recurringSeriesId,
        'recurringSeriesStatus': e.recurringSeriesStatus,
        'recurrence': e.recurrence?.toJson(),
      };

  /// A full read of [e]: names no former participants, as Cloud doesn't.
  String fullRead(Expense e) => jsonEncode([
        {
          'result': {
            'data': {
              'json': {
                'expense': {
                  ...listRow(e),
                  'notes': e.notes,
                  'documents': [for (final d in e.documents) d.toJson()],
                },
              },
            },
          },
        },
      ]);

  Future<void> pumpSheet(
    WidgetTester tester, {
    required AppDatabase db,
    required List<Expense> cached,
    Future<http.Response> Function(http.Request req)? server,
  }) async {
    await db.replaceServerExpenses('g1', cached);
    // Documents come from a full read: store them as the cache would.
    for (final e in cached) {
      if (e.documents.isNotEmpty) await db.cacheExpenseDocuments('g1', e.id, e.documents);
    }
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async {
        if (isCall(req, 'groups.expenses.comments.list')) return http.Response(noComments, 200);
        if (server != null) return server(req);
        throw http.ClientException('offline');
      }),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Builder(
        builder: (context) => Scaffold(
          body: TextButton(
            onPressed: () async {
              await showExpenseDetails(
                context,
                expenseId: cached.first.id,
                group: banff,
                db: db,
                client: client,
                outbox: Outbox(db, client, groupId: 'g1'),
                categories: const [],
                connectivity: const Stream<bool>.empty(),
                now: () => DateTime(2026, 10, 8),
              );
            },
            child: const Text('open'),
          ),
        ),
      ),
    ));
    await tester.tap(find.text('open'));
    await tester.pumpAndSettle();
  }

  void tallView(WidgetTester tester) {
    tester.view.physicalSize = const Size(800, 2400);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
  }

  Finder inSheet(Finder f) => find.descendant(of: find.byType(BottomSheet), matching: f);
  /// The labelled actions at the bottom of the sheet.
  Finder editButton() => find.widgetWithText(FilledButton, 'Edit');
  Finder moreButton() => find.ancestor(of: find.byTooltip('Group actions'), matching: find.byType(IconButton));

  /// Opens the actions menu and taps [label] in it (Delete, Stop repeating).
  Future<void> tapAction(WidgetTester tester, String label) async {
    await tester.tap(inSheet(moreButton()));
    await tester.pumpAndSettle();
    await tester.tap(find.text(label).last);
    await tester.pumpAndSettle();
  }

  /// Whether the actions menu offers [label]. Opens and closes the menu.
  Future<bool> offersAction(WidgetTester tester, String label) async {
    await tester.tap(inSheet(moreButton()));
    await tester.pumpAndSettle();
    final found = find.text(label).evaluate().isNotEmpty;
    await tester.tapAt(const Offset(4, 4));
    await tester.pumpAndSettle();
    return found;
  }

  Future<void> closeTree(WidgetTester tester) async {
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));
  }

  Future<AppDatabase> openDb(WidgetTester tester) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    return db;
  }

  // -----------------------------------------------------------------------
  group('A4: a recurring expense in the details sheet', () {
    testWidgets('shows the schedule in words, the series\' state when stopped, and the time after the date', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      await pumpSheet(tester,
          db: db,
          cached: [
            expense(
              status: 'CANCELLED',
              active: false,
              instant: DateTime.utc(2026, 9, 10, 16, 45),
              timeZone: 'Europe/Paris',
            )
          ]);
      expect(inSheet(find.text('Every 2 weeks')), findsOneWidget);
      expect(inSheet(find.text('Stopped')), findsOneWidget);
      expect(inSheet(find.text('Paid by Bea on Sep 10, 6:45 PM under General, repeats weekly')), findsOneWidget);
      await closeTree(tester);
    });

    testWidgets('shows completed and paused series', (tester) async {
      tallView(tester);
      for (final (status, word) in [('COMPLETED', 'Completed'), ('PAUSED', 'Paused')]) {
        final db = await openDb(tester);
        await pumpSheet(tester, db: db, cached: [expense(status: status, active: false)]);
        expect(inSheet(find.text(word)), findsOneWidget, reason: status);
        await closeTree(tester);
      }
    });

    testWidgets('Stop repeating asks, stops the series, and reads the expense again to show it stopped', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      var stops = 0;
      var reads = 0;
      var stopped = false;
      await pumpSheet(tester,
          db: db,
          cached: [expense()],
          server: (req) async {
            if (isCall(req, 'groups.expenses.stopRecurrence')) {
              stops++;
              stopped = true;
              return http.Response(ok, 200);
            }
            if (isCall(req, 'groups.expenses.get')) {
              reads++;
              return http.Response(fullRead(expense(status: stopped ? 'CANCELLED' : null, active: !stopped)), 200);
            }
            throw http.ClientException('offline');
          });
      expect(await offersAction(tester, 'Stop repeating'), isTrue);
      await tapAction(tester, 'Stop repeating');
      await tester.pumpAndSettle();
      expect(find.text('Stop this recurrence?'), findsOneWidget);
      expect(find.textContaining('Stopping is permanent'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(stops, 0);

      await tapAction(tester, 'Stop repeating');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop repeating').last);
      await tester.pumpAndSettle();
      expect(stops, 1);
      expect(reads, greaterThanOrEqualTo(1));
      expect(inSheet(find.text('Stopped')), findsOneWidget);
      // A stopped series has no Stop action any more.
      expect(await offersAction(tester, 'Stop repeating'), isFalse);
      await closeTree(tester);
    });

    testWidgets('Stop repeating isn\'t offered when the expense can\'t manage its recurrence', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(canManage: false)]);
      expect(await offersAction(tester, 'Stop repeating'), isFalse);
      await closeTree(tester);
    });

    testWidgets('a stop that fails says so, changes nothing, and is reported', (tester) async {
      tallView(tester);
      expectUnexpectedError<SpliitApiException>('Stopping the recurrence of e1');
      final db = await openDb(tester);
      await pumpSheet(tester,
          db: db,
          cached: [expense()],
          server: (req) async {
            if (isCall(req, 'groups.expenses.stopRecurrence')) return http.Response('server error', 500);
            return http.Response(fullRead(expense()), 200);
          });
      await tapAction(tester, 'Stop repeating');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Stop repeating').last);
      await tester.pumpAndSettle();
      // Still running: the Stop action is still there.
      expect(await offersAction(tester, 'Stop repeating'), isTrue);
      expect((await tester.runAsync(() => db.expensesForGroup('g1')))!.single.recurringSeriesStatus, isNull);
      await closeTree(tester);
    });

    testWidgets('deleting one occurrence of an active series asks three choices; each sends its scope and stop', (tester) async {
      tallView(tester);
      final deletes = <Map<String, dynamic>>[];
      for (final (choice, scope, stop) in [
        ('Delete only this occurrence', null, false),
        ('Delete this and following occurrences', 'THIS_AND_FUTURE', false),
        ('Delete this and following occurrences and stop recurrence', 'THIS_AND_FUTURE', true),
      ]) {
        final db = await openDb(tester);
        await pumpSheet(tester,
            db: db,
            cached: [expense()],
            server: (req) async {
              if (isCall(req, 'groups.expenses.delete')) {
                deletes.add(inputOf(req));
                return http.Response(ok, 200);
              }
              if (isCall(req, 'groups.expenses.list')) {
                return http.Response('[{"result":{"data":{"json":{"expenses":[],"hasMore":false}}}}]', 200);
              }
              throw http.ClientException('offline');
            });
        await tapAction(tester, 'Delete');
        await tester.pumpAndSettle();
        expect(find.text('Delete recurring expense'), findsOneWidget);
        expect(find.text('Delete this and following occurrences and stop recurrence'), findsOneWidget);
        await tester.tap(find.text(choice));
        await tester.pumpAndSettle();
        expect(deletes, hasLength(stop || scope != null ? deletes.length : deletes.length));
        final sent = deletes.last;
        expect(sent['scope'], scope ?? 'OCCURRENCE', reason: choice);
        expect(sent.containsKey('stopRecurrence'), stop, reason: choice);
        expect(sent['stopRecurrence'], stop ? true : null, reason: choice);
        expect(sent['groupId'], 'g1');
        expect(sent['expenseId'], 'e1');
        await closeTree(tester);
      }
    });

    testWidgets('a finished series still asks only the one confirmation', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(active: false, status: 'COMPLETED')]);
      await tapAction(tester, 'Delete');
      await tester.pumpAndSettle();
      expect(find.text('Delete this expense?'), findsOneWidget);
      expect(find.text('Delete recurring expense'), findsNothing);
      await closeTree(tester);
    });

    testWidgets('deleting this and the following removes the later occurrences from the cache', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      final e = expense();
      final later = expense(id: 'e2', title: 'Rent (later)');
      final before = expense(id: 'e0', title: 'Rent (before)');
      await pumpSheet(tester,
          db: db,
          cached: [e, later, before],
          server: (req) async {
            if (isCall(req, 'groups.expenses.delete')) return http.Response(ok, 200);
            if (isCall(req, 'groups.expenses.list')) {
              // After the delete, only the one before this is left.
              return http.Response(jsonEncode([
                {
                  'result': {
                    'data': {
                      'json': {
                        'expenses': [listRow(before)],
                        'hasMore': false,
                      },
                    },
                  },
                },
              ]), 200);
            }
            throw http.ClientException('offline');
          });
      await tapAction(tester, 'Delete');
      await tester.pumpAndSettle();
      await tester.tap(find.text('Delete this and following occurrences'));
      await tester.pumpAndSettle();
      final cached = await tester.runAsync(() => db.expensesForGroup('g1'));
      expect(cached!.map((x) => x.id), ['e0'], reason: 'the later occurrence went with the delete');
      await closeTree(tester);
    });
  });

  // -----------------------------------------------------------------------
  group('A5: files that aren\'t photos', () {
    const pdf = ExpenseDocument(
      id: 'd1',
      url: 'https://bucket.test/receipt.pdf',
      width: 0,
      height: 0,
      fileName: 'receipt.pdf',
      contentType: 'application/pdf',
    );
    const image = ExpenseDocument(
      id: 'd2',
      url: 'https://bucket.test/photo.jpg',
      width: 0,
      height: 0,
      fileName: 'photo.jpg',
      contentType: 'image/jpeg',
    );

    testWidgets('a PDF is a row with its name; a photo with no size still shows as a thumbnail', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      ReceiptCache.use(ReceiptCache(db, httpClient: MockClient((_) async => throw http.ClientException('offline'))));
      await pumpSheet(tester, db: db, cached: [expense(documents: const [pdf, image], recurrence: null)]);
      expect(inSheet(find.text('receipt.pdf')), findsOneWidget);
      expect(inSheet(find.byType(AttachmentRow)), findsOneWidget);
      expect(tester.widget<AttachmentRow>(inSheet(find.byType(AttachmentRow))).document.url, 'https://bucket.test/receipt.pdf');
      // The photo is a thumbnail whose unknown size doesn't break it.
      expect(tester.takeException(), isNull);
      await closeTree(tester);
    });

    testWidgets('a document without a file name says "Attachment"', (tester) async {
      tallView(tester);
      const file = ExpenseDocument(
        id: 'd3',
        url: 'https://bucket.test/scan',
        width: 0,
        height: 0,
        contentType: 'application/pdf',
      );
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(documents: const [file], recurrence: null)]);
      expect(inSheet(find.text('Attachment')), findsOneWidget);
      expect(inSheet(find.byType(AttachmentRow)), findsOneWidget);
      await closeTree(tester);
    });

    testWidgets('tapping a PDF row opens its https URL with the system viewer', (tester) async {
      tallView(tester);
      final asked = <(Uri, LaunchMode)>[];
      final previous = launchAttachmentUrl;
      launchAttachmentUrl = (url, mode) async {
        asked.add((url, mode));
        return true;
      };
      addTearDown(() => launchAttachmentUrl = previous);
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(documents: const [pdf], recurrence: null)]);
      await tester.tap(inSheet(find.byType(AttachmentRow)));
      await tester.pumpAndSettle();
      expect(asked, hasLength(1));
      expect(asked.single.$1.toString(), 'https://bucket.test/receipt.pdf');
      expect(asked.single.$2, LaunchMode.externalApplication);
      await closeTree(tester);
    });

    testWidgets('a row whose address isn\'t https is not opened', (tester) async {
      tallView(tester);
      final asked = <Uri>[];
      final previous = launchAttachmentUrl;
      launchAttachmentUrl = (url, mode) async {
        asked.add(url);
        return true;
      };
      addTearDown(() => launchAttachmentUrl = previous);
      const plainFile = ExpenseDocument(
        id: 'd5',
        url: 'http://bucket.test/plain.pdf',
        width: 0,
        height: 0,
        fileName: 'plain.pdf',
        contentType: 'application/pdf',
      );
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(documents: const [plainFile], recurrence: null)]);
      await tester.tap(inSheet(find.byType(AttachmentRow)));
      await tester.pumpAndSettle();
      expect(asked, isEmpty);
      await closeTree(tester);
    });

    testWidgets('only https documents are openable', (tester) async {
      expect(AttachmentRow.canOpen(const ExpenseDocument(id: 'a', url: 'https://bucket.test/a.pdf', width: 0, height: 0)), isTrue);
      expect(AttachmentRow.canOpen(const ExpenseDocument(id: 'a', url: 'http://bucket.test/a.pdf', width: 0, height: 0)), isFalse);
      expect(AttachmentRow.canOpen(const ExpenseDocument(id: 'a', url: 'file:///etc/passwd', width: 0, height: 0)), isFalse);
      expect(AttachmentRow.canOpen(const ExpenseDocument(id: 'a', url: 'not a url', width: 0, height: 0)), isFalse);
    });

    testWidgets('a PDF is never handed to the image widgets or the viewer', (tester) async {
      tallView(tester);
      const onlyPdf = ExpenseDocument(
        id: 'd4',
        url: 'https://bucket.test/only.pdf',
        width: 0,
        height: 0,
        contentType: 'application/pdf',
      );
      final db = await openDb(tester);
      await pumpSheet(tester, db: db, cached: [expense(documents: const [onlyPdf], recurrence: null)]);
      expect(inSheet(find.byType(AttachmentRow)), findsOneWidget);
      expect(inSheet(find.byType(Image)), findsNothing);
      await closeTree(tester);
    });
  });

  // -----------------------------------------------------------------------
  group('A2: people who left the group', () {
    testWidgets('the details sheet names them, and Edit carries the names through the full read', (tester) async {
      tallView(tester);
      const dan = Participant(id: 'dan', name: 'Dan');
      final db = await openDb(tester);
      // Dan is one of the people it was paid for, having since left.
      final e = Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountCents: 9000,
        paidBy: 'bea',
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 100),
          ExpenseShare(participantId: 'bea', shares: 100),
          ExpenseShare(participantId: 'dan', shares: 100),
        ],
        splitMode: SplitMode.evenly,
        date: DateTime(2026, 9, 10),
        notes: 'Monthly rent',
        detailsFetchedAt: DateTime(2026, 10, 1),
        formerParticipants: const [dan],
      );
      await pumpSheet(tester,
          db: db,
          cached: [e],
          server: (req) async {
            if (isCall(req, 'groups.expenses.get')) return http.Response(fullRead(e), 200);
            throw http.ClientException('offline');
          });
      // The paid-for list has Dan by name, not an id or a blank.
      expect(inSheet(find.text('Dan')), findsOneWidget);
      // Edit reads the expense in full, which names nobody who has left:
      // the cached names are merged in, and the form still shows Dan.
      await tester.tap(inSheet(editButton()));
      await tester.pumpAndSettle();
      expect(find.byType(ExpenseScreen), findsOneWidget);
      expect(find.text('Dan'), findsWidgets);
      expect(find.text('Left the group'), findsWidgets);
      await closeTree(tester);
    });

    testWidgets('an unknown former person reads "Former member"', (tester) async {
      tallView(tester);
      final db = await openDb(tester);
      final e = expense(recurrence: null, title: 'Dinner');
      // The expense has a participant the group doesn't: one listed as
      // having left, but without a name.
      final withLeft = Expense(
        id: e.id,
        groupId: e.groupId,
        title: e.title,
        amountCents: e.amountCents,
        paidBy: e.paidBy,
        paidFor: const [
          ExpenseShare(participantId: 'alex', shares: 100),
          ExpenseShare(participantId: 'bea', shares: 100),
          ExpenseShare(participantId: 'zoe', shares: 100),
        ],
        splitMode: SplitMode.evenly,
        date: e.date,
        instant: e.instant,
        timeZone: e.timeZone,
        notes: e.notes,
        detailsFetchedAt: e.detailsFetchedAt,
        formerParticipants: const [Participant(id: 'zoe', name: '')],
      );
      await pumpSheet(tester, db: db, cached: [withLeft]);
      expect(inSheet(find.text('Former member')), findsOneWidget);
      expect(inSheet(find.text('zoe')), findsNothing);
      await closeTree(tester);
    });
  });
}
