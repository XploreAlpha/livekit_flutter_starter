/// room_screen.dart —— 连上主机后的控制台(**按官方 agent-starter-flutter 版式**)。
///
/// ⭐ **手机 = 遥控器**:
///   · 麦克风 ⇒ 语音(主机那边在听)
///   · 拍照   ⇒ 发一张照片给主机
///   · 摄像头 ⇒ 给主机看实时画面(默认关)
///   · 文字   ⇒ 直接打字问主机(与语音**可切换**)
///
/// ⭐ **版式对齐官方 `agent-starter-flutter`**(2026-12-15):
///   · **两种模式可切换**(官方的 `AgentScreenState.visualizer` ⇄ `.transcription`):
///     - 语音模式:中间是官方的条形波 + 摄像头小窗(右下角)
///     - 文字模式:聊天气泡 + 输入条 + 摄像头小窗(右上角)
///     切换用 500ms `easeInOutSine` 的淡入淡出(官方同款)。
///   · 底部 = 官方的玻璃控制条(`FloatingGlassView` + SF Symbols):
///     麦克风(带本地音量条)/ 摄像头 / 拍照 / **语音⇄文字** / 挂断
///   · 控制条正上方 = 状态行(官方 `AgentStatusIndicator` 样式)
///   · 顶部 = 错误横幅(官方 `SessionErrorBanner` 样式)
///   · 主题 = 官方那套黑白高对比(`lib/wau/theme.dart`)
///
/// ⚠️ **前置页(扫码配对)不动** ⇒ 这套主题只套在本页。
library;

import 'dart:async';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_sficon/flutter_sficon.dart' as sf;
import 'package:image_picker/image_picker.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_visualizer.dart';
import 'color_palette.dart';
import 'floating_glass.dart';
import 'message_bar.dart';
import 'pair_screen.dart';
import 'session.dart';
import 'trace.dart';
import 'theme.dart';

/// 官方 `AgentScreenState` 的等价物。
enum WauAgentScreenState {
  /// 语音模式:中间是条形波。
  visualizer,

  /// 文字模式:聊天 + 输入条。
  transcription,
}

