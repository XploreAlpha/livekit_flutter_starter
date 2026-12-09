// lib/wau/aura_visualizer.dart —— 官方 LiveKit「光环」音频动画(Flutter 移植版)
//
// ⭐ **这是官方 LiveKit 官网那个光环**(你给的那张图):
//    源:livekit/components-js · packages/shadcn/components/agents-ui/
//        agent-audio-visualizer-aura.tsx
//    ⇒ 官方只有 **React 版**;Flutter 侧 `livekit_components` **没有**
//      (实测:只有 `AudioVisualizerWidget`,就是那排灰点条形)
//    ⇒ 这里把官方那段 **180 行 GLSL** 移植到 Flutter。
//
// ⚠️ **移植时踩过的坑**(全写在 shader 文件的注释里):
//    ① 官方是 **Shadertoy 约定**(`mainImage` / `iTime` / `iResolution`)
//       ⇒ 改成 Flutter 的 **runtime_effect 约定**
//    ② uniform 必须放进 **uniform block(std140)**
//       ⇒ 否则 Vulkan 规则报错:"non-opaque uniforms outside a block"
//       (实测:Flutter 自己的官方 shader 写法也一样报错)
//    ③ 需要 `#include <flutter/runtime_effect.glsl>` + `#version 320 es`
//
// ⭐ **语义**:显示的是**主机(AI)发回来的声音**
//    ⇒ 主机没出声时是静止的呼吸环,出声时随音量起伏
//    (对应官方的 `state="speaking"`)
//
// 用法:
//    AuraVisualizer(track: 远端音轨, size: 160)
import 'dart:async';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

/// 官方光环的默认主色(#1FD5F9 —— LiveKit 品牌青)。
const Color kAuraDefaultColor = Color(0xFF1FD5F9);

/// 光环动画。
///
/// ⭐ **数据源**:远端参与者的音轨 ⇒ 走 `lk.createVisualizer`
///    ⇒ 频谱数据由 SDK 的原生音频处理给出(不需要自己算 RMS)
///
/// ⚠️ **没有音轨时**(主机没出声/还没连上)⇒ 画一个**静止的呼吸环**
///    ⇒ 界面不会空着。
class AuraVisualizer extends StatefulWidget {
  const AuraVisualizer({
    super.key,
    this.track,
    this.size = 180,
    this.color = kAuraDefaultColor,
    this.active = true,
  });

  /// 要显示的音轨(通常是远端 participant 的 audio track)。
  final lk.AudioTrack? track;

  /// 动画尺寸(正方形)。
  final double size;

  /// 主色。
  final Color color;

  /// false ⇒ 暂停动画(比如已断开)。
  final bool active;

  @override
  State<AuraVisualizer> createState() => _AuraVisualizerState();
}

class _AuraVisualizerState extends State<AuraVisualizer> with SingleTickerProviderStateMixin {
  /// ⭐⭐ **资产 key = shader 源文件路径**。
  ///
  /// ⭐ **关键机制**(实测 2026-12-09):
  ///   Flutter 工具链**自动**把 pubspec assets 里以 `.frag` 结尾的文件
  ///   编译成 FragmentProgram 资产
  ///   (见 `flutter_tools/lib/src/build_system/targets/assets.dart`
  ///   的 `AssetKind.shader` 分支 ⇒ 调 `ShaderCompiler.compileShader`)
  ///   ⇒ **不需要 `flutter_gpu_shaders` 包、不需要 build hook**!
  ///   ⇒ 编译参数由工具链决定(Android = sksl + gles + gles3 + vulkan)
  ///
  /// ⚠️ **为什么不用 `flutter_gpu_shaders`**:
  ///   那个包走 native assets build hook ⇒ 产物是 `.shaderbundle`
  ///   ⇒ 而 `FragmentProgram` 要的是 **RuntimeStage flatbuffer**
  ///   ⇒ 实测报 "Payload does not have valid identifier"
  static const _shaderAsset = 'shaders/aura.frag';

  ui.FragmentShader? _shader;
  ui.FragmentProgram? _program;

  late final AnimationController _clock = AnimationController(
    vsync: this,
    duration: const Duration(days: 1), // 只当秒表用
  );

  /// 频谱(0..1),由 SDK 的 visualizer 推过来。
  ///
  /// ⭐ 除了算 [_level] 之外,也留着给将来画频谱条用。
  List<double> get samples => _samples;

  List<double> _samples = const [];

  lk.AudioVisualizer? _visualizer;
  lk.EventsListener<lk.AudioVisualizerEvent>? _listener;

  /// 音量(0..1)—— 由频谱求平均,用来调制光环的"说话强度"。
  double _level = 0;

  @override
  void initState() {
    super.initState();
    unawaited(_clock.repeat());
    unawaited(_loadShader());
    unawaited(_attach());
  }

  @override
  void didUpdateWidget(covariant AuraVisualizer old) {
    super.didUpdateWidget(old);
    if (old.track != widget.track) {
      unawaited(_detach());
      unawaited(_attach());
    }
  }

  @override
  void dispose() {
    unawaited(_detach());
    _clock.dispose();
    _shader = null;
    super.dispose();
  }

  Future<void> _loadShader() async {
    try {
      // ⚠️ **只有 `FragmentProgram.fromAsset` 这一个入口**(实测 sky_engine
      //   painting.dart:5354;没有 fromBytes)
      final program = await ui.FragmentProgram.fromAsset(_shaderAsset);
      _program = program;
      _shader = program.fragmentShader();
    } catch (e) {
      // ⚠️ **shader 缺失不该让整个界面崩**
      //   (比如资产没打包、编译失败)
      //   ⇒ 降级成"无 shader"(见 _paintFallback)
      debugPrint('[aura] shader 加载失败(降级为纯色环):$e');
    }
  }

