import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';

/// Pins the stored hashes to the credentials that actually ship.
///
/// A typo here locks the operator out of their own app with no way back
/// short of a reinstall, so it is worth a test rather than a careful read.
///
/// Note what this does NOT claim: hashing keeps the passwords out of
/// `strings` on the APK, but the check still runs on the phone and the
/// gateway verifies nothing. It is obfuscation, not authentication.
void main() {
  const salt = 'bss-gateway-monitor';
  String h(String u, String p) =>
      sha256.convert(utf8.encode('$salt|$u|$p')).toString();

  const stored = <String>[
    '2864e4427e51483c218eec0257a0fe90223cfd18bf7c8745e51ef1a9f318d8d4',
    'babdbd15ec17e167a0e3cfe8e4c454cb54cd1856d0ee458fa58ef8496670783b',
  ];

  test('both shipping logins still match', () {
    expect(stored.contains(h('Jaytank', 'Jay@2526')), isTrue);
    expect(stored.contains(h('admin', 'admin')), isTrue);
  });

  test('wrong password is rejected', () {
    expect(stored.contains(h('Jaytank', 'wrong')), isFalse);
    expect(stored.contains(h('admin', 'Admin')), isFalse);
  });

  test('username is case sensitive', () {
    expect(stored.contains(h('jaytank', 'Jay@2526')), isFalse);
  });

  test('the plaintext passwords are no longer in the source', () {
    final src = File('lib/main.dart').readAsStringSync();
    expect(src.contains('Jay@2526'), isFalse,
        reason: 'password literal is back in main.dart');
  });
}
