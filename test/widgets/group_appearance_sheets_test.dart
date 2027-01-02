import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/l10n/app_localizations.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/group_appearance_sheets.dart';

/// Whether the semantics node of [finder] is marked selected.
bool isSelected(WidgetTester tester, Finder finder) =>
    tester.getSemantics(finder).getSemanticsData().flagsCollection.isSelected.toString() == 'Tristate.isTrue';

Future<String?> openColorSheet(WidgetTester tester, String current) async {
  String? picked;
  await tester.pumpWidget(MaterialApp(
    theme: goDutchLightTheme,
    locale: const Locale('en'),
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    supportedLocales: AppLocalizations.supportedLocales,
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: FilledButton(
            onPressed: () async {
              picked = await showGroupColorSheet(context, current: current);
            },
            child: const Text('Open'),
          ),
        ),
      ),
    ),
  ));
  await tester.tap(find.text('Open'));
  await tester.pumpAndSettle();
  return picked;
}

void main() {
  testWidgets('with a palette color, that swatch is the checked one', (tester) async {
    await openColorSheet(tester, 'teal');
    expect(isSelected(tester, find.bySemanticsLabel('Teal')), isTrue);
    expect(isSelected(tester, find.bySemanticsLabel('No color')), isFalse);
    expect(isSelected(tester, find.bySemanticsLabel('Rose')), isFalse);
  });

  testWidgets('with "none", "No color" is the checked one', (tester) async {
    await openColorSheet(tester, '');
    expect(isSelected(tester, find.bySemanticsLabel('No color')), isTrue);
    expect(isSelected(tester, find.bySemanticsLabel('Teal')), isFalse);
  });

  testWidgets('with a custom #rrggbb, that color is its own checked first swatch; nothing else is checked', (tester) async {
    await openColorSheet(tester, '#12abcd');
    // Its name to a screen reader is the hex itself.
    final custom = find.bySemanticsLabel('#12ABCD');
    expect(custom, findsOneWidget);
    expect(isSelected(tester, custom), isTrue);
    // "No color" is not chosen, and no palette swatch is either.
    expect(isSelected(tester, find.bySemanticsLabel('No color')), isFalse);
    for (final name in ['Slate', 'Red', 'Teal', 'Rose']) {
      expect(isSelected(tester, find.bySemanticsLabel(name)), isFalse, reason: name);
    }
    // It is the first swatch: to the left of the palette's first one.
    expect(tester.getTopLeft(custom).dx, lessThan(tester.getTopLeft(find.bySemanticsLabel('Slate')).dx));
    // Keeping it: tapping it returns without a change (null).
    await tester.tap(custom);
    await tester.pumpAndSettle();
    expect(find.byType(BottomSheet), findsNothing);
  });

  testWidgets('an unknown color marks nothing: only "No color" is reachable as the none pick', (tester) async {
    await openColorSheet(tester, 'chartreuse');
    expect(isSelected(tester, find.bySemanticsLabel('No color')), isFalse);
    for (final name in ['Slate', 'Teal', 'Rose']) {
      expect(isSelected(tester, find.bySemanticsLabel(name)), isFalse, reason: name);
    }
  });
}
