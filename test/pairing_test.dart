/// pairing_test.dart —— 配对协议的测试。
///
/// ⭐ **这是手机端与主机端之间的对偶契约**
///    (主机那边:`wau-voice-agent/wau_voice_agent/pairing.py`)
///    ⇒ 那边改了这边必须跟着改 ⇒ 这里把格式钉死。
///
/// 🚨 **断言落在生产实采的真实字节上**
///    (per feedback-assert-on-serialized-bytes):
///    下面的 JSON 是**真机实测**从主机的 `/api/pair/info` 拿回来的。
library;

import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:wau_phone_app/wau/pairing.dart';

/// ⭐ 真机实测的二维码载荷(2026-12-08,主机 wau-voice-agent 实跑)。
const String productionPayload = '''
{
  "sf": "wau://pair",
  "sn": "dev-inamoto888-IMINI-Series",
  "host": "ws://100.125.198.80:7880",
  "pair": "http://100.125.198.80:9110",
  "room": "wau-host-dev-inamoto888-IMINI-Series",
  "code_required": "1"
}
''';

/// ⭐ 真机实测的二维码载荷(2026-12-13,**公网部署**的服务器 wau-voice-agent 实跑)。
///
/// 🚨 与上面的 mini host 载荷的差别:**host 与 pair 都是公网 IP**
///    ⇒ 手机不用装 NetBird ⇒ **零安装**。
const String serverPayload = '''
{
  "sf": "wau://pair",
  "sn": "dev-server-sg-001",
  "host": "ws://43.134.126.126:7880",
  "pair": "http://43.134.126.126:9110",
  "room": "wau-host-dev-server-sg-001",
  "code_required": "1"
}
''';

