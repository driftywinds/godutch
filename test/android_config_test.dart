import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

/// What Android is told about the app's data, which no build or screen
/// would show going wrong: nothing of it may end up in a backup or on
/// another phone (docs/privacy.md). The release workflow checks the built
/// APK for the same.
void main() {
  const res = 'android/app/src/main/res';
  String read(String path) => File(path)
      .readAsStringSync()
      // Comments may say anything.
      .replaceAll(RegExp(r'<!--.*?-->', dotAll: true), '');

  // Every place Android keeps an app's files, credential- and
  // device-protected.
  const domains = {
    'root', 'file', 'database', 'sharedpref', 'external', //
    'device_root', 'device_file', 'device_database', 'device_sharedpref',
  };

  void expectNothingIncluded(String rules, String reason) {
    expect(rules, isNot(contains('<include')), reason: reason);
    final excluded = {
      for (final match in RegExp(r'<exclude domain="(\w+)" path="\." />').allMatches(rules))
        match.group(1)!,
    };
    expect(excluded, domains, reason: reason);
  }

  test('no backup, and no library may turn one back on', () {
    final manifest = read('android/app/src/main/AndroidManifest.xml');
    expect(manifest, contains('android:allowBackup="false"'));
    expect(manifest, contains('android:dataExtractionRules="@xml/data_extraction_rules"'));
    expect(manifest, contains('android:fullBackupContent="@xml/backup_rules"'));
    // Uninstalling doesn't offer to keep the data either.
    expect(manifest, contains('android:hasFragileUserData="false"'));
    final replace = RegExp('tools:replace="([^"]*)"').firstMatch(manifest)!.group(1)!;
    expect(replace.split(',').toSet(), {
      'android:allowBackup',
      'android:dataExtractionRules',
      'android:fullBackupContent',
    });
  });

  test('Android 12 and later: neither a cloud backup nor a new phone gets any', () {
    final rules = read('$res/xml/data_extraction_rules.xml');
    for (final part in ['cloud-backup', 'device-transfer']) {
      final section =
          RegExp('<$part>(.*?)</$part>', dotAll: true).firstMatch(rules)?.group(1);
      expect(section, isNotNull, reason: part);
      expectNothingIncluded(section!, part);
    }
  });

  test('Android 11 and earlier: nothing either', () {
    expectNothingIncluded(read('$res/xml/backup_rules.xml'), 'full-backup-content');
  });

  test("the notifications' icon survives a release build", () {
    // Named only by a string in Dart: resource shrinking would drop it, and
    // then no notification shows at all.
    expect(read('$res/raw/keep.xml'), contains('@drawable/ic_stat_godutch'));
    final drawables = [
      for (final dir in Directory(res).listSync().whereType<Directory>())
        if (dir.path.contains('drawable'))
          ...dir.listSync().where((f) => f.path.contains('ic_stat_godutch')),
    ];
    expect(drawables, isNotEmpty);
  });
}
