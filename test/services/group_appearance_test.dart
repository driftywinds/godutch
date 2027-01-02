import 'package:flutter/painting.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/services/group_appearance.dart';

void main() {
  group('parseGroupColor', () {
    test('maps every palette id to its Tailwind 500 shade', () {
      expect(groupColorPalette.length, 18);
      expect(parseGroupColor('slate'), const Color(0xff64748b));
      expect(parseGroupColor('red'), const Color(0xffef4444));
      expect(parseGroupColor('emerald'), const Color(0xff10b981));
      expect(parseGroupColor('rose'), const Color(0xfff43f5e));
      for (final entry in groupColorPalette.entries) {
        expect(parseGroupColor(entry.key), Color(entry.value), reason: entry.key);
      }
    });

    test('takes a custom #rrggbb, in any case, trimmed', () {
      expect(parseGroupColor('#12AbCd'), const Color(0xff12abcd));
      expect(parseGroupColor('  #000000 '), const Color(0xff000000));
    });

    test('unknown, empty and unset values fall back to no color', () {
      expect(parseGroupColor(null), isNull);
      expect(parseGroupColor(''), isNull);
      expect(parseGroupColor('not-a-color'), isNull);
      expect(parseGroupColor('#12345'), isNull);
      expect(parseGroupColor('#gggggg'), isNull);
      expect(parseGroupColor('red '), isNotNull, reason: 'trimmed');
      expect(parseGroupColor('#1234567'), isNull);
    });
  });

  group('displayGroupEmoji', () {
    test('shows the emoji, or nothing for unset and explicitly none', () {
      expect(displayGroupEmoji('🏖️'), '🏖️');
      expect(displayGroupEmoji(''), isNull);
      expect(displayGroupEmoji(null), isNull);
    });
  });

  group('normalizeGroupEmojiInput', () {
    test('accepts a single emoji, trimmed, and plain empty for none', () {
      expect(normalizeGroupEmojiInput('🏖️'), '🏖️');
      expect(normalizeGroupEmojiInput('  🐶 '), '🐶');
      expect(normalizeGroupEmojiInput('❤️'), '❤️');
      expect(normalizeGroupEmojiInput(' 👨‍👩‍👧 '), '👨‍👩‍👧', reason: 'a ZWJ emoji is one emoji');
      expect(normalizeGroupEmojiInput(''), '');
      expect(normalizeGroupEmojiInput('   '), '');
    });

    test('rejects plain letters and digits', () {
      expect(normalizeGroupEmojiInput('a'), isNull);
      expect(normalizeGroupEmojiInput('abc'), isNull);
      expect(normalizeGroupEmojiInput('123'), isNull);
      expect(normalizeGroupEmojiInput('Trip 2026'), isNull);
      expect(normalizeGroupEmojiInput('©'), isNull);
      expect(normalizeGroupEmojiInput('→'), isNull);
    });

    test('rejects anything longer than 32 UTF-16 units', () {
      final long = '🏖️' * 30;
      expect(long.length, greaterThan(32));
      expect(normalizeGroupEmojiInput(long), isNull);
      expect(normalizeGroupEmojiInput('🏖️'), isNotNull);
    });
  });

  test('the suggested emoji are about forty, each accepted by the normalizer', () {
    expect(groupEmojiSuggestions.length, inInclusiveRange(36, 44));
    expect(groupEmojiSuggestions.toSet().length, groupEmojiSuggestions.length);
    for (final emoji in groupEmojiSuggestions) {
      expect(normalizeGroupEmojiInput(emoji), emoji, reason: emoji);
    }
  });
}
