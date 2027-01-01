import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// Every string in every language: one that's missing shows in English in
/// the middle of a French or Chinese screen, and nothing else says so.
void main() {
  Map<String, String> strings(String locale) => {
        for (final MapEntry(:key, :value)
            in (jsonDecode(File('lib/l10n/app_$locale.arb').readAsStringSync())
                    as Map<String, dynamic>)
                .entries)
          if (!key.startsWith('@')) key: value as String,
      };
  Set<String> placeholders(String text) => {
        for (final match in RegExp(r'\{(\w+)[},]').allMatches(text)) match.group(1)!,
      };

  final english = strings('en');
  for (final locale in ['fr', 'zh']) {
    final translated = strings(locale);
    test('$locale has every string, with its placeholders', () {
      expect(english.keys.toSet().difference(translated.keys.toSet()), isEmpty);
      expect(translated.keys.toSet().difference(english.keys.toSet()), isEmpty);
      for (final MapEntry(:key, :value) in english.entries) {
        // A plural's English forms hold words in braces of their own.
        if (value.contains(', plural,') || value.contains(', select,')) continue;
        expect(placeholders(translated[key]!), placeholders(value), reason: '$locale: $key');
      }
    });
  }
}
