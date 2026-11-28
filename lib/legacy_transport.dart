import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:charset/charset.dart' as charset;
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Pure-Dart implementation of the original v1.30 relay transport.
///
/// `libcpp.so` only computed the short-lived `appver` signature. The recovered
/// HMAC recipe is reproduced here so the same relay works on iOS and desktop.
abstract final class LegacyTransport {
  static final _relay = _RelayClient();

  static Future<void> setUpdatePriority(bool enabled) async {}
  static Future<String> request(String action) => _relay.request(action);
  static Future<String> accountRequest(String action) =>
      _relay.accountRequest(action);
  static Future<String> sessionRead(String action) async =>
      await hasSession() ? accountRequest(action) : request(action);
  static Future<String> login(String action) => _relay.login(action);
  static Future<bool> hasSession() => _relay.hasSession();
  static Future<void> clearSession() => _relay.clearSession();
  static Future<Uint8List> accountAvatar() => _relay.accountAvatar();
  static Future<String> publicationPage(int library, int page) =>
      sessionRead('action=novellist&sort=$library&page=$page&t=0');

  /// The separate website login is optional and only affected the retired
  /// publication catalogue. The regular relay account remains usable.
  static Future<void> connectPublications(
    String username,
    String password,
  ) async {}

  static Future<Uint8List> cover(int aid) =>
      _relay.bytes('action=book&do=cover&aid=$aid', limit: 4 * 1024 * 1024);

  static Future<Uint8List> illustration(
    String url, {
    bool cacheForViewing = true,
  }) async {
    final uri = Uri.tryParse(url);
    if (uri == null ||
        uri.scheme != 'https' ||
        uri.userInfo.isNotEmpty ||
        !_imageHosts.contains(uri.host)) {
      throw const FormatException('插图地址不可用');
    }
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..autoUncompress = true;
    try {
      final request = await client
          .getUrl(uri)
          .timeout(const Duration(seconds: 12));
      request.followRedirects = true;
      request.maxRedirects = 4;
      request.headers.set('Accept', 'image/*');
      final response = await request.close().timeout(
        const Duration(seconds: 15),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.listen((_) {}).cancel();
        throw FormatException('插图请求失败（HTTP ${response.statusCode}）');
      }
      final bytes = await _readBounded(response, 8 * 1024 * 1024);
      _validateImage(bytes);
      return bytes;
    } finally {
      client.close(force: true);
    }
  }

  static Future<void> clearIllustrations() async {}

  static Future<String> encodeReview(String text) async {
    final encoded = charset.gbk.encode(text);
    if (charset.gbk.decode(encoded, allowMalformed: false) != text) {
      throw const FormatException('原版书评接口不支持表情或特殊字符');
    }
    final percent = encoded
        .map(
          (value) =>
              '%${value.toRadixString(16).padLeft(2, '0').toUpperCase()}',
        )
        .join();
    return base64.encode(utf8.encode(percent));
  }

  static const _imageHosts = {
    'img.wenku8.com',
    'pic.wenku8.com',
    'pic.wenku8.cn',
    'pic.wenku8.net',
    'pic.777743.xyz',
  };
}

class _RelayClient {
  static const _endpoint = 'https://wenku8-relay.mewx.org/';
  static const _version = '1.30';
  static const _flavor = 'digital-bento';
  static const _storageChannel = MethodChannel(
    'org.mewx.wenku8/legacy_session',
  );

  final _cookies = <String, String>{};
  Future<void>? _loading;
  bool _loaded = false;

  Future<void> _ensureLoaded() => _loading ??= () async {
    try {
      String? stored;
      try {
        stored = await _storageChannel.invokeMethod<String>('read');
      } on MissingPluginException {
        stored =
            (await SharedPreferences.getInstance()).getString(
              'legacy-wenku-session-v2',
            );
      }
      if (stored != null && stored.isNotEmpty) {
        final map = jsonDecode(stored);
        if (map is Map && map.length <= 32) {
          for (final entry in map.entries) {
            final name = '${entry.key}';
            final value = '${entry.value}';
            if (_validCookie(name, value)) _cookies[name] = value;
          }
        }
      }
    } catch (_) {
      _cookies.clear();
    } finally {
      _loaded = true;
    }
  }();

  Future<String> request(String action) async {
    final reply = await _send(action);
    return reply.text!;
  }

  Future<String> login(String action) async {
    await _ensureLoaded();
    final reply = await _send(action, cookies: const {});
    final text = reply.text!.trim();
    if (text == '1') {
      _cookies
        ..clear()
        ..addAll(reply.cookies);
      await _persist();
    }
    return reply.text!;
  }

  Future<String> accountRequest(String action) async {
    await _ensureLoaded();
    if (!_hasSession) return '4';
    final reply = await _send(action, cookies: _cookies);
    if (reply.text!.trim() != '4') {
      _cookies
        ..clear()
        ..addAll(reply.cookies);
      await _persist();
    }
    return reply.text!;
  }

  Future<bool> hasSession() async {
    await _ensureLoaded();
    return _hasSession;
  }

  bool get _hasSession =>
      RegExp(r'^[A-Za-z0-9,\-]{8,256}$').hasMatch(_cookies['PHPSESSID'] ?? '');

  Future<void> clearSession() async {
    await _ensureLoaded();
    _cookies.clear();
    try {
      await _storageChannel.invokeMethod<void>('write', null);
    } on MissingPluginException {
      await (await SharedPreferences.getInstance()).remove(
        'legacy-wenku-session-v2',
      );
    }
  }

