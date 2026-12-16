/// audio_visualizer.dart —— 官方 agent-starter-flutter 的音频动画(条形波)。
///
/// ⭐ **这是从官方 LiveKit Flutter 模板逐行移植过来的**:
///    源:`livekit_components 1.3.1`
///       `lib/src/ui/widgets/track/audio_visualizer_widget.dart`
///    · 官方 `agent_screen.dart` 的 `AgentTrackView` 在 agent 没有视频轨时
///      用的就是 `AudioVisualizerWidget`(一排圆角条)。
///    · 这里移植了官方的 `SoundWaveformWidget` + `BarsView`
///      (含 thinking / listening / active 三态)。
///    · 唯一差别:官方从 `TrackReferenceContext`(provider)里拿音轨,
///      我们**直接传** `audioTrack` + `participant`
///      ⇒ 不用引入 `livekit_components` 那一串依赖
///        (google_fonts / chat_bubbles / flutter_background / responsive_builder)。
///
/// 🚨 **为什么删掉了原来那个「光环」shader**(`shaders/aura.frag`):
///    ① `runtime_effect` 在 Android(Impeller)与桌面(Skia)行为不一致
///       ⇒ 手机上 shader 根本没画出来;
///    ② uniform 下标算错了:`vec2 uSize` 占 **2** 个 float、
///       `vec3 uColor` 按 std140 对齐占 **4** 个
///       ⇒ 原来按 0/1/2… 顺序塞值,shader 收到的是垃圾;
///    ③ 最致命:painter 里先 `canvas.drawRect(..., Paint())`
///       ⇒ **`Paint()` 默认是纯黑** ⇒ shader 一透明,屏幕上就是一个**黑方块**
///       (这正是手机上看到的现象)。
///    ⇒ 官方 Flutter 侧压根没有光环 shader,只有这排条形波 ⇒ 直接用官方的。
library;

import 'dart:async';
import 'dart:math' as math;
import 'dart:math' show max;

import 'package:flutter/material.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

/// 官方 `AudioVisualizerWidgetOptions` 的等价物。
///
/// ⭐ 参数与官方**一模一样**(官方里 `width` / `minHeight` / `maxHeight`
///   其实没被 `BarsView` 用到,这里也照样保留,方便以后对齐官方升级)。
class WauVisualizerOptions {
  final int barCount;
  final bool centeredBands;
  final double width;
  final double minHeight;
  final double maxHeight;
  final int durationInMilliseconds;
  final Color? color;
  final double spacing;
  final double cornerRadius;
  final double barMinOpacity;

  const WauVisualizerOptions({
    this.barCount = 7,
    this.centeredBands = true,
    this.width = 12,
    this.minHeight = 12,
    this.maxHeight = 100,
    this.durationInMilliseconds = 500,
    this.color,
    this.spacing = 5,
    this.cornerRadius = 9999,
    this.barMinOpacity = 0.2,
  });

  @override
  bool operator ==(Object other) {
    if (identical(this, other)) return true;
    return other is WauVisualizerOptions &&
        other.barCount == barCount &&
        other.centeredBands == centeredBands &&
        other.width == width &&
        other.minHeight == minHeight &&
        other.maxHeight == maxHeight &&
        other.durationInMilliseconds == durationInMilliseconds &&
        other.color == color &&
        other.spacing == spacing &&
        other.cornerRadius == cornerRadius &&
        other.barMinOpacity == barMinOpacity;
  }

  @override
  int get hashCode => Object.hash(
    barCount,
    centeredBands,
    width,
    minHeight,
    maxHeight,
    durationInMilliseconds,
    color,
    spacing,
    cornerRadius,
    barMinOpacity,
  );
}

/// 官方 `VisualizerState`。
enum WauVisualizerState {
  /// agent 在思考 ⇒ 条形做一道扫过的渐变。
  thinking,

  /// 还没连上 / 在听 ⇒ 极淡的呼吸。
  listening,

  /// 在出声 ⇒ 条形跟着频谱走。
  active,
}

/// 官方 `AudioVisualizerWidget` 的移植版。
///
/// ⭐ **显示谁的声音**:传远端(主机接线员)的音轨 ⇒ 看到的是**主机在说话**。
///    传本地音轨 ⇒ 看到的是**自己麦克风**的音量(官方控制条里就有一小个)。
class WauAudioVisualizer extends StatefulWidget {
  const WauAudioVisualizer({
    super.key,
    this.audioTrack,
    this.participant,
    this.options = const WauVisualizerOptions(),
    this.onEnergy,
    this.level = 0,
    this.isSpeaking = false,
  });

  final lk.AudioTrack? audioTrack;

  /// ⭐ **音频能量回调**(0..1)⇒ 用来**自证**"到底有没有声音流进来"。
  ///
  /// 🚨 **为什么需要**:2026-12-16 服务器明明合成了音频,手机却没声音
  ///   ⇒ 光看服务器日志分不清「没订阅到」还是「订阅了但是静音的」
  ///   ⇒ 这个回调能把**手机上真实流过的能量**报上去。
  final ValueChanged<double>? onEnergy;

