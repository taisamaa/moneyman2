import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/app_updater.dart';

void main() {
  group('isStaleDownload', () {
    test('older downloaded versions are stale, the running one and newer are not', () {
      expect(isStaleDownload('MoneyMan-0.13.6.apk', '0.14.0'), isTrue);
      expect(isStaleDownload('MoneyMan-0.9.9.apk', '0.14.0'), isTrue);
      expect(isStaleDownload('MoneyMan-0.14.0.apk', '0.14.0'), isFalse);
      expect(isStaleDownload('MoneyMan-0.14.1.apk', '0.14.0'), isFalse);
    });
    test('compares numbers, not text (0.9.0 is older than 0.14.0)', () {
      expect(isStaleDownload('MoneyMan-0.9.0.apk', '0.14.0'), isTrue);
      expect(isStaleDownload('MoneyMan-0.100.0.apk', '0.14.0'), isFalse);
    });
    test('files that are not ours are never stale', () {
      expect(isStaleDownload('notes.txt', '0.14.0'), isFalse);
      expect(isStaleDownload('MoneyMan-beta.apk', '0.14.0'), isFalse);
      expect(isStaleDownload('MoneyMan-0.13.6.apk.part', '0.14.0'), isFalse);
    });
  });

  test('cleanOldDownloads deletes older APKs and keeps the running one', () async {
    final dir = Directory.systemTemp.createTempSync('mm_updates');
    addTearDown(() => dir.deleteSync(recursive: true));
    for (final n in ['MoneyMan-0.13.5.apk', 'MoneyMan-0.13.6.apk', 'MoneyMan-0.14.0.apk', 'readme.txt']) {
      File('${dir.path}/$n').writeAsStringSync('x');
    }
    final deleted = await AppUpdater().cleanOldDownloads('0.14.0', dir: dir);
    expect(deleted, 2);
    final left = dir.listSync().map((f) => f.uri.pathSegments.last).toList()..sort();
    expect(left, ['MoneyMan-0.14.0.apk', 'readme.txt']);
  });

  test('cleanOldDownloads on a missing folder does nothing', () async {
    expect(await AppUpdater().cleanOldDownloads('0.14.0', dir: Directory('/no/such/dir/mm')), 0);
  });
}