  Future<Uint8List> accountAvatar() async {
    final bytes = await this.bytes(
      'action=avatar',
      limit: 2 * 1024 * 1024,
    );
    _validateImage(bytes);
    return bytes;
  }

  Future<Uint8List> bytes(String action, {required int limit}) async {
    await _ensureLoaded();
    final reply = await _send(
      action,
      cookies: _hasSession ? _cookies : const {},
      byteLimit: limit,
    );
    return reply.bytes;
  }

  Future<void> _persist() async {
    final value = jsonEncode(_cookies);
    try {
      await _storageChannel.invokeMethod<void>('write', value);
    } on MissingPluginException {
      await (await SharedPreferences.getInstance()).setString(
        'legacy-wenku-session-v2',
        value,
      );
    }
  }

  Future<_RelayReply> _send(
    String action, {
    Map<String, String>? cookies,
    int byteLimit = 8 * 1024 * 1024,
  }) async {
    if (!_loaded) await _ensureLoaded();
    if (action.trim().isEmpty || action.length > 60000) {
      throw const FormatException('在线请求参数无效');
    }
    final now = DateTime.now();
    final minutes = now.millisecondsSinceEpoch ~/ 1000 ~/ 60;
    final message = '$_version|$_flavor|$minutes';
    final digest = Hmac(
      sha256,
      utf8.encode(_flavor),
    ).convert(utf8.encode(message)).toString();
    final appver = '$_version-$_flavor-${digest.substring(12, 20)}';
    final body = Uri(
      queryParameters: {
        'request': base64.encode(utf8.encode(action)),
        'appver': appver,
        'timetoken': '${now.millisecondsSinceEpoch}',
      },
    ).query;
    final client = HttpClient()
      ..connectionTimeout = const Duration(seconds: 8)
      ..autoUncompress = true;
    try {
      final request = await client
          .postUrl(Uri.parse(_endpoint))
          .timeout(const Duration(seconds: 12));
      request.followRedirects = false;
      request.headers
        ..set(
          HttpHeaders.contentTypeHeader,
          'application/x-www-form-urlencoded; charset=UTF-8',
        )
        ..set('User-Agent', 'okhttp/4.12.0')
        ..set('Accept-Encoding', 'gzip');
      final activeCookies = cookies ?? _cookies;
      if (activeCookies.isNotEmpty) {
        request.headers.set(
          HttpHeaders.cookieHeader,
          activeCookies.entries
              .map((entry) => '${entry.key}=${entry.value}')
              .join('; '),
        );
      }
      request.add(utf8.encode(body));
      final response = await request.close().timeout(
        const Duration(seconds: 25),
      );
      if (response.statusCode < 200 || response.statusCode >= 300) {
        await response.listen((_) {}).cancel();
        throw FormatException('在线服务返回 HTTP ${response.statusCode}');
      }
      final nextCookies = Map<String, String>.from(activeCookies);
      for (final cookie in response.cookies) {
        if (!_validCookie(cookie.name, cookie.value)) continue;
        if (cookie.value.isEmpty) {
          nextCookies.remove(cookie.name);
        } else {
          nextCookies[cookie.name] = cookie.value;
        }
      }
      final bytes = await _readBounded(response, byteLimit);
      final contentType = response.headers.contentType?.mimeType ?? '';
      if (contentType.startsWith('image/')) {
        return _RelayReply(bytes, nextCookies);
      }
      return _RelayReply(
        bytes,
        nextCookies,
        text: utf8.decode(bytes, allowMalformed: true),
      );
    } on SocketException {
      throw const FormatException('无法连接在线服务，请检查网络');
    } on TimeoutException {
      throw const FormatException('在线服务连接超时，请稍后重试');
    } finally {
      client.close(force: true);
    }
  }

  static bool _validCookie(String name, String value) =>
      RegExp(r"^[!#$%&'*+.^_`|~A-Za-z0-9-]+$").hasMatch(name) &&
      value.length <= 8192 &&
      value.runes.every((code) => code >= 0x21 && code <= 0x7e && code != 0x3b);
}

class _RelayReply {
  const _RelayReply(this.bytes, this.cookies, {this.text});
  final Uint8List bytes;
  final Map<String, String> cookies;
  final String? text;
}

Future<Uint8List> _readBounded(
  HttpClientResponse response,
  int limit,
) async {
  final result = BytesBuilder(copy: false);
  await for (final part in response.timeout(const Duration(seconds: 25))) {
    if (result.length + part.length > limit) {
      throw const FormatException('在线数据超过大小限制');
    }
    result.add(part);
  }
  return result.takeBytes();
}

void _validateImage(Uint8List bytes) {
  if (bytes.length < 12) throw const FormatException('图片内容为空');
  final jpeg = bytes[0] == 0xff && bytes[1] == 0xd8;
  final png =
      bytes[0] == 0x89 &&
      bytes[1] == 0x50 &&
      bytes[2] == 0x4e &&
      bytes[3] == 0x47;
  final gif =
      utf8.decode(bytes.take(4).toList(), allowMalformed: true) == 'GIF8';
  final webp =
      utf8.decode(bytes.take(4).toList(), allowMalformed: true) == 'RIFF' &&
      utf8.decode(bytes.skip(8).take(4).toList(), allowMalformed: true) ==
          'WEBP';
  if (!jpeg && !png && !gif && !webp) {
    throw const FormatException('在线返回的不是有效图片');
  }
}
