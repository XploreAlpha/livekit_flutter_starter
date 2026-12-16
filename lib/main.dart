/// main.dart —— WAU 手机端入口。
///
/// ⭐ **它是什么**:WAU AI Agent 主机的**遥控器**。
///   主机上跑着「接线员」(wau-voice-agent)——
///   它收语音 → 调 WAU 内核派活 → 回答案 + 开 A2UI 窗口。
///   手机只负责:扫码配对 → 进房 → 送语音 / 送照片。
///
/// 🚨 **零长期凭据**:每次进房都现换一张短期 join token(1 小时)。
library;

import 'package:flutter/material.dart';

import 'wau/pair_screen.dart';
import 'wau/session.dart';
import 'wau/trace.dart';

void main() {
  // ⭐ **崩溃捕获必须一开始就装上**(2026-12-16):
  //   现象:扫码后黑屏,服务器只看得到 `stage=scanned` ⇒ 崩在哪看不见
  //   ⇒ 现在 build 期的异常也会上报(还顺手渲染成人话提示,不是黑屏)
  installCrashReporter();
  runApp(const WauPhoneApp());
}

class WauPhoneApp extends StatefulWidget {
  const WauPhoneApp({super.key});

  @override
  State<WauPhoneApp> createState() => _WauPhoneAppState();
}

class _WauPhoneAppState extends State<WauPhoneApp> {
  final WauSession _session = WauSession();

  @override
  void dispose() {
    _session.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final seed = const Color(0xFF1F6FEB);
    return MaterialApp(
      title: 'WAU 主机',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: seed),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        colorScheme: ColorScheme.fromSeed(
          seedColor: seed,
          brightness: Brightness.dark,
        ),
        useMaterial3: true,
      ),
      home: PairScreen(session: _session),
    );
  }
}
