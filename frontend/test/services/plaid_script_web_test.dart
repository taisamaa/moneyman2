@TestOn('browser')
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/services/plaid_script.dart';
import 'package:web/web.dart' as web;

// Run in a browser: flutter test --platform chrome test/services/plaid_script_web_test.dart
void main() {
  int scriptCount() => web.document.querySelectorAll('script[src*="cdn.plaid.com"]').length;

  test('Plaid is not contacted until linking starts, then its script is added once', () async {
    expect(scriptCount(), 0, reason: 'nothing should load Plaid on start-up');
    final first = ensurePlaidScript();
    final second = ensurePlaidScript();
    expect(scriptCount(), 1, reason: 'two calls must add one script');
    expect(identical(first, second), isTrue);
    // Loads from Plaid when the machine is online; offline it must fail with a readable message, never hang.
    try {
      await first.timeout(const Duration(seconds: 20));
    } on Exception catch (e) {
      expect(e.toString(), contains('Could not load Plaid Link'));
      expect(scriptCount(), 0, reason: 'a failed script is removed so the next try starts clean');
    }
  });
}