class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key, required this.session});

  final WauSession session;

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  final ImagePicker _picker = ImagePicker();
  final TextEditingController _msgCtrl = TextEditingController();
  final FocusNode _msgFocus = FocusNode();
  final ScrollController _scrollCtrl = ScrollController();

  bool _sending = false;

  /// 语音 ⇄ 文字。
  WauAgentScreenState _screenState = WauAgentScreenState.visualizer;

  /// ⭐ **因为切到文字模式而静音的麦克风** ⇒ 切回语音模式要恢复。
  bool _mutedByTextMode = false;

  /// ⭐ **上一次渲染时的消息条数** ⇒ 变了就滚到底(官方 ChatScrollView 的行为)。
  int _lastMsgCount = 0;

  /// 官方 `AgentLayoutSwitcher` 的动画参数。
  static const _animationDuration = Duration(milliseconds: 500);
  static const _animationCurve = Curves.easeInOutSine;

  WauSession get _s => widget.session;

  @override
  void initState() {
    super.initState();
    // 输入框内容变了 ⇒ 发送按钮的可用状态要跟着变
    _msgCtrl.addListener(_onTextChanged);
    // ⭐⭐ **进房就报一次界面模式**(2026-12-31 修)
    //   🚨 **原来的 bug**:手机上报的「界面模式」是**上次残留的值**
    //     ⇒ 上一轮停在文字模式 ⇒ 这一轮重进房间界面却是**语音模式**
    //     ⇒ 服务器以为在文字模式 ⇒ **不出声** ⇒ 用户以为坏了
    //   ⇒ 现在:一律按**当前界面**报(进房时界面 = 语音模式 ⇒ 报 voice)
    unawaited(_s.setUiMode('voice'));
  }

  void _onTextChanged() {
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    _msgCtrl.removeListener(_onTextChanged);
    _msgCtrl.dispose();
    _msgFocus.dispose();
    _scrollCtrl.dispose();
    super.dispose();
  }

  /// 有新消息 ⇒ 滚到底。
  void _scrollToBottomIfNeeded() {
    final count = _s.messages.length;
    if (count == _lastMsgCount) return;
    _lastMsgCount = count;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scrollCtrl.hasClients) return;
      _scrollCtrl.jumpTo(_scrollCtrl.position.maxScrollExtent);
    });
  }

  // ── 模式切换 ────────────────────────────────────────────────
  Future<void> _toggleMode() async {
    final toText = _screenState == WauAgentScreenState.visualizer;
    setState(() {
      _screenState = toText ? WauAgentScreenState.transcription : WauAgentScreenState.visualizer;
    });

    // ⭐⭐ **告诉服务器我在哪个模式**(2026-12-29)
    //   ⇒ 文字模式 ⇒ 服务器**不出声**(只推文字)
    //   ⇒ 也顺带解决「同一段话显示两遍」
    unawaited(_s.setUiMode(toText ? 'text' : 'voice'));

    if (toText) {
      // ⭐ **文字模式自动静音麦克风**
      //   (不然环境噪音会被 STT 当成一轮,插话回答)
      //   ⚠️ **2026-12-18 的教训**:用户以为还在语音模式 ⇒ 说了半天没反应
      //   ⇒ ① 打点标明是「文字模式关的」② 界面上**明说**麦克风是静音的
      if (_s.micOn) {
        _mutedByTextMode = true;
        // ⚠️ **明确关**(不是 toggleMic 的翻转)⇒ 见 session.setMic 的注释
        await _s.setMic(false, reason: 'by-text-mode');
      }
      _msgFocus.requestFocus();
    } else {
      // 切回语音模式 ⇒ 把麦克风还回去
      if (_mutedByTextMode) {
        _mutedByTextMode = false;
        // ⭐⭐ **明确开**(不是翻转!)⇒ 2026-12-31 修
        //   🚨 旧逻辑用 toggleMic(翻转)⇒ 「文字里手动开过麦」时切回来会把麦**关掉**
        //      ⇒ 用户切回语音模式却说不出话 ⇒ 以为坏了
        await _s.setMic(true, reason: 'by-voice-mode');
      }
      _msgFocus.unfocus();
    }
  }

  Future<void> _sendMessage() async {
    final text = _msgCtrl.text.trim();
    if (text.isEmpty) return;
    _msgCtrl.clear();
    try {
      await _s.sendText(text);
    } catch (e) {
      if (!mounted) return;
      _toast('发送失败:$e');
    }
  }

  /// ⭐ **拍照 → 发给主机**。
  Future<void> _takePhoto() async {
    if (_sending) return;
    setState(() => _sending = true);
    try {
      final xfile = await _picker.pickImage(
        source: ImageSource.camera,
        // ⚠️ 压到 1280 宽 ⇒ 语音通道同量级,别把主机带宽打满
        maxWidth: 1280,
        imageQuality: 80,
      );
      if (xfile == null) return; // 用户取消了
      final bytes = await File(xfile.path).readAsBytes();
      await _s.sendPhoto(bytes);
      if (!mounted) return;
      _toast('照片已发给主机');
    } catch (e) {
      if (!mounted) return;
      _toast('拍照失败:$e');
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  /// ⭐ **音频能量自证**:第一次收到有能量的帧 ⇒ 往服务器报一声。
  bool _energyReported = false;

  /// 「完整结果」卡片是否展开。
  bool _answerExpanded = false;

  void _reportEnergy(double energy) {
    if (_energyReported) return;
    _energyReported = true;
    unawaited(trace(_s.pairBase, 'audio-energy', 'e=${energy.toStringAsFixed(3)}'));
  }

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final isDark = Theme.of(context).brightness == Brightness.dark;

    return Theme(
      data: buildLiveKitTheme(isLight: !isDark),
      // ⭐⭐ **拦系统返回键**(2026-12-29 修)
      //
      // 🚨 **原来**:RoomScreen 是 PairScreen 用 `pushReplacement` 换进来的
      //   ⇒ 导航栈里**下面没有页面**
      //   ⇒ 系统返回键把 App **直接退掉**,而 LiveKit 连接**留在后台**
      //   ⇒ 用户以为退出了,其实手机还在往主机传音频(隐私!)
      // ⇒ 现在:返回 = **断开房间 + 回配对页**(和橙色挂断键一个效果)
      child: PopScope(
        canPop: false,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          unawaited(_onSystemBack());
        },
        child: AnimatedBuilder(
          animation: _s,
          builder: (context, _) {
            _scrollToBottomIfNeeded();
            return Scaffold(
              backgroundColor: Theme.of(context).scaffoldBackgroundColor,
              body: Stack(
                children: [
                  Positioned.fill(child: _body(context)),
                  Positioned(left: 0, right: 0, top: 0, child: _errorBanner(context)),
                  Positioned(left: 0, right: 0, bottom: 0, child: _bottom(context)),
                ],
              ),
            );
          },
        ),
      ),
    );
  }

  /// ⭐⭐ **系统返回键** = 断开房间 + 回配对页(2026-12-29 修)
  ///
  /// ⇒ 和橙色「结束并返回」键一个效果,只是不用去够那个角
  Future<void> _onSystemBack() async {
    await _s.disconnect();
    if (!mounted) return;
    unawaited(
      Navigator.of(context).pushReplacement(
        MaterialPageRoute(
          builder: (_) => PairScreen(session: _s, autoConnect: false),
        ),
      ),
    );
  }

  // ── 主体:语音模式 + 文字模式(官方 AgentLayoutSwitcher 的等价物)──
  Widget _body(BuildContext context) {
    final isText = _screenState == WauAgentScreenState.transcription;

    return Stack(
      children: [
        // ── 语音模式 ──
        Positioned.fill(
          child: IgnorePointer(
            ignoring: isText,
            child: AnimatedOpacity(
              key: const ValueKey('wau-voice-pane'),
              opacity: isText ? 0.0 : 1.0,
              duration: _animationDuration,
              curve: _animationCurve,
              child: _voiceView(context),
            ),
          ),
        ),

        // ── 文字模式 ──
        Positioned.fill(
          child: IgnorePointer(
            ignoring: !isText,
            child: AnimatedOpacity(
              key: const ValueKey('wau-text-pane'),
              opacity: isText ? 1.0 : 0.0,
              duration: _animationDuration,
              curve: _animationCurve,
              child: _textView(context),
            ),
          ),
        ),

        // ── 摄像头小窗(官方:语音模式在右下 / 文字模式在右上)──
        if (_s.camOn) _cameraCell(context, isText),
      ],
    );
  }

  /// 语音模式:中间是官方的条形波。
  Widget _voiceView(BuildContext context) {
    final theme = Theme.of(context);
    return Center(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          _agentWave(theme, height: 140),
          const SizedBox(height: 14),
          // ⭐⭐ **麦克风状态提示**(2026-12-29)
          //   ⚠️ **要短**:之前两行长文案啰嗦、也不美观(用户实机反馈)
          //   ⇒ 只留**一行 + 一个图标**,与文字模式的提示同款样式(视觉统一)
          Row(
            mainAxisAlignment: MainAxisAlignment.center,
            children: [
              Icon(
                _s.micOn ? Icons.mic : Icons.mic_off,
                size: 13,
                color: _s.micOn ? theme.colorScheme.primary : theme.colorScheme.outline,
              ),
              const SizedBox(width: 5),
              Flexible(
                child: Text(
                  _s.micOn ? '正在聆听' : '点麦克风图标开始说话',
                  style: theme.textTheme.bodySmall?.copyWith(
                    color: _s.micOn ? theme.colorScheme.primary : theme.colorScheme.outline,
                  ),
                  overflow: TextOverflow.ellipsis,
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          // ⭐⭐ **完整结果卡片**(呈现通道):耳朵听口播,这里能翻出全文
          _answerCard(context),
        ],
      ),
    );
  }

  /// 文字模式:聊天气泡 + 输入条(官方 ChatScrollView + MessageBar 的等价物)。
  Widget _textView(BuildContext context) {
    return LayoutBuilder(
      builder: (context, constraints) {
        // ⭐ **官方同款留白**:摄像头小窗在右上角 ⇒ 聊天区从它下面开始;
        //   底部要给控制条(状态行 + 玻璃条)让出 120(官方是 110)。
        final cellHeight = constraints.maxHeight * 0.2;
        final topPad = _s.camOn
            ? cellHeight + MediaQuery.of(context).viewPadding.top + 8
            : MediaQuery.of(context).viewPadding.top + 48;

        return Padding(
          padding: EdgeInsets.fromLTRB(16, topPad, 16, 120),
          child: Column(
            children: [
              Expanded(child: _messageList(context)),
              const SizedBox(height: 8),
              MessageBar(
                controller: _msgCtrl,
                focusNode: _msgFocus,
                isSendEnabled: _msgCtrl.text.trim().isNotEmpty,
                onSendTap: _sendMessage,
              ),
            ],
          ),
        );
      },
    );
  }

  Widget _messageList(BuildContext context) {
    final theme = Theme.of(context);
    final messages = _s.messages;

    if (messages.isEmpty) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Icon(Icons.graphic_eq, size: 32, color: theme.colorScheme.primary.withValues(alpha: 0.7)),
            const SizedBox(height: 12),
            Text(
              '主机正在聆听',
              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600),
              textAlign: TextAlign.center,
            ),
            const SizedBox(height: 6),
            Text(
              '打字问主机,它会像平时一样回答。',
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
              textAlign: TextAlign.center,
            ),
          ],
        ),
      );
    }

    // ⭐⭐ **两类内容按时间混排**(2026-12-17):
    //   · 对话句(框架的转写通道)⇒ 浅色小气泡
    //   · 完整结果(我们自己的 data message)⇒ 正文卡
    // ⭐⭐ **三类消息,各走各的通道**(2026-12-31)
    //  ① 「你说的话」⇒ 服务端 `wau-user` 通道 ⇒ **用户样式**(右/深)
    //  ② 框架转写流 ⇒ agent 的话 ⇒ agent 样式(左/浅)
    //     ⚠️ **已由 ① 渲染过的要跳过** ⇒ 否则同一段话出现两遍
    //  ③ 「完整结果」⇒ 服务端 `wau-answer` 通道
    final items = <_ChatItem>[
      for (final u in _s.userSpeechs)
        _ChatItem.at(u.at, userSpeech: u),
      for (final m in messages)
        if (!_s.userSpeechTexts.contains(WauSession.normText(m.content.text)))
          _ChatItem.at(m.timestamp, dialogue: m, isUser: _isMine(m)),
      // ⭐⭐ **跳过 dup 的完整结果**(2026-12-29)
      //   对话场景:这段话**已经**由框架的转写通道渲染成气泡了
      //   ⇒ 再渲染一遍「完整结果」⇒ **同一段话出现两遍**
      //   ⇒ dup=true 的(服务端标的)在**文字模式**下不重复渲染
      //   ⚠️ 语音模式**不受影响**(那里看不到气泡列表,卡片是唯一的文字)
      for (final a in _s.answers)
        _ChatItem.at(a.at, answer: a),
    ]..sort((a, b) => a.at.compareTo(b.at));

    return ListView.builder(
      controller: _scrollCtrl,
      padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 8),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final it = items[index];
        return Padding(
          padding: const EdgeInsets.only(bottom: 12),
          // ⭐⭐ **dup 的答案 ⇒ 普通气泡**(2026-12-29)
        //   ⇒ 文字模式下服务器**不发 Chunk** ⇒ 这条是**唯一**来源
        //   ⇒ 渲染成「完整结果」卡片会多一个「完整结果」标题 ⇒ 不好看
        //   ⇒ 而执行场景(dup=false)的卡片是**更长的全文** ⇒ 仍然保留
        child: it.userSpeech != null
            ? _UserBubble(text: it.userSpeech!.text)
            : it.dialogue != null
            ? _MessageBubble(message: it.dialogue!, isUser: it.isUser)
            : (it.answer!.dup
                ? _PlainBubble(text: it.answer!.text)
                : _AnswerBubble(answer: it.answer!)),
        );
      },
    );
  }

  /// ⭐⭐ **这条消息是不是「我」说的**(2026-12-31)
  ///
  /// 🚨 **为什么不能只看 content 类型**:
  ///   · 手动打字 ⇒ 走 `TextMessageSender` 的本地回显 ⇒ content 是 `UserInput` ✔
  ///   · **说话**(语音转写)和 **agent 回答**都走 `TranscriptionStreamReceiver`
  ///     ⇒ content 类型一样 ⇒ **分不出来**
  /// ⇒ 所以:**看发送者** —— 本地 participant = 我;远端(接线员) = 它
  bool _isMine(lk.ReceivedMessage m) {
    final c = m.content;
    if (c is lk.UserInput || c is lk.UserTranscript) return true;
    // ⭐⭐ **按文本命中判定**(2026-12-31)
    //   ⇒ 服务端专门发了一条 `wau-user` 说「你刚说了什么」
    //   ⇒ 框架转写流里命中这条 ⇒ 就是**你说的话** ⇒ 渲染成用户样式(右/深)
    //   ⇒ 没命中 ⇒ 是 agent 的话 ⇒ agent 样式(左/浅)
    final n = WauSession.normText(m.content.text);
    if (n.isNotEmpty && _s.userSpeechTexts.contains(n)) return true;
    return false;
  }

  /// 摄像头小窗(官方 `buildCameraView`:圆角 15 的本地画面 + 角落的切换按钮)。
  Widget _cameraCell(BuildContext context, bool isText) {
    final theme = Theme.of(context);
    final track = _s.localVideoTrack;

    return LayoutBuilder(
      builder: (context, constraints) {
        // 官方:小窗宽 = 30% · 高 = 20%
        final w = constraints.maxWidth * 0.3;
        final h = constraints.maxHeight * 0.2;
        final top = isText ? MediaQuery.of(context).viewPadding.top + 56 : null;
        final bottom = isText ? null : 110.0 + MediaQuery.of(context).viewPadding.bottom;

        return Positioned(
          right: 10,
          top: top,
          bottom: bottom,
          width: w,
          height: h,
          child: ClipRRect(
            borderRadius: BorderRadius.circular(15),
            child: Stack(
              fit: StackFit.expand,
              children: [
                if (track != null)
                  lk.VideoTrackRenderer(
                    track,
                    fit: lk.VideoViewFit.cover,
                    mirrorMode: lk.VideoViewMirrorMode.mirror,
                  )
                else
                  ColoredBox(color: theme.cardColor),
                Positioned(
                  right: 6,
                  bottom: 6,
                  child: _circleIconButton(
                    icon: sf.SFIcons.sf_video_slash_fill,
                    onTap: () => _s.toggleCamera(),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    );
  }

  Widget _circleIconButton({required IconData icon, required VoidCallback onTap}) {
    return Material(
      color: Colors.black.withValues(alpha: 0.45),
      shape: const CircleBorder(),
      clipBehavior: Clip.antiAlias,
      child: InkWell(
        onTap: onTap,
        child: Padding(
          padding: const EdgeInsets.all(6),
          child: sf.SFIcon(icon, color: Colors.white, fontSize: 16),
        ),
      ),
    );
  }

  /// ⭐⭐ **完整结果卡片**(2026-12-17 呈现通道)
  ///
  /// ⭐ **为什么是卡片不是气泡**:语音模式下官方版式没有聊天区
  ///   ⇒ 手机是遥控器、**HUD 才是主屏** ⇒ 手机上给一个可展开的入口就够。
  Widget _answerCard(BuildContext context) {
    final theme = Theme.of(context);
    final answers = _s.answers;
    if (answers.isEmpty) return const SizedBox.shrink();
    final latest = answers.first;
    final flat = latest.text.replaceAll('\n', ' ');

    return Container(
      constraints: const BoxConstraints(maxWidth: 420),
      padding: const EdgeInsets.all(12),
      decoration: BoxDecoration(
        color: theme.colorScheme.surfaceContainerHighest.withValues(alpha: 0.6),
        borderRadius: BorderRadius.circular(12),
        border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.25)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          Row(
            children: [
              const Icon(Icons.article_outlined, size: 16),
              const SizedBox(width: 6),
              Text(
                '完整结果${latest.agent.isEmpty ? "" : " · ${latest.agent}"}',
                style: theme.textTheme.labelMedium,
              ),
              const Spacer(),
              if (answers.length > 1) Text('共 ${answers.length} 条', style: theme.textTheme.bodySmall),
            ],
          ),
          const SizedBox(height: 6),
          // ⭐ 展开/收起:默认收起(全文主要在 HUD 上看)
          if (_answerExpanded)
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 220),
              child: SingleChildScrollView(
                child: Text(latest.text, style: theme.textTheme.bodySmall),
              ),
            )
          else
            Text(
              flat.length > 60 ? '${flat.substring(0, 60)}…' : flat,
              style: theme.textTheme.bodySmall,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
            ),
          const SizedBox(height: 4),
          TextButton(
            onPressed: () => setState(() => _answerExpanded = !_answerExpanded),
            style: TextButton.styleFrom(
              padding: EdgeInsets.zero,
              minimumSize: const Size(0, 28),
              tapTargetSize: MaterialTapTargetSize.shrinkWrap,
            ),
            child: Text(_answerExpanded ? '收起' : '展开全文'),
          ),
        ],
      ),
    );
  }

  /// ⭐ **官方同款条形波**:显示**主机(AI)发回来的声音**。
  Widget _agentWave(ThemeData theme, {required double height}) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 50),
      alignment: Alignment.center,
      child: SizedBox(
        height: height,
        child: WauAudioVisualizer(
          audioTrack: _s.remoteAudioTrack,
          participant: _s.remoteParticipant,
          options: WauVisualizerOptions(
            barCount: 5,
            spacing: 5,
            color: theme.colorScheme.primary,
          ),
          // ⭐ **自证打点**:手机上真有声音流进来时才报一次
          onEnergy: _reportEnergy,
          // ⭐⭐⭐ **服务器侧音量兜底**(Android 上原生 visualizer 起不来)
          level: _s.remoteAudioLevel,
          isSpeaking: _s.remoteAudioLevel > 0.02,
        ),
      ),
    );
  }

  // ── 底部:状态 + 玻璃控制条(官方样式)──────────────────────
  Widget _bottom(BuildContext context) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _statusLine(context),
            // ⭐ **文字模式的明确提示**(2026-12-18):麦克风是静音的 ⇒ 别白说
            //    (theme 从 context 取 ⇒ 这个方法没有 theme 变量)
            if (_screenState == WauAgentScreenState.transcription && !_s.micOn)
              Padding(
                padding: const EdgeInsets.only(bottom: 8),
                child: Row(
                  mainAxisAlignment: MainAxisAlignment.center,
                  children: [
                    Icon(Icons.mic_off, size: 13, color: Theme.of(context).colorScheme.outline),
                    const SizedBox(width: 5),
                    Flexible(
                      child: Text(
                        '文字模式 · 麦克风已静音(要说话请先点麦克风图标)',
                        style: Theme.of(
                          context,
                        ).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
                        overflow: TextOverflow.ellipsis,
                      ),
                    ),
                  ],
                ),
              ),
            const SizedBox(height: 8),
            FloatingGlassView(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                child: Row(
                  spacing: 5,
                  children: [
                    Expanded(child: _micButton(context)),
                    Expanded(child: _camButton(context)),
                    Expanded(child: _photoButton(context)),
                    Expanded(child: _modeButton(context)),
                    Expanded(child: _hangupButton(context)),
                  ],
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }

  /// 官方 `AgentStatusIndicator` 的样式:小图标 + 一行字。
  Widget _statusLine(BuildContext context) {
    final theme = Theme.of(context);
    final (icon, label, color) = switch (_s.state) {
      WauSessionState.connected => (Icons.mic, '主机已连接', Colors.green),
      WauSessionState.reconnecting => (Icons.sync, '重连中…', Colors.orange),
      WauSessionState.failed => (Icons.error_outline, '与主机的连接断了', theme.colorScheme.error),
      // ⭐⭐ 「已结束」而不是「未连接」(2026-12-29)
      //   ⇒ 这个状态只出现在**从房间断开之后**(首页是配对页,不显示这行)
      //   ⇒ 「未连接」会让人以为是故障 ⇒ 其实是**你刚按了挂断**
      WauSessionState.idle => (Icons.check_circle_outline, '已结束', theme.colorScheme.outline),
    };

    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 6),
        Flexible(
          child: Text(
            label,
            style: TextStyle(color: color, fontWeight: FontWeight.w500),
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (_s.roomName.isNotEmpty) ...[
          const SizedBox(width: 8),
          Flexible(
            child: Text(
              _s.roomName,
              overflow: TextOverflow.ellipsis,
              style: Theme.of(context).textTheme.bodySmall?.copyWith(color: Theme.of(context).colorScheme.outline),
            ),
          ),
        ],
      ],
    );
  }

  /// 顶部错误横幅(官方 `SessionErrorBanner` 的样式)。
  Widget _errorBanner(BuildContext context) {
    final message = _s.lastError;
    if (message.isEmpty) return const SizedBox.shrink();
    final palette = Theme.of(context).brightness == Brightness.dark ? LKColorPaletteDark() : LKColorPaletteLight();

    return SafeArea(
      minimum: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
      child: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Material(
            elevation: 4,
            borderRadius: BorderRadius.circular(12),
            color: palette.bgSerious,
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, color: Colors.white),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Text(message, style: const TextStyle(color: Colors.white)),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  /// 麦克风(官方在图标右边塞了一个**本地**音量条)。
  ///
  /// ⭐⭐ **它就是「通话开关」**(2026-12-29):点一下开麦(维斯开始听)、再点一下关麦
  ///   ⇒ tooltip 说明清楚 ⇒ 别再和橙色的「结束并返回」混淆
  Widget _micButton(BuildContext context) {
    return Tooltip(
      message: _s.micOn ? '结束对话(维斯停止听)' : '开始说话(维斯开始听)',
      child: FloatingGlassButton(
        sfIcon: _s.micOn ? sf.SFIcons.sf_microphone_fill : sf.SFIcons.sf_microphone_slash_fill,
        subWidget: _s.micOn
            ? SizedBox(
                width: 15,
                height: 15,
                child: WauAudioVisualizer(
                  audioTrack: _s.localAudioTrack,
                  participant: _s.room?.localParticipant,
                  options: const WauVisualizerOptions(barCount: 5, spacing: 1),
                  // ⭐ 本地音量也用服务器侧的值(Android 上一致)
                  level: _s.localAudioLevel,
                  isSpeaking: _s.localAudioLevel > 0.02,
                ),
              )
            : null,
        onTap: () {
          // ⭐ 用户手动接管了麦 ⇒ 不再受「文字模式静音」标记影响
          if (_mutedByTextMode) _mutedByTextMode = false;
          unawaited(_s.toggleMic());
        },
      ),
    );
  }

  /// 摄像头(给主机看实时画面)。
  Widget _camButton(BuildContext context) {
    return FloatingGlassButton(
      sfIcon: _s.camOn ? sf.SFIcons.sf_video_fill : sf.SFIcons.sf_video_slash_fill,
      isActive: _s.camOn,
      onTap: () => _s.toggleCamera(),
    );
  }

  /// 拍照(发一张照片给主机)。
  Widget _photoButton(BuildContext context) {
    return FloatingGlassButton(
      sfIcon: sf.SFIcons.sf_camera_circle_fill,
      onTap: _sending ? null : () => _takePhoto(),
    );
  }

  /// ⭐ **语音 ⇄ 文字切换**(官方那个 `ellipsis.message` 按钮的位置)。
  Widget _modeButton(BuildContext context) {
    final isText = _screenState == WauAgentScreenState.transcription;
    return FloatingGlassButton(
      sfIcon: isText ? sf.SFIcons.sf_microphone_fill : sf.SFIcons.sf_keyboard_fill,
      isActive: isText,
      onTap: _toggleMode,
    );
  }

  /// 结束并返回(**彻底断开房间**)。
  ///
  /// ⭐⭐ **2026-12-29 改:红色 + tooltip**(用户反馈「长得像通话键,点了就断开」)
  ///   · 原来用**官方琥珀色** + 电话图标 ⇒ 看着像「通话」⇒ 误以为点一下就开始语音
  ///   · 现在改成**红色**(手机上红色 = 挂断/结束,通用约定)+ tooltip 说明
  ///   · ⚠️ **日常的「通话/挂断」是麦克风键**(点一下开麦/再点关麦)
  Widget _hangupButton(BuildContext context) {
    return Tooltip(
      message: '结束并返回配对页',
      child: FloatingGlassButton(
        sfIcon: sf.SFIcons.sf_phone_down_fill,
        // ⭐ **红色 = 挂断**(手机通用约定)⇒ 不再像「通话键」
        iconColor: const Color(0xFFE5484D),
        onTap: () async {
          await _s.disconnect();
          if (!mounted) return;
          // ⭐⭐ **必须 pushReplacement 回配对页**(2026-12-29 修)
          //   🚨 **原来**用 `popUntil((r) => r.isFirst)`:
          //     RoomScreen 是 PairScreen 用 `pushReplacement` 换进来的
          //     ⇒ 栈里**只有 RoomScreen 自己** ⇒ 它自己就是 isFirst
          //     ⇒ **什么都不弹** ⇒ 用户卡在房间里(显示"已结束"却回不去)
          // ⇒ 现在:直接换成一个新的配对页 ⇒ 能重新扫码/连接
          unawaited(
            Navigator.of(context).pushReplacement(
              MaterialPageRoute(
                builder: (_) => PairScreen(session: _s, autoConnect: false),
              ),
            ),
          );
        },
      ),
    );
  }
}

/// 官方 `_MessageBubble` 的移植版。
class _MessageBubble extends StatelessWidget {
  const _MessageBubble({required this.message, required this.isUser});

  final lk.ReceivedMessage message;

  /// ⭐⭐ **这条是不是「我」说的**(2026-12-31 修)
  ///
  /// 🚨 **原来的 bug**:靠 `content is UserInput/UserTranscript` 判断
  ///   ⇒ **手动打字**走 `TextMessageSender` 的本地回显 ⇒ content 是 UserInput ⇒ 判对了
  ///   ⇒ 但**说话**(语音转写)和 **agent 回答**都走 `TranscriptionStreamReceiver`
  ///   ⇒ content 类型一样 ⇒ **分不出来** ⇒ 用户说的话被渲染成 **agent 样式**
  ///   ⇒ 屏幕上「我说的话」和「它回的话」长得一模一样 ⇒ **分不清谁在说话**
  /// ⇒ 现在:由调用方按**发送者**判断(本地 participant = 我)
  final bool isUser;

  @override
  Widget build(BuildContext context) {
    final text = message.content.text.trim();
    if (text.isEmpty) {
      return const SizedBox.shrink();
    }

    final isUser = this.isUser;
    final colorScheme = Theme.of(context).colorScheme;
    final background = isUser ? colorScheme.primary : colorScheme.surfaceContainerHighest;
    final foreground = isUser ? colorScheme.onPrimary : colorScheme.onSurfaceVariant;

    return Align(
      alignment: isUser ? Alignment.centerRight : Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.75),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: background,
            borderRadius: BorderRadius.only(
              topLeft: const Radius.circular(18),
              topRight: const Radius.circular(18),
              bottomLeft: Radius.circular(isUser ? 18 : 4),
              bottomRight: Radius.circular(isUser ? 4 : 18),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
            child: Text(text, style: Theme.of(context).textTheme.bodyMedium?.copyWith(color: foreground)),
          ),
        ),
      ),
    );
  }
}

