// trace.dart —— 手机端**诊断打点**(2026-12-13)
//
// ⭐ **为什么需要**:
//   现象:扫完码 → 看到扫出来的内容 → 一秒后闪退(黑屏)。
//   但服务器只看到一次 `POST /api/pair/token → 403`,**之后零请求**
//   ⇒ 光看日志**看不出崩在哪一步**。
//
//   ⇒ 手机在关键节点打点 ⇒ 服务器按顺序一记 ⇒ **崩点一眼可见**。
//
// ⚠️ **两个设计约束**(都是为了「打点本身绝不能成为崩溃原因」):
//   ① **只用 dart:io 的 HttpClient**,不碰 livekit
//      ⇒ 打点失败/崩溃都不会牵扯到 native 库
//   ② **全部 try/catch + 超时**,失败就静默
//      ⇒ 打点本身永远不抛异常
//
// ⚠️ **端点是纯诊断**(只往服务器日志写一行)⇒ 公开可读也无危害。

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:http/http.dart' as http;

/// 打点超时(秒)⇒ 绝不能拖慢主流程。
const _traceTimeout = Duration(seconds: 3);

/// 打一次点(失败静默)。
///
/// [stage] 阶段名;[detail] 补充信息(会自动截断)。
Future<void> trace(String pairBase, String stage, [String detail = '']) async {
  try {
    var base = pairBase.trim();
    while (base.endsWith('/')) {
      base = base.substring(0, base.length - 1);
    }
    if (base.isEmpty) return;
    final uri = Uri.parse('$base/api/pair/trace');
    // ⚠️ **用 package:http 而不是 dart:io**(2026-12-13 实测):
    //   dart:io 的 HttpClient 不知道 body 长度 ⇒ 用 **chunked** 编码
    //   ⇒ 服务端只读 Content-Length ⇒ 读不到 body ⇒ stage 解析成空
    //   ⇒ package:http 会设 Content-Length ⇒ 服务端读得到。
    await http
        .post(
          uri,
          headers: const {'Content-Type': 'application/json'},
          body: jsonEncode({
            'stage': stage,
            'detail': detail.length > 200 ? detail.substring(0, 200) : detail,
          }),
        )
        .timeout(_traceTimeout);
  } catch (_) {
    // ⚠️ **打点失败一律吞掉** ⇒ 绝不影响主流程
  }
}

/// 全局崩溃捕获 ⇒ 把错误也打上去(Dart 层错误;native SIGSEGV 抓不到)。
void installCrashReporter(String pairBase) {
  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    unawaited(
      trace(
        pairBase,
        'flutter-error',
        '${details.exceptionAsString()} @ ${details.library ?? '?'} ${details.stack?.toString().split('\n').take(3).join(' | ') ?? ''}',
      ),
    );
    previous?.call(details);
  };
}
