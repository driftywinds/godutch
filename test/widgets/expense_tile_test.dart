import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:lucide_icons_flutter/lucide_icons.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/models/category.dart';
import 'package:godutch/models/expense.dart';
import 'package:godutch/models/group.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/expense_list.dart';
import 'package:godutch/widgets/participant_colors.dart';

// #207: an expense row in two lines -- what you lent or owe, who paid,
// and marks for repeats, receipts and notes.
void main() {
  const general = Category(id: 0, name: 'General', grouping: 'Uncategorized');

  // $30.00 split evenly three ways: $10.00 each.
  Expense expense({
    String paidBy = 'me',
    bool settlement = false,
    RecurrenceRule recurrence = RecurrenceRule.none,
    int documents = 0,
    String notes = '',
    bool pending = false,
    bool syncFailed = false,
    List<String> paidFor = const ['me', 'jo', 'al'],
  }) =>
      Expense(
        id: 'e1',
        groupId: 'g1',
        title: 'Dinner',
        amountCents: 3000,
        paidBy: paidBy,
        paidFor: [for (final p in paidFor) ExpenseShare(participantId: p, shares: 1)],
        date: DateTime(2026, 10, 6),
        isSettlement: settlement,
        recurrenceRule: recurrence,
        documentCount: documents,
        notes: notes,
        pending: pending,
        syncFailed: syncFailed,
      );

  // What a screen reader says for the row.
  String spoken(WidgetTester tester) => tester.getSemantics(find.byType(ListTile)).label;

  // B2: the list names who paid from the expenses too, so someone who left the
  // group is still named instead of showing nothing.
  testWidgets('a former member who paid is still named on the row', (tester) async {
    final e = Expense(
      id: 'e1',
      groupId: 'g1',
      title: 'Dinner',
      amountCents: 3000,
      paidBy: 'zoe',
      paidFor: const [ExpenseShare(participantId: 'me', shares: 1)],
      date: DateTime(2026, 10, 6),
      formerParticipants: const [Participant(id: 'zoe', name: 'Zoe')],
    );
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseDateList(
          expenses: [e],
          currency: r'$',
          decimalDigits: 2,
          categoryFor: (_) => general,
          activeUserId: 'me',
          participants: const [Participant(id: 'me', name: 'Me')],
          onTap: (_) {},
        ),
      ),
    ));
    await tester.pumpAndSettle();

    expect(find.textContaining('Zoe'), findsOneWidget);
    expect(find.textContaining('zoe'), findsNothing);
  });

  /// The people of `pump`'s group, by id.
  const groupPeople = {'me': 'Me', 'jo': 'Jo', 'al': 'Al'};

  /// The names a row can show: the group's, then a former member's own.
  Map<String, String> namesFor(Expense e) => {
        ...groupPeople,
        for (final p in e.formerParticipants) if (p.name.isNotEmpty) p.id: p.name,
      };

  Future<void> pump(WidgetTester tester, Expense e,
      {String? activeUserId = 'me',
      Category category = general,
      ThemeData? theme}) async {
    await tester.pumpWidget(MaterialApp(
      theme: theme ?? goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: e,
          category: category,
          currency: r'$',
          decimalDigits: 2,
          names: namesFor(e),
          groupPersonIds: groupPeople.keys.toSet(),
          activeUserId: activeUserId,
          onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
  }

  // #224: a settlement isn't an expense, and looks it.
  testWidgets('a settlement: a fixed emerald banknote, an italic title',
      (tester) async {
    const groceries = Category(id: 9, name: 'Groceries', grouping: 'Food and Drink');
    await pump(tester, expense(settlement: true), category: groceries);
    final icon = tester.widget<Icon>(find.byIcon(LucideIcons.banknote));
    expect(icon.color, goDutchLightTheme.colorScheme.primary);
    expect(find.byIcon(LucideIcons.shoppingCart), findsNothing);
    TextStyle titleStyle(WidgetTester tester) {
      final title = tester.widget<Text>(find.byWidgetPredicate(
          (w) => w is Text && (w.textSpan?.toPlainText() ?? '').startsWith('Dinner')));
      return (title.style ?? (title.textSpan! as TextSpan).children!.first.style)!;
    }
    final title = titleStyle(tester);
    expect(title.fontStyle, FontStyle.italic);
    expect(title.fontWeight, FontWeight.w400);

    await pump(tester, expense(settlement: true), category: groceries, theme: goDutchDarkTheme);
    expect(tester.widget<Icon>(find.byIcon(LucideIcons.banknote)).color,
        goDutchDarkTheme.colorScheme.primary);

    // An expense keeps its category's icon and a bold title.
    await pump(tester, expense(), category: groceries);
    expect(find.byIcon(LucideIcons.shoppingCart), findsOneWidget);
    expect(titleStyle(tester).fontStyle, isNull);
    expect(titleStyle(tester).fontWeight, FontWeight.w600);
  });

  /// The row's texts after its title, as a screen reader would read them.
  String secondLine(WidgetTester tester) => tester
      .widgetList<Text>(find.descendant(of: find.byType(ListTile), matching: find.byType(Text)))
      .map((t) => t.textSpan?.toPlainText() ?? t.data!)
      .join(' | ');

  testWidgets('paid by you: "You", and what the others owe you, in green', (tester) async {
    await pump(tester, expense());
    expect(secondLine(tester), contains('Paid by you · split between 3 people'));
    expect(find.text('Oct 6'), findsOneWidget);
    expect(spoken(tester), 'Dinner. You paid \$30.00 on Oct 6, 2026, General. Split between 3 people. You lent \$20.00.');
    expect(tester.widget<Text>(find.text('\$20.00')).style!.color,
        SpliitColors.light.moneyPositive);
  });

  testWidgets('someone else paid: their name, and your share in red', (tester) async {
    await pump(tester, expense(paidBy: 'jo'));
    expect(secondLine(tester), contains('Paid by Jo · split between 3 people'));
    expect(spoken(tester), 'Dinner. Jo paid \$30.00 on Oct 6, 2026, General. Split between 3 people. You owe \$10.00.');
    expect(tester.widget<Text>(find.text('\$10.00')).style!.color,
        SpliitColors.light.moneyNegative);
  });

  testWidgets('a group of four split between all of them says "everyone", as the web does', (tester) async {
    final four = {'me': 'Ana', 'jo': 'Zoe', 'al': 'Bea', 'bo': 'Cy'};
    final e = Expense(
      id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 3000, paidBy: 'me',
      paidFor: [for (final id in four.keys) ExpenseShare(participantId: id, shares: 1)],
      date: DateTime(2026, 10, 6),
    );
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: e, category: general, currency: r'$', decimalDigits: 2,
          names: four, groupPersonIds: four.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('Paid by you · split between everyone'));
    expect(spoken(tester), 'Dinner. You paid \$30.00 on Oct 6, 2026, General. Split between everyone. You lent \$22.50.');
    // Three of the four is not everyone: the web names them below four.
    await pump(tester, e.copyWith(paidFor: const [
      ExpenseShare(participantId: 'me', shares: 1),
      ExpenseShare(participantId: 'jo', shares: 1),
      ExpenseShare(participantId: 'al', shares: 1),
    ]));
    expect(secondLine(tester), isNot(contains('everyone')));
    expect(secondLine(tester), contains('3 people'));
  });

  testWidgets('three or more people who are not everyone are counted', (tester) async {
    final six = {for (final id in ['me', 'jo', 'al', 'bo', 'cy', 'di']) id: id.toUpperCase()};
    final e = Expense(
      id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 3000, paidBy: 'jo',
      paidFor: [for (final id in ['me', 'jo', 'al']) ExpenseShare(participantId: id, shares: 1)],
      date: DateTime(2026, 10, 6),
    );
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: e, category: general, currency: r'$', decimalDigits: 2,
          names: six, groupPersonIds: six.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('Paid by JO · split between 3 people'));
    expect(spoken(tester), contains('Split between 3 people.'));
    // The whole group of six being in it says everyone too.
    final all = e.copyWith(paidFor: [for (final id in six.keys) ExpenseShare(participantId: id, shares: 1)]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: all, category: general, currency: r'$', decimalDigits: 2,
          names: six, groupPersonIds: six.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('split between everyone'));
  });

  testWidgets('a settlement reads who paid whom, with no split', (tester) async {
    await pump(tester, expense(paidBy: 'jo', settlement: true, paidFor: ['me']));
    expect(secondLine(tester), contains('Jo paid you'));
    expect(secondLine(tester), isNot(contains('split')));
    expect(spoken(tester), 'Dinner. Jo paid back \$30.00 on Oct 6, 2026, General.');
    await pump(tester, expense(settlement: true, paidFor: ['al']));
    expect(secondLine(tester), contains('You paid Al'));
  });

  testWidgets('the repeat mark is small, and only an active series has it', (tester) async {
    Expense series({String? status, bool inSeries = true}) => Expense(
          id: 'e1', groupId: 'g1', title: 'Rent', amountCents: 3000, paidBy: 'jo',
          paidFor: const [ExpenseShare(participantId: 'jo', shares: 1), ExpenseShare(participantId: 'al', shares: 1)],
          date: DateTime(2026, 10, 6),
          recurrenceRule: RecurrenceRule.monthly,
          recurringSeriesId: inSeries ? 's1' : null,
          recurringSeriesStatus: status,
        );
    await pump(tester, series(status: 'ACTIVE'));
    final mark = tester.widget<Icon>(find.byIcon(LucideIcons.repeat));
    expect(mark.size, lessThan(20));
    expect(spoken(tester), endsWith('Repeats.'));
    await pump(tester, series(status: 'CANCELLED'));
    expect(find.byIcon(LucideIcons.repeat), findsNothing);
    expect(spoken(tester), isNot(contains('Repeats')));
    await pump(tester, series(status: 'COMPLETED'));
    expect(find.byIcon(LucideIcons.repeat), findsNothing);
    await pump(tester, series(inSeries: false));
    expect(find.byIcon(LucideIcons.repeat), findsNothing);
  });

  testWidgets('a former member is named on either side of the split', (tester) async {
    final e = Expense(
      id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 3000, paidBy: 'zoe',
      paidFor: const [ExpenseShare(participantId: 'zoe', shares: 1), ExpenseShare(participantId: 'al', shares: 1)],
      date: DateTime(2026, 10, 6),
      formerParticipants: const [Participant(id: 'zoe', name: 'Zoe')],
    );
    await pump(tester, e);
    expect(secondLine(tester), contains('Paid by Zoe · split between Zoe and Al'));
    expect(find.textContaining('zoe'), findsNothing);
    expect(spoken(tester), contains('Zoe paid \$30.00'));
  });

  testWidgets('without the group\'s people the row still shows the day, and leaves out the paid-by line',
      (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: expense(paidBy: 'jo', paidFor: ['jo', 'al']),
          category: general,
          currency: r'$',
          decimalDigits: 2,
          activeUserId: 'me',
          onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(find.text('Oct 6'), findsOneWidget);
    // Without the group's people the row has no names: it leaves out the
    // paid-by line, and still shows the day and the amount.
    expect(secondLine(tester), isNot(contains('Paid by')));
    expect(secondLine(tester), isNot(contains('split')));
    expect(secondLine(tester), contains('\$30.00'));
    expect(spoken(tester), 'Dinner. \$30.00 on Oct 6, 2026, General.');
  });

  testWidgets('nothing lent or owed when you are not in it, or nobody is you',
      (tester) async {
    await pump(tester, expense(paidBy: 'jo', paidFor: ['jo', 'al']));
    expect(find.text('\$10.00'), findsNothing);
    expect(find.text('\$15.00'), findsNothing);

    await pump(tester, expense(), activeUserId: null);
    expect(find.text('\$20.00'), findsNothing);
    expect(secondLine(tester), contains('Paid by Me · split between 3 people'));
  });

  testWidgets('a settlement shows who paid whom but no lent or owed amount', (tester) async {
    await pump(tester, expense(paidBy: 'jo', settlement: true, paidFor: ['me']));
    expect(find.text('\$10.00'), findsNothing);
  });

  testWidgets('marks for receipts, notes and an active series, only when there are some',
      (tester) async {
    await pump(tester, expense());
    expect(spoken(tester), isNot(anyOf(contains('receipts'), contains('notes'))));

    await pump(tester, expense(recurrence: RecurrenceRule.monthly, documents: 2, notes: 'Tip included'));
    expect(spoken(tester), endsWith('Has receipts. Has notes.'));
    await pump(tester, expense(paidBy: 'jo', documents: 1, notes: 'x'));
  });

  testWidgets('a pending or failed expense shows its sync state beside the amounts',
      (tester) async {
    await pump(tester, expense(paidBy: 'jo', pending: true));
    expect(secondLine(tester), contains('syncing…'));
    expect(secondLine(tester), contains('Paid by Jo · split between 3 people'));
    expect(spoken(tester), 'Dinner. Jo paid \$30.00 on Oct 6, 2026, General. Split between 3 people. You owe \$10.00. syncing…');

    await pump(tester, expense(paidBy: 'jo', pending: true, syncFailed: true));
    expect(secondLine(tester), contains('sync failed'));
  });

  testWidgets('a long payment is cut short on the names; the amounts stay whole', (tester) async {
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: expense(paidBy: 'jo'),
          category: general,
          currency: r'$',
          decimalDigits: 2,
          names: const {
            'me': 'Bartholomew Montgomery-Fitzwilliam the Third',
            'jo': 'Jo', 'al': 'Al',
          },
          groupPersonIds: const {'me', 'jo', 'al'},
          activeUserId: 'me',
          onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    final name = tester.widget<Text>(find.textContaining('Paid by'));
    expect(name.maxLines, 1);
    expect(name.overflow, TextOverflow.ellipsis);
    expect(name.data, contains('Paid by Jo'));
    expect(find.text('\$10.00'), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
  group('participantColors', () {
    final people = [
      for (final id in ['a', 'b', 'c', 'd', 'e', 'f', 'g', 'h', 'i']) Participant(id: id, name: id),
    ];

    test('each takes the next of the seven by name, starting over; you are emerald in place of yours',
        () {
      final colors = participantColors(people, 'c');
      expect(colors['c'], monogramPalette[0]);
      final others = monogramPalette.sublist(1);
      expect([for (final id in ['a', 'b', 'd', 'e', 'f', 'g', 'h', 'i', 'j']) colors[id]],
          [others[0], others[1], others[3], others[4], others[5], others[6], others[0], others[1], null]);
    });

    test('picking someone else as you recolors only the two of you (#218)', () {
      final asC = participantColors(people, 'c');
      final asE = participantColors(people, 'e');
      final none = participantColors(people, null);
      for (final id in ['a', 'b', 'd', 'f', 'g', 'h', 'i']) {
        expect(asE[id], asC[id], reason: id);
        expect(asE[id], none[id], reason: id);
      }
      expect(asE['c'], none['c']);
      expect(asE['e'], monogramPalette[0]);
    });

    test('with nobody as you, nobody is emerald', () {
      final colors = participantColors(people, null);
      expect(colors.values, isNot(contains(monogramPalette[0])));
      expect(colors['a'], monogramPalette[1]);
    });

    test('by name, so the server\'s changing order doesn\'t recolor anyone', () {
      const yu = Participant(id: 'p1', name: 'Yu');
      const jenny = Participant(id: 'p2', name: 'Jenny');
      const helen = Participant(id: 'p3', name: 'helen');
      final one = participantColors([yu, jenny, helen], null);
      expect(participantColors([jenny, helen, yu], null), one);
      expect([one['p3'], one['p2'], one['p1']], monogramPalette.sublist(1, 4));
    });
  });

  testWidgets('a screen reader hears the title first, then a sentence of who paid',
      (tester) async {
    await pump(tester,
        expense(paidBy: 'jo', recurrence: RecurrenceRule.monthly, documents: 1, notes: 'x'));
    expect(spoken(tester),
        'Dinner. Jo paid \$30.00 on Oct 6, 2026, General. Split between 3 people. You owe \$10.00. '
        'Has receipts. Has notes.');
  });

  testWidgets('a settlement is read as paid back', (tester) async {
    await pump(tester, expense(paidBy: 'jo', settlement: true, paidFor: ['me']));
    expect(spoken(tester), 'Dinner. Jo paid back \$30.00 on Oct 6, 2026, General.');
    await pump(tester, expense(settlement: true, paidFor: ['al']));
    expect(spoken(tester), 'Dinner. You paid back \$30.00 on Oct 6, 2026, General.');
  });

  testWidgets('a payer the group doesn\'t know is left out of the sentence', (tester) async {
    await pump(tester, expense(paidBy: 'gone'), activeUserId: null);
    expect(spoken(tester), 'Dinner. Former member paid \$30.00 on Oct 6, 2026, General. Split between 3 people.');
  });

  testWidgets('in Chinese, the sentences end with 。', (tester) async {
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('zh'),
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: expense(paidBy: 'jo'),
          category: general,
          currency: r'$',
          decimalDigits: 2,
          names: namesFor(expense(paidBy: 'jo')),
          groupPersonIds: groupPeople.keys.toSet(),
          activeUserId: 'me',
          onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(spoken(tester), startsWith('Dinner。Jo 于 2026年10月6日 支付 \$30.00，'));
    expect(spoken(tester), endsWith('。您应付 \$10.00。'));
  });

  // #208 review: at phone widths and large text sizes rows must neither
  // overflow nor let an amount run into the payment beside it.
  testWidgets('the day is on the row, beside what you lent or owe', (tester) async {
    await pump(tester, expense(paidBy: 'jo'));
    expect(find.text('Oct 6'), findsOneWidget);
    final day = tester.getRect(find.text('Oct 6'));
    final owe = tester.getRect(find.text('\$10.00'));
    expect((day.center.dy - owe.center.dy).abs(), lessThan(4), reason: 'the day and your part share a line');
    expect(owe.left, greaterThan(day.right));
  });

  testWidgets('mid-sentence the active user reads "you"; the split names them first', (tester) async {
    await pump(tester, expense(paidBy: 'jo', paidFor: ['jo', 'me']));
    expect(secondLine(tester), contains('Paid by Jo · split between you and Jo'));
    expect(secondLine(tester), isNot(contains('Me ')));
    // One person paid for: the web's "paid for" sentence.
    await pump(tester, expense(paidBy: 'jo', paidFor: ['me']));
    expect(secondLine(tester), contains('Paid by Jo · paid for you'));
    // Money coming in reads "Received by".
    final income = expense(paidBy: 'jo', paidFor: ['me', 'al']).copyWith(amountCents: -3000);
    await pump(tester, income);
    expect(secondLine(tester), contains('Received by Jo · allocated to you and Al'));
  });

  testWidgets('the whole group is "everyone" from four people; the active user comes first', (tester) async {
    final four = {'jo': 'Zoe', 'al': 'Bea', 'bo': 'Cy', 'me': 'Ana'};
    Expense all() => Expense(
          id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 3000, paidBy: 'jo',
          paidFor: [for (final id in four.keys) ExpenseShare(participantId: id, shares: 1)],
          date: DateTime(2026, 10, 6),
        );
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      builder: (_, child) => MediaQuery(
          data: const MediaQueryData(size: Size(360, 800)), child: child!),
      home: Scaffold(
        body: ExpenseTile(
          expense: all(), category: general, currency: r'$', decimalDigits: 2,
          names: four, groupPersonIds: four.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('Paid by Zoe · split between everyone'));
    // Three of the four, the active user last in the list: named, you first.
    final three = all().copyWith(paidFor: const [
      ExpenseShare(participantId: 'bo', shares: 1),
      ExpenseShare(participantId: 'me', shares: 1),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: three, category: general, currency: r'$', decimalDigits: 2,
          names: four, groupPersonIds: four.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('Paid by Zoe · split between you and Cy'));
    // Two others and no you: the count from three on.
    final others = all().copyWith(paidFor: const [
      ExpenseShare(participantId: 'jo', shares: 1),
      ExpenseShare(participantId: 'al', shares: 1),
      ExpenseShare(participantId: 'bo', shares: 1),
    ]);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: Scaffold(
        body: ExpenseTile(
          expense: others, category: general, currency: r'$', decimalDigits: 2,
          names: four, groupPersonIds: four.keys.toSet(), activeUserId: 'me', onTap: () {},
        ),
      ),
    ));
    await tester.pumpAndSettle();
    expect(secondLine(tester), contains('Paid by Zoe · split between 3 people'));
  });

  group('fits a phone', () {
    for (final width in [320.0, 360.0, 390.0]) {
      for (final scale in [1.0, 1.5, 2.0]) {
        for (final dark in [false, true]) {
          testWidgets('${width.toInt()} wide, text at ${scale}x${dark ? ', dark' : ''}', (tester) async {
            tester.view.physicalSize = Size(width * 3, 1600 * 3);
            tester.view.devicePixelRatio = 3;
            addTearDown(tester.view.reset);
            final e = Expense(
              id: 'e1', groupId: 'g1', title: 'A very long dinner title that keeps going',
              amountCents: 3000, paidBy: 'jo',
              paidFor: const [
                ExpenseShare(participantId: 'me', shares: 1),
                ExpenseShare(participantId: 'jo', shares: 1),
                ExpenseShare(participantId: 'al', shares: 1),
              ],
              date: DateTime(2026, 10, 6),
              recurrenceRule: RecurrenceRule.monthly, recurringSeriesId: 's1', recurringSeriesStatus: 'ACTIVE',
              documentCount: 1,
            );
            await tester.pumpWidget(MaterialApp(
              theme: dark ? goDutchDarkTheme : goDutchLightTheme,
              localizationsDelegates: AppLocalizations.localizationsDelegates,
              supportedLocales: AppLocalizations.supportedLocales,
              home: MediaQuery.withClampedTextScaling(
                minScaleFactor: scale,
                maxScaleFactor: scale,
                child: Scaffold(
                  body: ExpenseDateList(
                    expenses: [e],
                    currency: r'$',
                    decimalDigits: 2,
                    categoryFor: (_) => general,
                    participants: const [
                      Participant(id: 'me', name: 'Me'),
                      Participant(id: 'jo', name: 'Bartholomew Montgomery'),
                      Participant(id: 'al', name: 'Al'),
                    ],
                    activeUserId: 'me',
                    onTap: (_) {},
                  ),
                ),
              ),
            ));
            await tester.pumpAndSettle();
            expect(tester.takeException(), isNull);

            // The fixed three-line row: the payment, the day and your part
            // never overlap, and nothing is cut off an amount.
            final owe = tester.getRect(find.text('\$10.00'));
            final payment = tester.getRect(find.textContaining('Paid by '));
            final day = tester.getRect(find.text('Oct 6'));
            final row = tester.getRect(find.byType(ExpenseTile));
            expect(owe.overlaps(payment), isFalse, reason: '$owe overlaps $payment');
            expect(owe.overlaps(day), isFalse, reason: '$owe overlaps $day');
            expect(payment.overlaps(day), isFalse, reason: '$payment overlaps $day');
            expect(payment.overlaps(owe), isFalse, reason: '$payment overlaps $owe');
            // With large text the day wraps beside or under the amount; it
            // never overlaps either of them (checked above).
            expect(payment.center.dy, lessThan(owe.center.dy));
            for (final part in [owe, payment, day]) {
              expect(row.contains(part.topLeft) && row.contains(part.bottomRight - const Offset(1, 1)),
                  isTrue,
                  reason: '$part outside $row');
            }
          });
        }
      }
    }
  });
}

