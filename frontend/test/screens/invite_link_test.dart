import 'package:flutter_test/flutter_test.dart';
import 'package:frontend/screens/login_screen.dart';

void main() {
  test('reads the token from every form an invite can be pasted in', () {
    expect(extractInviteToken('http://192.0.2.1:8000/invite/abc-DEF_123'), 'abc-DEF_123');
    expect(extractInviteToken(' https://money.example/app/invite/abc123/ '), 'abc123');
    expect(extractInviteToken('moneyman://invite?token=abc123&host=x'), 'abc123');
    expect(extractInviteToken('abc123'), 'abc123');
  });

  test('refuses links that are not invites', () {
    expect(extractInviteToken('https://money.example/reset-password/abc'), isNull);
    expect(extractInviteToken('https://money.example/invite'), isNull);
    expect(extractInviteToken('  '), isNull);
  });
}
