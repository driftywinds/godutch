import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:godutch/services/receipt_cache.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

// A receipt's address is set by whoever added it, so it's fetched warily.
void main() {
  test('only over https, or from the local network', () async {
    final asked = <Uri>[];
    final client = MockClient((request) async {
      asked.add(request.url);
      return http.Response.bytes([1, 2, 3], 200);
    });
    expect(await fetchReceipt(client, 'https://files.test/a.jpg'), [1, 2, 3]);
    expect(await fetchReceipt(client, 'http://192.168.1.5/a.jpg'), [1, 2, 3]);
    asked.clear();
    for (final url in ['http://files.test/a.jpg', 'file:///etc/passwd', 'ftp://files.test/a']) {
      await expectLater(fetchReceipt(client, url), throwsA(isA<ReceiptRefusedException>()),
          reason: url);
    }
    expect(asked, isEmpty);
  });

  test('one said to be too large is not read', () async {
    final client = MockClient.streaming((request, _) async => http.StreamedResponse(
        const Stream.empty(), 200,
        contentLength: maxReceiptBytes + 1));
    await expectLater(fetchReceipt(client, 'https://files.test/a.jpg'),
        throwsA(isA<ReceiptRefusedException>()));
  });

  test('one that never ends is cut off', () async {
    var sent = 0;
    Stream<List<int>> endless() async* {
      while (true) {
        sent += 1 << 20;
        yield List.filled(1 << 20, 0);
      }
    }

    final client = MockClient.streaming(
        (request, _) async => http.StreamedResponse(endless(), 200));
    await expectLater(fetchReceipt(client, 'https://files.test/a.jpg'),
        throwsA(isA<ReceiptRefusedException>()));
    expect(sent, lessThanOrEqualTo(maxReceiptBytes + (2 << 20)));
  });
}
