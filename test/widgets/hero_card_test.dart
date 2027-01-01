import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/hero_card.dart';

void main() {
  Future<void> pump(WidgetTester tester, Widget child, {double scale = 1}) async {
    tester.view.physicalSize = const Size(320, 900);
    tester.view.devicePixelRatio = 1;
    addTearDown(tester.view.reset);
    await tester.pumpWidget(MaterialApp(
      theme: goDutchLightTheme,
      locale: const Locale('en'),
      localizationsDelegates: AppLocalizations.localizationsDelegates,
      supportedLocales: AppLocalizations.supportedLocales,
      home: MediaQuery.withClampedTextScaling(
        minScaleFactor: scale,
        maxScaleFactor: scale,
        child: Scaffold(body: ListView(children: [child])),
      ),
    ));
    await tester.pumpAndSettle();
  }

  for (final scale in [1.0, 2.0, 3.0]) {
    testWidgets('a long amount stays on one line, 320 wide at ${scale}x', (tester) async {
      await pump(
          tester,
          const HeroCard(label: 'You are owed', amount: 'CA\$1,234,567,890.00', figures: [
            (label: 'Group total', value: 'CA\$9,234,567,890.00'),
            (label: 'Your share', value: 'CA\$1,234,567.00'),
          ]),
          scale: scale);
      expect(tester.takeException(), isNull);
      final card = tester.getRect(find.byType(HeroCard));
      final amount = tester.getRect(find.text('CA\$1,234,567,890.00'));
      expect(amount.left, greaterThanOrEqualTo(card.left));
      expect(amount.right, lessThanOrEqualTo(card.right));
    });
  }

  testWidgets('read as one thing, and a button only where it opens something',
      (tester) async {
    final handle = tester.ensureSemantics();
    var taps = 0;
    await pump(tester, HeroCard(label: 'You owe', amount: '\$30.00', onTap: () => taps++));
    final node = tester.getSemantics(find.bySemanticsLabel(RegExp('You owe \\\$30.00')));
    expect(node.getSemanticsData().flagsCollection.isButton, isTrue);
    await tester.tap(find.text('\$30.00'));
    expect(taps, 1);

    await pump(tester, const HeroCard(label: 'You owe', amount: '\$30.00'));
    expect(find.byIcon(Icons.arrow_forward), findsNothing);
    handle.dispose();
  });

  testWidgets('a bar takes any share without breaking', (tester) async {
    for (final value in [0.0, 0.4, 1.0, 1.7, -1.0, double.nan, double.infinity]) {
      await pump(tester, ShareBar(value: value, color: Colors.green));
      expect(tester.takeException(), isNull, reason: '$value');
    }
  });
}
