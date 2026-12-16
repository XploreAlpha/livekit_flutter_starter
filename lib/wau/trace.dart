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

import 'package:flutter/material.dart';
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

/// ⭐ **当前配对服务基址**(全局)。
///
/// ⚠️ **为什么要有**:崩溃捕获要**先知道往哪报**
///   ⇒ 而"扫码前"我们并不知道 pair 地址 ⇒ 用**上次记住的**那个(SharedPreferences)
///   ⇒ 扫到码后再更新成当前的。
String? _currentPairBase;

/// 记下当前配对服务基址(供崩溃捕获用)。
void setTracePairBase(String? base) {
  final b = (base ?? '').trim();
  _currentPairBase = b.isEmpty ? null : b;
}

/// 全局崩溃捕获 ⇒ 把错误也打上去(Dart 层错误;native SIGSEGV 抓不到)。
///
/// ⚠️ **2026-12-16 修**:以前这个函数**定义了但从来没被调用**
///   ⇒ 服务器只看得到 `stage=scanned` ⇒ 后面崩在哪**完全看不见**
///   ⇒ 现在 main() 一启动就装上。
void installCrashReporter([String? pairBase]) {
  if (pairBase != null) setTracePairBase(pairBase);

  final previous = FlutterError.onError;
  FlutterError.onError = (details) {
    unawaited(
      trace(
        _currentPairBase ?? '',
        'flutter-error',
        "${details.exceptionAsString()} @ ${details.library ?? '?'} ${details.stack?.toString().split('\n').take(6).join(' | ')}",
      ),
    );
    previous?.call(details);
  };

  // ⭐⭐ **build 期的异常**(release 模式下就是**一片黑**)也能抓!
  //   ⇒ Flutter 用 `ErrorWidget.builder` 渲染 build 错误
  //   ⇒ 我们在这里把它**上报** + 渲染成**看得懂的**提示(而不是黑屏)
  ErrorWidget.builder = (details) {
    unawaited(
      trace(
        _currentPairBase ?? '',
        'build-error',
        "${details.exceptionAsString()} @ ${details.library ?? '?'} ${details.stack?.toString().split('\n').take(6).join(' | ')}",
      ),
    );
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        color: const Color(0xFF7A1010),
        padding: const EdgeInsets.all(16),
        child: Text(
          '界面出错了(已上报):\n${details.exceptionAsString()}',
          style: const TextStyle(color: Color(0xFFFFFFFF), fontSize: 12),
        ),
      ),
    );
  };
}