/// ⭐⭐ **聊天列表里的一项**(2026-12-17 呈现通道)
///
/// ⇒ 两种内容**按时间混排**:
///   · [dialogue] 对话句(框架的转写通道)⇒ 浅色小气泡
///   · [answer] 完整结果(我们自己的 data message)⇒ 正文卡
class _ChatItem {
  _ChatItem.at(this.at, {this.dialogue, this.answer, this.userSpeech, this.isUser = false});

  final DateTime at;
  final lk.ReceivedMessage? dialogue;
  final WauAnswer? answer;

  /// ⭐⭐ 「你说的话」(服务端 wau-user 通道)⇒ 渲染成用户气泡
  final WauUserSpeech? userSpeech;

  /// ⭐ 这条对话是不是「我」说的(看发送者,见 _MessageBubble 的注释)
  final bool isUser;
}

/// ⭐⭐ **用户气泡**(2026-12-31):「你说的话」⇒ 右对齐深色
///
/// ⭐ **为什么单独一个**:手机聊天列表里,「**你说的话**」和「**它回的话**」
///   长得一模一样 ⇒ 分不清谁在说话(用户实测反馈)。
///   ⇒ 「你说的话」走服务端 `wau-user` 通道 ⇒ 这里渲染成**用户样式**
///   ⇒ 和手动输入的样式**完全一致**(右对齐 + 主色)
class _UserBubble extends StatelessWidget {
  const _UserBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Align(
      alignment: Alignment.centerRight,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.9),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.primary,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomRight: Radius.circular(4),
              bottomLeft: Radius.circular(18),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(color: cs.onPrimary),
            ),
          ),
        ),
      ),
    );
  }
}

