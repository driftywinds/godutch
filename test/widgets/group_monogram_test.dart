import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/theme.dart';
import 'package:godutch/widgets/group_monogram.dart';

Future<void> pump(WidgetTester tester, Widget child, {ThemeData? theme}) =>
    tester.pumpWidget(MaterialApp(
      theme: theme ?? goDutchLightTheme,
      home: Scaffold(body: Center(child: child)),
    ));

double contrast(Color a, Color b) {
  final la = a.computeLuminance(), lb = b.computeLuminance();
  final hi = la > lb ? la : lb, lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

void main() {
  testWidgets('shows initials in the color by id when it has neither emoji nor color', (tester) async {
    await pump(tester, const GroupMonogram(id: 'g1', name: 'Banff Trip'));
    expect(find.text('BT'), findsOneWidget);
    final tile = tester.widget<Container>(find.descendant(
        of: find.byType(SoftTile), matching: find.byType(Container)));
    final expected = softTint(tester.element(find.byType(SoftTile)), monogramPalette[groupColorIndex('g1')]);
    expect((tile.decoration as BoxDecoration).color, expected.background);
  });

  testWidgets('shows the emoji when it has one, in the group color, not the initials', (tester) async {
    await pump(tester, const GroupMonogram(id: 'g1', name: 'Banff Trip', emoji: '🏖️', color: 'red'));
    expect(find.text('🏖️'), findsOneWidget);
    expect(find.text('BT'), findsNothing);
    final tile = tester.widget<Container>(find.descendant(
        of: find.byType(SoftTile), matching: find.byType(Container)));
    final expected = softTint(tester.element(find.byType(SoftTile)), const Color(0xffef4444));
    expect((tile.decoration as BoxDecoration).color, expected.background);
  });

  testWidgets('initials in the group color when it has one; a custom hex too', (tester) async {
    await pump(tester, const GroupMonogram(id: 'g1', name: 'Banff Trip', emoji: '', color: '#00ff00'));
    expect(find.text('BT'), findsOneWidget);
    final text = tester.widget<Text>(find.text('BT'));
    final tint = softTint(tester.element(find.byType(SoftTile)), const Color(0xff00ff00));
    expect(text.style?.color, tint.foreground);
  });

  testWidgets('an unknown color falls back to the color by id', (tester) async {
    await pump(tester, const GroupMonogram(id: 'g1', name: 'Banff Trip', color: 'chartreuse'));
    final tile = tester.widget<Container>(find.descendant(
        of: find.byType(SoftTile), matching: find.byType(Container)));
    final expected = softTint(tester.element(find.byType(SoftTile)), monogramPalette[groupColorIndex('g1')]);
    expect((tile.decoration as BoxDecoration).color, expected.background);
  });

  testWidgets('the initials read against the tile in light and dark mode, for every palette color', (tester) async {
    for (final theme in [goDutchLightTheme, goDutchDarkTheme]) {
      await pump(tester, const SizedBox.shrink(), theme: theme);
      for (final id in ['slate', 'yellow', 'emerald', 'rose', 'blue', 'fuchsia']) {
        await pump(tester, GroupMonogram(id: 'g1', name: 'Banff Trip', color: id), theme: theme);
        final tile = tester.widget<Container>(find.descendant(
            of: find.byType(SoftTile), matching: find.byType(Container)));
        final background = (tile.decoration as BoxDecoration).color!;
        final foreground = tester.widget<Text>(find.text('BT')).style!.color!;
        expect(contrast(foreground, background), greaterThanOrEqualTo(4.5),
            reason: '$id in ${theme.brightness}');
      }
    }
  });

  test('initials take the first letter of each word, skipping punctuation', () {
    expect(groupInitials('  (Banff) trip '), 'BT');
    expect(groupInitials('Banff Trip'), 'BT');
    expect(groupInitials(''), '');
  });
}
