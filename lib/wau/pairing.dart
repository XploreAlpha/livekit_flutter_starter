/// pairing.dart —— 手机侧的配对协议。
///
/// ⭐ **协议由主机的 `wau-voice-agent/wau_voice_agent/pairing.py` 生成**,
///    那边改这边要跟着改(两边是对偶的)。
///
/// 二维码里的内容(⚠️ **不含任何凭据**):
/// ```json
/// {
///   "sf": "wau://pair",          // schema 标记
///   "sn": "dev-host-001",        // 主机 SN
///   "host": "ws://100.125.198.80:7880",   // ⭐ LiveKit 地址(进房用)
///   "pair": "http://100.125.198.80:9110",  // ⭐ 配对服务地址(换 token 用)
///   "room": "wau-host-dev-host-001",       // 房间名(SN 派生)
///   "code_required": "1"        // 要不要用户敲配对码
/// }
/// ```
///
/// 🚨 **`host` 与 `pair` 不是一回事**:
///   · `host` 是 **WebSocket**(LiveKit)⇒ 拿来**进房**
///   · `pair` 是 **HTTP**(配对服务)⇒ 拿来**换 token**
///   混用必然失败。
library;

import 'dart:convert';

import 'package:http/http.dart' as http;

/// 二维码载荷。
class PairPayload {
  /// 主机 SN(显示用)。
  final String sn;

  /// LiveKit 地址(wss:// 或 ws://)⇒ 进房用。
  final String livekitUrl;

  /// 配对服务 HTTP 基址 ⇒ 换 token 用。
  final String pairBase;

  /// 房间名(主机侧由 SN 派生;这里只作校验/显示)。
  final String room;

  /// 要不要用户敲配对码。
  final bool codeRequired;

  const PairPayload({
    required this.sn,
    required this.livekitUrl,
    required this.pairBase,
    required this.room,
    required this.codeRequired,
  });

  /// 解析二维码原文。
  ///
  /// ⭐ **容错**:除了 JSON,也接受 `wau://pair?sn=..&host=..` 这种 URI 形式
  ///   ⇒ 以后换编码方式不用改手机端。
  ///
  /// Returns: 解析成功返回 payload;不是 WAU 配对码返回 null。
  static PairPayload? tryParse(String raw) {
    final text = raw.trim();
    if (text.isEmpty) return null;

    // ① JSON 形态
    if (text.startsWith('{')) {
      try {
        final map = jsonDecode(text) as Map<String, dynamic>;
        if (map['sf'] != 'wau://pair') return null;
        return PairPayload(
          sn: (map['sn'] ?? '').toString(),
          livekitUrl: (map['host'] ?? '').toString(),
          pairBase: (map['pair'] ?? '').toString(),
          room: (map['room'] ?? '').toString(),
          codeRequired: (map['code_required'] ?? '').toString() == '1',
        );
      } on FormatException {
        return null;
      }
    }

    // ② URI 形态:wau://pair?sn=..&host=..&pair=..&room=..&code=1
    if (text.startsWith('wau://pair')) {
      final uri = Uri.tryParse(text);
      if (uri == null) return null;
      final q = uri.queryParameters;
      return PairPayload(
        sn: q['sn'] ?? '',
        livekitUrl: q['host'] ?? '',
        pairBase: q['pair'] ?? '',
        room: q['room'] ?? '',
        codeRequired: q['code'] == '1',
      );
    }

    return null;
  }

  /// ⭐ **校验是否可用** ⇒ 给出人话错误。
  ///
  /// Returns: null 表示没问题;否则是错误原因。
  String? validate() {
    if (livekitUrl.isEmpty) return '二维码里没有 LiveKit 地址(host)';
    if (pairBase.isEmpty) return '二维码里没有配对服务地址(pair)';
    if (!livekitUrl.startsWith('ws://') && !livekitUrl.startsWith('wss://')) {
      return 'LiveKit 地址不对:$livekitUrl';
    }
    if (!pairBase.startsWith('http://') && !pairBase.startsWith('https://')) {
      return '配对服务地址不对:$pairBase';
    }
    return null;
  }

  /// ⭐ **判断是不是"旧版二维码"** ⇒ 给出可操作的提示。
  ///
  /// 旧版只有 `host` 没有 `pair` ⇒ 手机不知道去哪儿换 token。
  String? legacyHint() {
    if (pairBase.isEmpty && livekitUrl.isNotEmpty) {
      return '这是旧版二维码(只有 host、没有 pair)⇒ '
          '请在主机上升级 wau-voice-agent 后重新出码';
    }
    return null;
  }

