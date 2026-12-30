import 'dart:io';

import 'package:bss_gateway_monitor/app_profile.dart';
import 'package:bss_gateway_monitor/main.dart';
import 'package:bss_gateway_monitor/update_banner.dart';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

Map<String, dynamic> _rel(String tag, String apk, {bool pre = false}) => {
      'tag_name': tag,
      'prerelease': pre,
      'assets': [
        {
          'name': apk,
          'browser_download_url': 'https://example.com/$apk',
          'digest': 'sha256:ab',
        }
      ],
    };

void main() {
  final admin = AppProfile.administrator.apkPrefix;
  final user = AppProfile.userService.apkPrefix;

  // All apps release from one repo, in this mixed order.
  final releases = <dynamic>[
    _rel('charger-v9.0.0-build2', 'bss-charger-monitor-2.apk'),
    _rel('user-service-v1.10.0-build3', 'user-service-3.apk'),
    _rel('v2.0.0-build45', 'bss-gateway-monitor-45.apk'),
    _rel('user-service-v1.9.0-build2', 'user-service-2.apk'),
    _rel('v1.9.0-build44', 'bss-gateway-monitor-44.apk'),
  ];

  test('each app is offered only its own newest release', () {
    final u = UpdateChecker.pick(releases, '1.1.0', user)!;
    expect(u.latestVersion, 'v1.10.0');
    expect(u.apkUrl, endsWith('user-service-3.apk'));
    expect(u.sha256, 'ab');
    expect(UpdateChecker.pick(releases, '1.9.0', admin)!.apkUrl,
        endsWith('bss-gateway-monitor-45.apk'));
  });

  test('nothing is offered when up to date, or for a prerelease', () {
    expect(UpdateChecker.pick(releases, '1.10.0', user), isNull);
    expect(UpdateChecker.pick(releases, '2.0.0', admin), isNull);
    expect(
        UpdateChecker.pick(
            [_rel('user-service-v3.0.0-build9', 'user-service-9.apk', pre: true)],
            '1.0.0',
            user),
        isNull);
  });

  group('downloadApk', () {
    late Directory dir;
    late File target;
    setUp(() {
      dir = Directory.systemTemp.createTempSync('upd');
      target = File('${dir.path}/update.apk');
    });
    tearDown(() => dir.deleteSync(recursive: true));

    final bytes = List<int>.generate(5000, (i) => i % 251);
    final ok = MockClient((_) async => http.Response.bytes(bytes, 200));

    test('saves a file that matches its checksum', () async {
      await downloadApk('https://example.com/a.apk', target,
          client: ok, sha256Hex: sha256.convert(bytes).toString());
      expect(target.readAsBytesSync(), bytes);
    });

    test('keeps nothing when the checksum or the server is wrong', () async {
      await expectLater(
          downloadApk('https://example.com/a.apk', target,
              client: ok, sha256Hex: '00'),
          throwsA(isA<HttpException>()));
      await expectLater(
          downloadApk('https://example.com/a.apk', target,
              client: MockClient((_) async => http.Response('no', 404))),
          throwsA(isA<HttpException>()));
      expect(dir.listSync(), isEmpty);
    });
  });

  testWidgets('the banner shows only when there is an update', (tester) async {
    Future<void> show(UpdateInfo? i) => tester.pumpWidget(MaterialApp(
        home: Scaffold(
            body: UpdateBanner(key: UniqueKey(), check: () async => i))));

    await show(null);
    await tester.pump();
    expect(find.text('UPDATE'), findsNothing);

    await show(UpdateChecker.pick(releases, '1.1.0', user));
    await tester.pump();
    expect(find.text('Update available: v1.10.0'), findsOneWidget);
    expect(find.text('UPDATE'), findsOneWidget);
    await tester.tap(find.byTooltip('Later'));
    await tester.pump();
    expect(find.text('UPDATE'), findsNothing);
  });
}