  /// ⭐⭐⭐ **服务器侧音量**(0..1)⇒ **原生 visualizer 不可用时的兜底**。
  ///
  /// 🚨 **为什么需要**(2026-12-16 实测):`livekit_client 2.15` 在 Android 上
  ///   用的是 **livekit_ffi 引擎** ⇒ 远端音轨**不是** flutter_webrtc 的 track
  ///   ⇒ `Native.startVisualizer` 报 "track not found" ⇒ 永远收不到样本
  ///   ⇒ 条形波不动。
  /// ⇒ 用**服务器算好的说话人音量**合成 ⇒ 不依赖原生插件,各平台一致。
  final double level;

  /// 主机是不是正在说话(⇒ 用官方 "active" 态:实心条)。
  final bool isSpeaking;

  /// 音轨的归属者(用来判断是不是 agent、agent 在干嘛)。
  final lk.Participant? participant;

  final WauVisualizerOptions options;

  @override
  State<WauAudioVisualizer> createState() => _WauAudioVisualizerState();
}

class _WauAudioVisualizerState extends State<WauAudioVisualizer> with SingleTickerProviderStateMixin {
  late final AnimationController _controller = AnimationController(
    duration: Duration(milliseconds: widget.options.durationInMilliseconds),
    vsync: this,
  );

  late final Animation<double> _pulseAnimation = CurvedAnimation(
    parent: _controller,
    curve: Curves.easeInOut,
  );

  /// 频谱采样(0..1),由 SDK 的 native 音频处理给。
  List<double> _samples = const [];

  lk.AudioVisualizer? _visualizer;
  lk.EventsListener<lk.AudioVisualizerEvent>? _visualizerListener;
  lk.EventsListener<lk.ParticipantEvent>? _participantListener;

  /// agent 状态(官方靠 participant attributes 拿)。
  lk.AgentState _agentState = lk.AgentState.initializing;

  @override
  void initState() {
    super.initState();
    _samples = List.filled(widget.options.barCount, 0.0);
    unawaited(_controller.repeat(reverse: true));
    unawaited(_attachListeners());
  }

  @override
  void didUpdateWidget(covariant WauAudioVisualizer oldWidget) {
    super.didUpdateWidget(oldWidget);
    final changed =
        oldWidget.participant?.sid != widget.participant?.sid ||
        oldWidget.audioTrack?.sid != widget.audioTrack?.sid ||
        oldWidget.options != widget.options;
    if (changed) {
      unawaited(_detachListeners().then((_) => _attachListeners()));
    }
  }

  @override
  void dispose() {
    _controller.dispose();
    unawaited(_detachListeners());
    super.dispose();
  }

  Future<void> _attachListeners() async {
    final participant = widget.participant;
    if (participant != null) {
      _participantListener = participant.createListener();
      // 对方把音轨静音了 ⇒ 条形归零。
      _participantListener?.on<lk.TrackMutedEvent>((_) {
        if (!mounted) return;
        setState(() {
          _samples = List.filled(widget.options.barCount, 0.0);
        });
      });
      // agent 状态变化(thinking / listening / speaking …)。
      if (participant.kind == lk.ParticipantKind.AGENT) {
        _participantListener?.on<lk.ParticipantAttributesChanged>((e) {
          if (!mounted) return;
          final attrs = lk.AgentAttributes.fromJson(e.attributes);
          setState(() {
            _agentState = attrs.lkAgentState ?? lk.AgentState.initializing;
          });
        });
      }
    }

    final track = widget.audioTrack;
    if (track != null) {
      try {
        _visualizer = lk.createVisualizer(
          track,
          options: lk.AudioVisualizerOptions(
            barCount: widget.options.barCount,
            centeredBands: widget.options.centeredBands,
          ),
        );
        _visualizerListener = _visualizer?.createListener();
        _visualizerListener?.on<lk.AudioVisualizerEvent>((e) {
          if (!mounted) return;
          final vals = e.event.map((v) => (v as num).toDouble()).toList(growable: false);
          setState(() {
            _samples = vals.isEmpty ? List.filled(widget.options.barCount, 0.0) : vals;
          });
          // ⭐ **自证**:把这一帧的能量报出去(只在"有声音"时喊,免得刷屏)
          final cb = widget.onEnergy;
          if (cb != null && vals.isNotEmpty) {
            final energy = vals.reduce((a, b) => a > b ? a : b);
            if (energy > 0.02) cb(energy);
          }
        });
        await _visualizer?.start();
      } catch (e) {
        debugPrint('[visualizer] 启动失败:$e');
      }
    }
  }

  Future<void> _detachListeners() async {
    try {
      await _visualizer?.stop();
      await _visualizer?.dispose();
    } catch (_) {
      // 清理失败无所谓(进程要退了)
    }
    _visualizer = null;

    await _visualizerListener?.dispose();
    _visualizerListener = null;
    await _participantListener?.dispose();
    _participantListener = null;
  }

