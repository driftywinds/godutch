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
import 'package:godutch/screens/expense_form/currency_card.dart';
import 'package:godutch/screens/expense_form/items_card.dart';
import 'package:godutch/screens/expense_form/split_card.dart';
import 'package:godutch/screens/expense_screen.dart';
import 'package:godutch/sync/outbox.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/grouped_section.dart';

// E2: the form in the web's order, the title focused first with "next" to
// the amount, the items row when empty, and the evenly-split summary.
void main() {
  const group = Group(
    id: 'g1',
    name: 'Banff Trip',
    currency: '€',
    currencyCode: 'EUR',
    participants: [
      Participant(id: 'alex', name: 'Alex'),
      Participant(id: 'bea', name: 'Bea'),
      Participant(id: 'cid', name: 'Cid'),
    ],
  );

  Future<AppDatabase> open(WidgetTester tester, {Expense? editing, Group g = group, ThemeData? theme}) async {
    final db = AppDatabase(NativeDatabase.memory());
    addTearDown(db.close);
    await db.cacheGroup(g);
    final client = SpliitClient(
      baseUrl: 'https://example.test',
      httpClient: MockClient((req) async => throw http.ClientException('offline')),
    );
    await tester.pumpWidget(MaterialApp(
      locale: const Locale('en'),
      theme: theme,
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: ExpenseScreen(
        client: client,
        db: db,
        outbox: Outbox(db, client, groupId: 'g1'),
        group: g,
        activeUserId: 'alex',
        existingExpense: editing,
      ),
    ));
    await tester.pumpAndSettle();
    return db;
  }

  double top(WidgetTester tester, Finder f) => tester.getTopLeft(f.first).dy;

  testWidgets('the cards come in the web\'s order: title and amount, details, items, split, receipts, notes',
      (tester) async {
    await open(tester);
    final title = find.widgetWithText(TextFormField, 'Title');
    final amount = find.byKey(CurrencyCard.amountFieldKey);
    final currency = find.text('Euro');
    final category = find.widgetWithText(GroupedRow, 'Category');
    final date = find.byKey(ExpenseScreen.dateRowKey);
    final time = find.byKey(ExpenseScreen.timeRowKey);
    final repeat = find.byKey(ExpenseScreen.repeatRowKey);
    final items = find.byKey(ItemsCard.itemsCardAddItemsKey);
    final split = find.widgetWithText(GroupedSection, 'Split between');
    final receipts = find.widgetWithText(GroupedSection, 'Receipts');
    final notes = find.widgetWithText(GroupedSection, 'Notes');
    final order = [
      title,
      amount,
      currency,
      category,
      date,
      time,
      repeat,
      items,
      split,
      receipts,
      notes,
    ];
    for (var i = 1; i < order.length; i++) {
      await tester.ensureVisible(order[i]);
      await tester.pumpAndSettle();
      final y = top(tester, order[i]);
      expect(y, greaterThanOrEqualTo(0), reason: 'card $i is on screen after ensuring visible');
    }
    // Positions in the scroll view's child (not the viewport): compare by
    // walking up to the GroupedSection/row and reading their place in the
    // column from the scroll offset at each ensureVisible is unreliable, so
    // compare the order actually built: the widgets' global positions in the
    // full (unscrolled) Column.
    await tester.ensureVisible(order.first);
    await tester.pumpAndSettle();
    final ys = <double>[];
    // A very tall view makes every card laid out at once.
    tester.view.physicalSize = const Size(800, 6000);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpAndSettle();
    for (final f in order) {
      ys.add(top(tester, f));
    }
    for (var i = 1; i < ys.length; i++) {
      expect(ys[i], greaterThan(ys[i - 1]), reason: 'card $i after card ${i - 1}');
    }
  });

  testWidgets('a new expense focuses the title; "next" goes to the amount, "done" closes the keyboard',
      (tester) async {
    await open(tester);
    final title = find.byKey(ExpenseScreen.titleFieldKey);
    EditableText editable(Finder f) => tester.widget<EditableText>(find.descendant(of: f, matching: find.byType(EditableText)));
    expect(editable(title).focusNode.hasFocus, isTrue);
    expect(editable(title).textInputAction, TextInputAction.next);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    final amount = find.byKey(CurrencyCard.amountFieldKey);
    expect(editable(amount).focusNode.hasFocus, isTrue);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(editable(amount).focusNode.hasFocus, isFalse);
  });

  testWidgets('at 360x640 with 2.0 text the form does not overflow, light and dark', (tester) async {
    for (final theme in [goDutchLightTheme, goDutchDarkTheme]) {
      tester.view.physicalSize = const Size(360, 640);
      tester.view.devicePixelRatio = 1;
      addTearDown(tester.view.reset);
      await tester.pumpWidget(const SizedBox.shrink());
      await tester.pump(const Duration(milliseconds: 1));
      tester.platformDispatcher.textScaleFactorTestValue = 2.0;
      addTearDown(tester.platformDispatcher.clearTextScaleFactorTestValue);
      await open(tester, theme: theme);
      // Title focused, the amount next: both in view.
      expect(find.byKey(ExpenseScreen.titleFieldKey).hitTestable(), findsOneWidget);
      expect(find.byKey(CurrencyCard.amountFieldKey).hitTestable(), findsOneWidget);
      expect(tester.takeException(), isNull, reason: '${theme.brightness}');
      // The cards can be scrolled through without overflow.
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      await tester.drag(find.byType(SingleChildScrollView), const Offset(0, -600));
      await tester.pumpAndSettle();
      expect(tester.takeException(), isNull, reason: '${theme.brightness}');
    }
  });

  testWidgets("an expense's title \"next\" goes to the amount when editing; a settlement's \"done\" closes the keyboard",
      (tester) async {
    // Editing an expense: the title isn't focused, but once tapped its
    // action key is "next" and goes to the amount.
    await open(
        tester,
        editing: Expense(
          id: 'e1', groupId: 'g1', title: 'Dinner', amountCents: 3000, paidBy: 'alex',
          paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
          date: DateTime(2026, 10, 1),
        ));
    final title = find.byKey(ExpenseScreen.titleFieldKey);
    EditableText editable(Finder f) =>
        tester.widget<EditableText>(find.descendant(of: f, matching: find.byType(EditableText)));
    await tester.tap(title);
    await tester.pump();
    expect(editable(title).textInputAction, TextInputAction.next);
    await tester.testTextInput.receiveAction(TextInputAction.next);
    await tester.pumpAndSettle();
    expect(editable(find.byKey(CurrencyCard.amountFieldKey)).focusNode.hasFocus, isTrue);
    await tester.pumpWidget(const SizedBox.shrink());
    await tester.pump(const Duration(milliseconds: 1));

    // A settlement: "done" closes the keyboard (there is no amount field of
    // its own to go to).
    await open(
        tester,
        editing: Expense(
          id: 'e1', groupId: 'g1', title: 'Payback', amountCents: 3000, paidBy: 'bea',
          paidFor: const [ExpenseShare(participantId: 'alex', shares: 1)],
          splitMode: SplitMode.byAmount, isSettlement: true, date: DateTime(2026, 10, 1),
        ));
    await tester.tap(title);
    await tester.pump();
    expect(editable(title).textInputAction, TextInputAction.done);
    await tester.testTextInput.receiveAction(TextInputAction.done);
    await tester.pumpAndSettle();
    expect(editable(title).focusNode.hasFocus, isFalse);
  });

  testWidgets('an edit does not grab the keyboard into the title', (tester) async {
    await open(
        tester,
        editing: Expense(
          id: 'e1',
          groupId: 'g1',
          title: 'Dinner',
          amountCents: 3000,
          paidBy: 'alex',
          paidFor: const [ExpenseShare(participantId: 'alex', shares: 1), ExpenseShare(participantId: 'bea', shares: 1)],
          date: DateTime(2026, 10, 1),
        ));
    final title = find.byKey(ExpenseScreen.titleFieldKey);
    final editable = tester.widget<EditableText>(find.descendant(of: title, matching: find.byType(EditableText)));
    expect(editable.focusNode.hasFocus, isFalse);
  });

  testWidgets('items when empty is one row, "Add items", that turns the lines on', (tester) async {
    await open(tester);
    final row = find.byKey(ItemsCard.itemsCardAddItemsKey);
    expect(row, findsOneWidget);
    expect(find.descendant(of: row, matching: find.text('Add items')), findsOneWidget);
    expect(find.text('Split the expense by what each line cost.'), findsOneWidget);
    // No switch card out here.
    expect(find.text('Itemise this expense'), findsNothing);
    await tester.ensureVisible(row);
    await tester.pumpAndSettle();
    await tester.tap(row);
    await tester.pumpAndSettle();
    // The lines are on: the switch is back, and "Add item" is a row.
    expect(find.text('Itemise this expense'), findsOneWidget);
    expect(find.byKey(ItemsCard.addKey), findsOneWidget);
  });

  testWidgets('the evenly split is said in words: "Everyone, evenly: €12.00 each"', (tester) async {
    await open(tester);
    await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '36');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(SplitCard));
    await tester.pumpAndSettle();
    expect(find.text('Everyone, evenly: €12.00 each'), findsOneWidget);
    // The people are still listed under it.
    await tester.ensureVisible(find.text('Bea').last);
    await tester.pumpAndSettle();
    expect(find.text('Bea'), findsWidgets);
    // Not the whole amount divided: "about".
    await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '35');
    await tester.pumpAndSettle();
    await tester.ensureVisible(find.byType(SplitCard));
    await tester.pumpAndSettle();
    expect(find.text('Everyone, evenly: about €11.66 each'), findsOneWidget);
    // No amount typed: just the words.
    await tester.enterText(find.byKey(CurrencyCard.amountFieldKey), '');
    await tester.pumpAndSettle();
    expect(find.text('Everyone, evenly'), findsOneWidget);
  });

  testWidgets('each split mode explains itself in one line', (tester) async {
    await open(tester);
    await tester.ensureVisible(find.byType(SplitCard));
    await tester.pumpAndSettle();
    expect(find.text('Everyone pays the same'), findsOneWidget);
    for (final (mode, hint) in [
      ('Shares', 'Some pay more parts than others'),
      ('Percent', 'Split by percent'),
      ('Amount', 'Type each person’s amount'),
      ('Evenly', 'Everyone pays the same'),
    ]) {
      final segment = find.descendant(of: find.byType(SplitCard), matching: find.text(mode));
      await tester.ensureVisible(segment);
      await tester.pumpAndSettle();
      await tester.tap(segment.first);
      await tester.pumpAndSettle();
      expect(find.text(hint), findsOneWidget, reason: mode);
    }
  });

  testWidgets('the amount is centred in its row, empty and typed', (tester) async {
    await open(tester);
    final card = find.byType(CurrencyCard);
    final top = tester.getTopLeft(find.descendant(of: card, matching: find.byType(Material)).first).dy;
    final bottom = tester.getTopLeft(find.descendant(of: card, matching: find.byType(Divider)).first).dy;
    final middle = (top + bottom) / 2;
    final field = find.byKey(CurrencyCard.amountFieldKey);
    for (final typed in ['', '500']) {
      await tester.enterText(field, typed);
      await tester.pumpAndSettle();
      expect(tester.getCenter(find.descendant(of: card, matching: find.text('Amount'))).dy, closeTo(middle, 1.5),
          reason: 'label, "$typed"');
      expect(tester.getCenter(field).dy, closeTo(middle, 1.5), reason: 'field, "$typed"');
    }
  });

  testWidgets('the common case fits on a phone with Save reachable and the keyboard open', (tester) async {
    tester.view.physicalSize = const Size(412 * 3, 892 * 3);
    tester.view.devicePixelRatio = 3;
    tester.view.viewInsets = const FakeViewPadding(bottom: 320 * 3);
    addTearDown(tester.view.reset);
    await open(tester);
    final title = find.byKey(ExpenseScreen.titleFieldKey);
    final amount = find.byKey(CurrencyCard.amountFieldKey);
    // The title is focused with the keyboard up; title, amount and the save
    // button (in the app bar) are all in view with nothing scrolled.
    expect(title.hitTestable(), findsOneWidget);
    expect(amount.hitTestable(), findsOneWidget);
    expect(find.byTooltip('Save').hitTestable(), findsOneWidget);
    await tester.enterText(title, 'Dinner');
    await tester.enterText(amount, '24');
    await tester.pumpAndSettle();
    // The keyboard now covers the title, but the save button stays reachable.
    expect(find.byTooltip('Save').hitTestable(), findsOneWidget);
    await tester.drag(find.byType(SingleChildScrollView), const Offset(0, 200));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Save').hitTestable(), findsOneWidget);
    expect(tester.takeException(), isNull);
  });
}