  Map<String, dynamic> toJson() => {
    'sf': 'wau://pair',
    'sn': sn,
    'host': livekitUrl,
    'pair': pairBase,
    'room': room,
    'code_required': codeRequired ? '1' : '',
  };

  String toJsonString() => jsonEncode(toJson());

  @override
  String toString() => 'PairPayload(sn=$sn, host=$livekitUrl, pair=$pairBase)';
}

/// 换到的 join token。
class PairToken {
  /// LiveKit 地址(进房用)。
  final String url;

  /// join token(JWT)。
  final String token;

  /// 手机在房间里的身份。
  final String identity;

  /// 房间名。
  final String room;

  const PairToken({
    required this.url,
    required this.token,
    required this.identity,
    required this.room,
  });

  factory PairToken.fromJson(Map<String, dynamic> j) => PairToken(
    url: (j['url'] ?? '').toString(),
    token: (j['token'] ?? '').toString(),
    identity: (j['identity'] ?? '').toString(),
    room: (j['room'] ?? '').toString(),
  );
}

/// 配对失败(带人话原因)。
class PairException implements Exception {
  final String message;
  const PairException(this.message);

  @override
  String toString() => message;
}

/// 配对客户端:拿二维码载荷 → 换一张 join token。
class PairClient {
  /// 超时(秒)⇒ 内网,别太长。
  static const int timeoutSeconds = 15;

  /// ⭐ **拉主机的配对信息**(2026-12-13 新增)。
  ///
  /// 🚨 **为什么需要它**:手输模式下用户只知道**配对服务地址**
  ///   (如 `http://43.134.126.126:9110`),但进房要的是 **LiveKit 地址**
  ///   (`ws://43.134.126.126:7880`)—— **两者不是一回事**。
  ///   ⇒ 之前手输模式自己拼 payload,把 `host` 也填成配对地址
  ///     ⇒ 进房时连的是 `http://...:9110` ⇒ 必然失败。
  ///   ⇒ 正确做法:让主机**自己**报(`/api/pair/info`)⇒ 一份真源。
  ///
  /// [base] = 配对服务基址(可带或不带结尾 `/`)。
  static Future<PairPayload> fetchInfo(
    String base, {
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final root = base.endsWith('/')
        ? base.substring(0, base.length - 1)
        : base;
    final uri = Uri.parse('$root/api/pair/info');

    http.Response resp;
    try {
      resp = await httpClient
          .get(uri)
          .timeout(const Duration(seconds: timeoutSeconds));
    } catch (e) {
      throw PairException('连不上主机($root):$e');
    } finally {
      if (client == null) httpClient.close();
    }

    if (resp.statusCode != 200) {
      throw PairException('主机回的不是配对信息(HTTP ${resp.statusCode})');
    }

    final payload = PairPayload.tryParse(resp.body);
    if (payload == null) {
      throw PairException('主机回的不是 WAU 配对信息');
    }
    return payload;
  }

  /// 换 token。
  ///
  /// [code] = 配对码(主机 `code_required` 时必填)。
  ///
  /// 🚨 **手机零长期凭据**:每次进房都现换一张**短期** token
  ///   ⇒ 主机那边的 key 泄露也只影响 1 小时。
  static Future<PairToken> exchange(
    PairPayload payload, {
    String? code,
    http.Client? client,
  }) async {
    final httpClient = client ?? http.Client();
    final base = payload.pairBase.endsWith('/')
        ? payload.pairBase.substring(0, payload.pairBase.length - 1)
        : payload.pairBase;
    final uri = Uri.parse('$base/api/pair/token');

    http.Response resp;
    try {
      resp = await httpClient
          .post(
            uri,
            headers: const {'Content-Type': 'application/json'},
            body: jsonEncode({
              if (code != null && code.isNotEmpty) 'code': code,
            }),
          )
          .timeout(const Duration(seconds: timeoutSeconds));
    } catch (e) {
      throw PairException('连不上主机($base):$e');
    } finally {
      if (client == null) httpClient.close();
    }

    Map<String, dynamic> body;
    try {
      body = jsonDecode(resp.body) as Map<String, dynamic>;
    } on FormatException {
      throw PairException('主机回的不是 JSON(HTTP ${resp.statusCode})');
    }

    if (resp.statusCode != 200) {
      final err = (body['error'] ?? '').toString();
      if (resp.statusCode == 403) {
        throw PairException(err.isEmpty ? '配对码不对' : err);
      }
      throw PairException(err.isEmpty ? '配对失败(HTTP ${resp.statusCode})' : err);
    }

    final token = PairToken.fromJson(body);
    if (token.token.isEmpty) throw PairException('主机没给 token');
    return token;
  }
}