  Color _computeColor(BuildContext ctx) => widget.options.color ?? Theme.of(ctx).colorScheme.primary;

  Color _thinkingColor(int index, int activeIndex) {
    final distance = (index - activeIndex).abs();
    final maxDistance = _samples.length / 4;
    final gradientStrength = (1.0 - (distance / maxDistance)).clamp(0.0, 1.0);
    final alpha = widget.options.barMinOpacity + (gradientStrength * (1.0 - widget.options.barMinOpacity));
    return _computeColor(context).withValues(alpha: alpha);
  }

  Color _listeningColor(int index, int centerIndex) {
    const baseAlpha = 0.1;
    final alpha = index == centerIndex ? baseAlpha + (_pulseAnimation.value - baseAlpha) : baseAlpha;
    return _computeColor(context).withValues(alpha: alpha);
  }

  WauVisualizerState _determineState() {
    final p = widget.participant;
    if (p?.kind == lk.ParticipantKind.AGENT && _agentState == lk.AgentState.thinking) {
      return WauVisualizerState.thinking;
    }
    if (p == null ||
        (p.kind == lk.ParticipantKind.AGENT &&
            (_agentState == lk.AgentState.initializing || _agentState == lk.AgentState.listening))) {
      // ⚠️ **官方就是 listening**(淡淡的呼吸)⇒ 但那条"属性事件"可能错过
      //   (agent 早就在说话、我们后接上的监听)
      //   ⇒ **只要音频样本已经有能量**,就按 active 走
      //   ⇒ 否则会出现"明明在出声、动画却不动/不动声色"。
      if (_samples.any((s) => s > 0.02) || widget.level > 0.02 || widget.isSpeaking) {
        return WauVisualizerState.active;
      }
      return WauVisualizerState.listening;
    }
    return WauVisualizerState.active;
  }

  /// ⭐ **有效样本**:原生频谱有能量就用原生(桌面/web);
  ///   没有(Android)⇒ 用**服务器音量**合成一条像频谱的波形。
  List<double> _effectiveSamples() {
    if (_samples.any((v) => v > 0.02)) return _samples;
    if (widget.level <= 0.01) {
      return List.filled(widget.options.barCount, 0.0);
    }
    final t = (_controller.lastElapsedDuration?.inMicroseconds ?? 0) / 1e6;
    final n = widget.options.barCount;
    return List.generate(n, (i) {
      // 一个"驻波 + 起伏"的形状 ⇒ 看起来像频谱,且随音量长大
      final phase = t * 6.0 + i * 0.9;
      final shape = 0.35 + 0.65 * (0.5 + 0.5 * math.sin(phase));
      return (widget.level * shape).clamp(0.0, 1.0);
    });
  }

  List<_BarsViewItem> _buildItems(WauVisualizerState state) {
    final baseColor = _computeColor(context);
    final samples = _effectiveSamples();
    final centerIndex = (samples.length / 2).floor();
    switch (state) {
      case WauVisualizerState.thinking:
        final activeIndex = (_pulseAnimation.value * (samples.length - 1)).round();
        return List.generate(
          samples.length,
          (i) => _BarsViewItem(value: samples[i], color: _thinkingColor(i, activeIndex)),
        );
      case WauVisualizerState.listening:
        return List.generate(
          samples.length,
          (i) => _BarsViewItem(value: samples[i], color: _listeningColor(i, centerIndex)),
        );
      case WauVisualizerState.active:
        return List.generate(
          samples.length,
          (i) => _BarsViewItem(value: samples[i], color: baseColor),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    return AnimatedBuilder(
      animation: _pulseAnimation,
      builder: (ctx, _) {
        final state = _determineState();
        return _BarsView(
          options: widget.options,
          elements: _buildItems(state),
        );
      },
    );
  }
}

class _BarsViewItem {
  final double value;
  final Color color;

  _BarsViewItem({required this.value, required this.color});
}

/// 官方 `BarsView` 的移植版。
class _BarsView extends StatelessWidget {
  const _BarsView({required this.options, required this.elements});

  final WauVisualizerOptions options;
  final List<_BarsViewItem> elements;

  @override
  Widget build(BuildContext context) => LayoutBuilder(
    builder: (context, constraints) {
      final delta = (constraints.maxWidth / elements.length) - options.spacing;

      return Row(
        mainAxisSize: MainAxisSize.min,
        spacing: options.spacing,
        children: elements
            .map(
              (element) => Flexible(
                flex: 1,
                fit: FlexFit.tight,
                child: AnimatedContainer(
                  duration: Duration(milliseconds: options.durationInMilliseconds ~/ options.barCount),
                  decoration: BoxDecoration(
                    color: element.color,
                    borderRadius: BorderRadius.circular(options.cornerRadius),
                  ),
                  height: max(delta, (element.value * (constraints.maxHeight - delta)) + delta),
                ),
              ),
            )
            .toList(),
      );
    },
  );
}