/// ⭐⭐ **普通气泡**(2026-12-29):只显示文字,没有「完整结果」标题。
///
/// ⭐ **用在哪儿**:文字模式下,对话答案由**呈现通道**(`wau-answer`)单独送到
///   (服务端在文字模式**不发 ChatChunk** ⇒ 不会有第二个气泡 ⇒ 不会重复)
///   ⇒ 这里就渲染成普通气泡,和语音模式下 agent 说话的样子一致。
class _PlainBubble extends StatelessWidget {
  const _PlainBubble({required this.text});

  final String text;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final cs = theme.colorScheme;
    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.9),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: cs.surfaceContainerHighest,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomRight: Radius.circular(18),
              bottomLeft: Radius.circular(4),
            ),
          ),
          child: Padding(
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Text(
              text,
              style: theme.textTheme.bodyMedium?.copyWith(color: cs.onSurfaceVariant),
            ),
          ),
        ),
      ),
    );
  }
}

/// ⭐ **完整结果气泡**(手机上可展开的正文卡)。
class _AnswerBubble extends StatefulWidget {
  const _AnswerBubble({required this.answer});

  final WauAnswer answer;

  @override
  State<_AnswerBubble> createState() => _AnswerBubbleState();
}

class _AnswerBubbleState extends State<_AnswerBubble> {
  bool _open = false;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final text = widget.answer.text;

