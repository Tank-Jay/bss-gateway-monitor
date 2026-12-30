// ══════════════════════════════════════════════════════════════
//  update_banner.dart - "Update available", download and install
//
//  Takes no space until UpdateChecker finds a newer release of this app.
//  UPDATE downloads the APK here and opens Android's installer. Android
//  always asks the user to confirm, and refuses an APK signed with another
//  key, so nothing is ever installed silently.
// ══════════════════════════════════════════════════════════════

import 'dart:async';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:http/http.dart' as http;
import 'package:open_filex/open_filex.dart';
import 'package:path_provider/path_provider.dart';
import 'package:url_launcher/url_launcher.dart';

import 'main.dart';

/// Downloads [url] to [target]. Throws, and leaves no file behind, if the
/// download is cut short or does not match [sha256Hex].
Future<void> downloadApk(
  String url,
  File target, {
  String? sha256Hex,
  http.Client? client,
  void Function(double? fraction)? onProgress,
}) async {
  final c = client ?? http.Client();
  final part = File('${target.path}.part');
  try {
    final resp = await c
        .send(http.Request('GET', Uri.parse(url)))
        .timeout(const Duration(seconds: 20));
    if (resp.statusCode != 200) {
      throw HttpException('server answered ${resp.statusCode}');
    }
    final total = resp.contentLength;
    var got = 0;
    final out = part.openWrite();
    try {
      await for (final chunk
          in resp.stream.timeout(const Duration(seconds: 30))) {
        out.add(chunk);
        got += chunk.length;
        onProgress?.call(total == null || total == 0 ? null : got / total);
      }
    } finally {
      await out.close();
    }
    if (total != null && got != total) {
      throw const HttpException('the download was cut short');
    }
    if (sha256Hex != null) {
      final sum = await sha256.bind(part.openRead()).first;
      if (sum.toString() != sha256Hex.toLowerCase()) {
        throw const HttpException('the file is damaged');
      }
    }
    if (await target.exists()) await target.delete();
    await part.rename(target.path);
  } catch (_) {
    if (await part.exists()) await part.delete();
    rethrow;
  } finally {
    if (client == null) c.close();
  }
}

class UpdateBanner extends StatefulWidget {
  /// Replaced in tests.
  final Future<UpdateInfo?> Function() check;
  const UpdateBanner({super.key, this.check = UpdateChecker.check});

  @override
  State<UpdateBanner> createState() => _UpdateBannerState();
}

class _UpdateBannerState extends State<UpdateBanner> {
  UpdateInfo? _info;
  bool _downloading = false;
  double? _progress;
  File? _apk;
  String? _error;

  @override
  void initState() {
    super.initState();
    widget.check().then((i) {
      if (mounted && i != null) setState(() => _info = i);
    });
  }

  Future<void> _update() async {
    final info = _info!;
    if (_downloading) return;
    setState(() {
      _downloading = true;
      _progress = null;
      _error = null;
    });
    try {
      var apk = _apk;
      if (apk == null || !await apk.exists()) {
        final dir = await getTemporaryDirectory();
        apk = File('${dir.path}/update.apk');
        var shown = -1;
        await downloadApk(info.apkUrl, apk, sha256Hex: info.sha256,
            onProgress: (f) {
          final pct = f == null ? -1 : (f * 100).floor();
          if (pct == shown || !mounted) return;
          shown = pct;
          setState(() => _progress = f);
        });
        _apk = apk;
      }
      if (!mounted) return;
      final r = await OpenFilex.open(apk.path,
          type: 'application/vnd.android.package-archive');
      if (r.type != ResultType.done) _error = 'Could not open the installer.';
    } catch (e) {
      _error = e is HttpException
          ? 'Update failed: ${e.message}.'
          : 'Update failed. Check the internet connection.';
    }
    if (mounted) setState(() => _downloading = false);
  }

  @override
  Widget build(BuildContext context) {
    final info = _info;
    if (info == null) return const SizedBox.shrink();
    final fg = Palette.bg;
    final text = TextStyle(color: fg, fontSize: 12, fontWeight: FontWeight.w700);
    final p = _progress;

    return Material(
      color: Palette.accent,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 4, 4, 4),
        child: Column(children: [
          Row(children: [
            Icon(Icons.system_update, color: fg, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                _error ??
                    (_downloading
                        ? (p == null
                            ? 'Downloading update...'
                            : 'Downloading update... ${(p * 100).floor()}%')
                        : _apk != null
                            ? 'Update downloaded. Tap INSTALL.'
                            : 'Update available: ${info.latestVersion}'),
                style: text,
              ),
            ),
            if (!_downloading) ...[
              if (_error != null)
                TextButton(
                  onPressed: () => launchUrl(Uri.parse(info.apkUrl),
                      mode: LaunchMode.externalApplication),
                  child: Text('BROWSER', style: text),
                ),
              TextButton(
                onPressed: _update,
                child: Text(
                    _apk != null
                        ? 'INSTALL'
                        : _error != null
                            ? 'RETRY'
                            : 'UPDATE',
                    style: text),
              ),
              IconButton(
                tooltip: 'Later',
                onPressed: () => setState(() => _info = null),
                icon: Icon(Icons.close, color: fg, size: 18),
              ),
            ] else
              const SizedBox(height: 48),
          ]),
          if (_downloading)
            LinearProgressIndicator(
                value: p, color: fg, backgroundColor: Colors.black12),
        ]),
      ),
    );
  }
}
