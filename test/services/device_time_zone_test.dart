import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/services/device_time_zone.dart';

/// The wall-clock conversions: a day and a time in a zone to the moment
/// Cloud stores, and back, across daylight-saving changes.
void main() {
  test('a day and a time in a zone make its moment; read back, the same wall time', () {
    final paris = DeviceTimeZone.instantForDateTime(DateTime(2026, 7, 1), 18, 45, 'Europe/Paris');
    // Paris is two hours ahead of UTC in summer.
    expect(paris, DateTime.utc(2026, 7, 1, 16, 45));
    expect(paris.isUtc, isTrue);
    expect(DeviceTimeZone.wallTimeInZone(paris, 'Europe/Paris'), (hour: 18, minute: 45));
    // The same wall time in winter is an hour later in UTC.
    final winter = DeviceTimeZone.instantForDateTime(DateTime(2026, 12, 1), 18, 45, 'Europe/Paris');
    expect(winter, DateTime.utc(2026, 12, 1, 17, 45));
    expect(DeviceTimeZone.wallTimeInZone(winter, 'Europe/Paris'), (hour: 18, minute: 45));
    // The calendar day in the zone: 00:15 Paris is still the day before in UTC.
    expect(DeviceTimeZone.dateInZone(DeviceTimeZone.instantForDateTime(DateTime(2026, 7, 1), 0, 15, 'Europe/Paris'), 'Europe/Paris'),
        DateTime(2026, 7, 1));
  });

  test('daylight saving: the clocks move on and back', () {
    // Paris springs forward on 29 March 2026 at 02:00: 01:30 is still
    // UTC+1, an hour later 03:30 is UTC+2.
    final before = DeviceTimeZone.instantForDateTime(DateTime(2026, 3, 29), 1, 30, 'Europe/Paris');
    final after = DeviceTimeZone.instantForDateTime(DateTime(2026, 3, 29), 3, 30, 'Europe/Paris');
    expect(before, DateTime.utc(2026, 3, 29, 0, 30));
    expect(after, DateTime.utc(2026, 3, 29, 1, 30));
    expect(after.difference(before), const Duration(hours: 1));
    expect(DeviceTimeZone.wallTimeInZone(before, 'Europe/Paris'), (hour: 1, minute: 30));
    expect(DeviceTimeZone.wallTimeInZone(after, 'Europe/Paris'), (hour: 3, minute: 30));
    // A time the change skips (02:30) moves forward by the gap, to 03:30.
    final skipped = DeviceTimeZone.instantForDateTime(DateTime(2026, 3, 29), 2, 30, 'Europe/Paris');
    expect(DeviceTimeZone.wallTimeInZone(skipped, 'Europe/Paris'), (hour: 3, minute: 30));

    // The clocks go back on 25 October 2026: 00:30 is UTC+2, 03:30 UTC+1.
    final lateSummer = DeviceTimeZone.instantForDateTime(DateTime(2026, 10, 25), 0, 30, 'Europe/Paris');
    final winter = DeviceTimeZone.instantForDateTime(DateTime(2026, 10, 25), 3, 30, 'Europe/Paris');
    expect(lateSummer, DateTime.utc(2026, 10, 24, 22, 30));
    expect(winter, DateTime.utc(2026, 10, 25, 2, 30));
    // A repeated hour reads back as one of its two moments.
    final repeated = DeviceTimeZone.instantForDateTime(DateTime(2026, 10, 25), 2, 30, 'Europe/Paris');
    expect(DeviceTimeZone.wallTimeInZone(repeated, 'Europe/Paris'), (hour: 2, minute: 30));
    // A moment through the change keeps its wall time for the zone it's read in.
    final evening = DeviceTimeZone.instantForDateTime(DateTime(2026, 10, 25), 18, 45, 'Europe/Paris');
    expect(DeviceTimeZone.wallTimeInZone(evening, 'Europe/Paris'), (hour: 18, minute: 45));
  });

  test('another zone than the phone\'s reads the moment on its own clock', () {
    final moment = DeviceTimeZone.instantForDateTime(DateTime(2026, 7, 1), 18, 45, 'America/New_York');
    expect(moment, DateTime.utc(2026, 7, 1, 22, 45));
    // The phone is UTC in tests; New York is four hours behind in summer.
    expect(DeviceTimeZone.wallTimeInZone(moment, 'America/New_York'), (hour: 18, minute: 45));
    expect(DeviceTimeZone.wallTimeInZone(moment, null), (hour: 22, minute: 45));
    expect(DeviceTimeZone.differsFromPhone('America/New_York'), isTrue);
    expect(DeviceTimeZone.differsFromPhone('UTC'), isFalse);
    expect(DeviceTimeZone.differsFromPhone(null), isFalse);
    // Old names for zones still match the phone's.
    DeviceTimeZone.useName('Asia/Kolkata');
    try {
      expect(DeviceTimeZone.differsFromPhone('Asia/Kolkata'), isFalse);
      expect(DeviceTimeZone.differsFromPhone('Asia/Calcutta'), isFalse);
      expect(DeviceTimeZone.differsFromPhone('Europe/Paris'), isTrue);
    } finally {
      DeviceTimeZone.useName('UTC');
    }
  });
}