    return Align(
      alignment: Alignment.centerLeft,
      child: ConstrainedBox(
        constraints: BoxConstraints(maxWidth: MediaQuery.of(context).size.width * 0.9),
        child: DecoratedBox(
          decoration: BoxDecoration(
            color: theme.colorScheme.surfaceContainerHighest,
            borderRadius: const BorderRadius.only(
              topLeft: Radius.circular(18),
              topRight: Radius.circular(18),
              bottomRight: Radius.circular(18),
              bottomLeft: Radius.circular(4),
            ),
            border: Border.all(color: theme.colorScheme.outline.withValues(alpha: 0.25)),
          ),
          child: Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 8),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    Icon(Icons.article_outlined, size: 14, color: theme.colorScheme.outline),
                    const SizedBox(width: 6),
                    Text(
                      widget.answer.agent.isEmpty ? '完整结果' : '完整结果 · ${widget.answer.agent}',
                      style: theme.textTheme.labelSmall?.copyWith(color: theme.colorScheme.outline),
                    ),
                  ],
                ),
                const SizedBox(height: 6),
                if (_open)
                  ConstrainedBox(
                    constraints: const BoxConstraints(maxHeight: 260),
                    child: SingleChildScrollView(child: Text(text)),
                  )
                else
                  Text(text, maxLines: 3, overflow: TextOverflow.ellipsis),
                Align(
                  alignment: Alignment.centerRight,
                  child: TextButton(
                    onPressed: () => setState(() => _open = !_open),
                    style: TextButton.styleFrom(
                      padding: EdgeInsets.zero,
                      minimumSize: const Size(0, 28),
                      tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                    ),
                    child: Text(_open ? '收起' : '展开全文'),
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }
}