void main() {
  group('PairPayload.tryParse', () {
    test('解析生产实采的载荷', () {
      final p = PairPayload.tryParse(productionPayload);
      expect(p, isNotNull);
      expect(p!.sn, 'dev-inamoto888-IMINI-Series');
      expect(p.livekitUrl, 'ws://100.125.198.80:7880');
      expect(p.pairBase, 'http://100.125.198.80:9110');
      expect(p.room, 'wau-host-dev-inamoto888-IMINI-Series');
      expect(p.codeRequired, isTrue);
    });

    test('🚨 host 与 pair 不是一回事', () {
      // host = LiveKit(WebSocket)⇒ 进房
      // pair = 配对服务(HTTP)   ⇒ 换 token
      final p = PairPayload.tryParse(productionPayload)!;
      expect(p.livekitUrl.startsWith('ws'), isTrue);
      expect(p.pairBase.startsWith('http'), isTrue);
      expect(p.livekitUrl, isNot(p.pairBase));
    });

    test('code_required 为空 ⇒ 不需要配对码', () {
      final p = PairPayload.tryParse(
        '{"sf":"wau://pair","sn":"x","host":"ws://h:7880",'
        '"pair":"http://h:9110","room":"r","code_required":""}',
      )!;
      expect(p.codeRequired, isFalse);
    });

    test('也认 URI 形态', () {
      final p = PairPayload.tryParse(
        'wau://pair?sn=HOST-1&host=ws://10.0.0.1:7880&pair=http://10.0.0.1:9110&room=r&code=1',
      )!;
      expect(p.sn, 'HOST-1');
      expect(p.livekitUrl, 'ws://10.0.0.1:7880');
      expect(p.pairBase, 'http://10.0.0.1:9110');
      expect(p.codeRequired, isTrue);
    });

    test('不是 WAU 配对码 ⇒ null', () {
      expect(PairPayload.tryParse('随便一段文字'), isNull);
      expect(PairPayload.tryParse(''), isNull);
      expect(PairPayload.tryParse('{"sf":"other"}'), isNull);
      expect(PairPayload.tryParse('{坏 JSON'), isNull);
    });
  });

  group('校验与提示', () {
    test('缺 pair ⇒ 报"旧版二维码"并给出可操作提示', () {
      final p = PairPayload.tryParse(
        '{"sf":"wau://pair","sn":"x","host":"ws://h:7880","room":"r"}',
      )!;
      expect(p.legacyHint(), contains('旧版二维码'));
      expect(p.validate(), contains('配对服务地址'));
    });

    test('地址不是 ws/http ⇒ 报出来', () {
      final p = PairPayload.tryParse(
        '{"sf":"wau://pair","sn":"x","host":"h:7880","pair":"h:9110","room":"r"}',
      )!;
      expect(p.validate(), isNotNull);
    });

    test('缺 host ⇒ 报出来', () {
      final p = PairPayload.tryParse(
        '{"sf":"wau://pair","sn":"x","pair":"http://h:9110","room":"r"}',
      )!;
      expect(p.validate(), contains('LiveKit'));
    });

    test('完整载荷 ⇒ 没有问题', () {
      final p = PairPayload.tryParse(productionPayload)!;
      expect(p.validate(), isNull);
      expect(p.legacyHint(), isNull);
    });
  });

  group('往返', () {
    test('存了再读出来是一样的(手机要记住主机)', () {
      final p = PairPayload.tryParse(productionPayload)!;
      final again = PairPayload.tryParse(p.toJsonString())!;
      expect(again.sn, p.sn);
      expect(again.livekitUrl, p.livekitUrl);
      expect(again.pairBase, p.pairBase);
      expect(again.room, p.room);
      expect(again.codeRequired, p.codeRequired);
    });
  });

  group('PairToken', () {
    test('解析主机回的响应', () {
      // 真机实测的响应形状
      final raw = jsonEncode({
        'url': 'ws://100.125.198.80:7880',
        'token': 'eyJhbGciOiJIUzI1NiJ9.aaa.bbb',
        'identity': 'phone-4ee2eb75dc3a1061',
        'room': 'wau-host-dev-inamoto888-IMINI-Series',
      });
      final t = PairToken.fromJson(jsonDecode(raw) as Map<String, dynamic>);
      expect(t.url, 'ws://100.125.198.80:7880');
      expect(t.identity, 'phone-4ee2eb75dc3a1061');
      expect(t.room, 'wau-host-dev-inamoto888-IMINI-Series');
      expect(t.token, isNotEmpty);
    });
  });

  group('服务器(公网)载荷', () {
    test('解析公网部署的实测载荷', () {
      final p = PairPayload.tryParse(serverPayload);
      expect(p, isNotNull);
      expect(p!.sn, 'dev-server-sg-001');
      expect(p.livekitUrl, 'ws://43.134.126.126:7880');
      expect(p.pairBase, 'http://43.134.126.126:9110');
      expect(p.room, 'wau-host-dev-server-sg-001');
      expect(p.codeRequired, isTrue);
    });

    test('公网载荷 ⇒ 校验通过(host/pair 不同)', () {
      final p = PairPayload.tryParse(serverPayload)!;
      expect(p.validate(), isNull);
      expect(p.livekitUrl, isNot(p.pairBase));
    });
  });

  group('PairClient.fetchInfo(手输模式用主机自报的)', () {
    test('拉回主机自报的信息 ⇒ host 正确是 ws://', () async {
      // 🚨 **回归钉子**(2026-12-13):
      //   手输模式之前自己拼 payload,把 host 也填成用户输入的配对地址
      //   ⇒ 拿 http:// 当 WebSocket 地址 ⇒ 必然连不上。
      //   ⇒ 现在改成问主机要 ⇒ host 必须是 ws://…:7880。
      late Uri hit;
      final client = MockClient((req) async {
        hit = req.url;
        return http.Response(serverPayload, 200);
      });

      final p = await PairClient.fetchInfo(
        'http://43.134.126.126:9110',
        client: client,
      );

      expect(hit.path, '/api/pair/info');
      expect(p.livekitUrl, 'ws://43.134.126.126:7880');
      expect(p.pairBase, 'http://43.134.126.126:9110');
    });

    test('结尾带 / ⇒ 也拼对', () async {
      late Uri hit;
      final client = MockClient((req) async {
        hit = req.url;
        return http.Response(serverPayload, 200);
      });
      await PairClient.fetchInfo('http://43.134.126.126:9110/', client: client);
      expect(hit.path, '/api/pair/info');
    });

    test('主机回的不是配对信息 ⇒ 报人话', () async {
      final client = MockClient((_) async => http.Response('随便', 200));
      expect(
        () => PairClient.fetchInfo('http://h:9110', client: client),
        throwsA(isA<PairException>()),
      );
    });

    test('主机回 404 ⇒ 报出来', () async {
      final client = MockClient((_) async => http.Response('nope', 404));
      expect(
        () => PairClient.fetchInfo('http://h:9110', client: client),
        throwsA(isA<PairException>()),
      );
    });

    test('连不上 ⇒ 报人话', () async {
      final client = MockClient((_) async => throw const SocketException(' refused'));
      expect(
        () => PairClient.fetchInfo('http://h:9110', client: client),
        throwsA(isA<PairException>()),
      );
    });
  });
}