  Future<void> _attach() async {
    final track = widget.track;
    if (track == null) return;
    try {
      final v = lk.createVisualizer(
        track,
        options: const lk.AudioVisualizerOptions(barCount: 16),
      );
      _visualizer = v;
      _listener = v.createListener();
      _listener?.on<lk.AudioVisualizerEvent>((e) {
        if (!mounted) return;
        final vals = e.event.whereType<num>().map((n) => n.toDouble().clamp(0.0, 1.0)).toList(growable: false);
        setState(() {
          _samples = vals;
          if (vals.isNotEmpty) {
            _level = vals.reduce((a, b) => a + b) / vals.length;
          }
        });
      });
      await v.start();
    } catch (e) {
      debugPrint('[aura] visualizer 启动失败:$e');
    }
  }

  Future<void> _detach() async {
    try {
      await _listener?.dispose();
      await _visualizer?.stop();
      await _visualizer?.dispose();
    } catch (_) {
      // 清理失败无所谓(进程要退了)
    }
    _listener = null;
    _visualizer = null;
    _samples = const [];
    _level = 0;
  }

  @override
  Widget build(BuildContext context) {
    return SizedBox(
      width: widget.size,
      height: widget.size,
      child: AnimatedBuilder(
        animation: _clock,
        builder: (context, _) => CustomPaint(
          painter: _AuraPainter(
            shader: _shader,
            program: _program,
            time: (_clock.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6,
            level: _level,
            color: widget.color,
            active: widget.active,
          ),
        ),
      ),
    );
  }
}

class _AuraPainter extends CustomPainter {
  _AuraPainter({
    required this.shader,
    required this.program,
    required this.time,
    required this.level,
    required this.color,
    required this.active,
  });

  final ui.FragmentShader? shader;
  final ui.FragmentProgram? program;
  final double time;
  final double level;
  final Color color;
  final bool active;

  @override
  void paint(Canvas canvas, Size size) {
    final sh = shader;
    final prog = program;
    if (sh == null || prog == null) {
      _paintFallback(canvas, size);
      return;
    }

    // ── 设置 uniform(对应 shader 里的 uniform block 顺序)──
    //   0 uSize · 1 uTime · 2 uSpeed · 3 uBlur · 4 uScale · 5 uShape
    //   6 uFrequency · 7 uAmplitude · 8 uBloom · 9 uMix · 10 uSpacing
    //   11 uColorShift · 12 uVariance · 13 uSmoothing · 14 uMode · 15 uColor
    void setF(int i, double v) => sh.setFloat(i, v);
    void setV2(int i, double x, double y) => sh.setFloat(i, x);

    setV2(0, size.width, size.height);
    setF(1, time);
    setF(2, 1.0); // uSpeed
    setF(3, 1.0); // uBlur
    // uScale: 光环半径(官方 0.2)⇒ 说话时稍微涨一点
    setF(4, 0.2 + level * 0.03);
    setF(5, 1.0); // uShape = 圆
    setF(6, 0.5); // uFrequency
    // uAmplitude: 说话时湍流更强 ⇒ 边缘更毛躁
    setF(7, 0.5 + level * 0.35);
    setF(8, 0.0); // uBloom
    // uMix: 亮度 —— 说话时更亮
    setF(9, active ? (0.72 + level * 0.28) : 0.45);
    setF(10, 0.5); // uSpacing
    setF(11, 1.0); // uColorShift
    setF(12, 0.1 + level * 0.15); // uVariance
    setF(13, 1.0); // uSmoothing
    setF(14, 0.0); // uMode = 深色背景
    final c = color;
    sh.setFloat(15, c.r);
    sh.setFloat(16, c.g);
    sh.setFloat(17, c.b);

    final paint = Paint()..isAntiAlias = true;
    canvas.drawRect(Offset.zero & size, paint);
    canvas.drawRect(
      Offset.zero & size,
      Paint()
        ..shader = sh
        ..blendMode = BlendMode.srcOver,
    );
  }

  /// ⭐ **降级渲染**:shader 不可用时,画一个纯色的呼吸环。
  ///   (不是空白界面 ⇒ 用户仍能看到"这里有个动画")
  void _paintFallback(Canvas canvas, Size size) {
    final center = size.center(Offset.zero);
    final radius = size.shortestSide * 0.28 * (1 + level * 0.12);
    final glow = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.05
      ..color = color.withValues(alpha: 0.25 + level * 0.4)
      ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 8);
    canvas.drawCircle(center, radius, glow);

    final core = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = size.shortestSide * 0.02
      ..color = color.withValues(alpha: 0.85);
    canvas.drawCircle(center, radius, core);
  }

  @override
  bool shouldRepaint(covariant _AuraPainter old) =>
      old.time != time || old.level != level || old.shader != shader || old.color != color || old.active != active;
}

/// 找出房间里**第一个有音轨的远端参与者**。
///
/// ⭐ **为什么是"远端"**:手机是遥控器 ⇒ 它**发布**麦克风、**不显示自己**
///    ⇒ 光环要显示的是**主机(AI)发回来的声音**。
lk.AudioTrack? findRemoteAudioTrack(lk.Room room) {
  for (final p in room.remoteParticipants.values) {
    for (final pub in p.trackPublications.values) {
      if (pub.kind == lk.TrackType.AUDIO && pub.track != null) {
        return pub.track as lk.AudioTrack?;
      }
    }
  }
  return null;
}

/// 角度工具(给外部算波形用)。
double angleFor(double t, int i) => math.pi * 2 * (t + i / 16);
