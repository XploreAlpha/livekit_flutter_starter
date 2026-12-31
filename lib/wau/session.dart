/// session.dart —— 手机在 LiveKit 房间里的会话。
///
/// ⭐ **手机在 WAU 体系里的角色**:
///   主机上有个「接线员」(wau-voice-agent)——
///   它收语音 → 调 WAU 内核派活 → 回答案 + 开 A2UI 窗口。
///   手机只是**遥控器**:送语音、送照片、看状态。
///
/// 🚨 **零长期凭据**:每次进房都现换一张**短期** join token(1 小时)。
///
/// ⚠️ **API 版本**(实测):`livekit_client 2.15` 用的是**新事件 API**
///   —— `room.events.listen(...)` / `room.events.on<T>(...)`
///   —— 不是老版的 `room.on(RoomEvent.xxx, cb)`。
library;

import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'pairing.dart';
import 'trace.dart';

/// 会话状态。
enum WauSessionState {
  /// 没连。
  idle,

  /// 连着。
  connected,

  /// 掉线了,在重连。
  reconnecting,

  /// 彻底断了(需要重新配对)。
  failed,
}

/// 一次会话。
class WauSession extends ChangeNotifier {
  /// ⭐ 拍照走 data message 的 topic。
  static const String photoTopic = 'wau-photo';

  /// ⭐⭐ **界面模式通道**(2026-12-29):语音 / 文字
  ///
  /// ⇒ 切换时告诉服务器 ⇒ **文字模式不出声**
  /// (切文字模式通常就是「旁边有人/不方便出声」⇒ 它再念一遍就白切了)
  /// ⇒ 服务器默认 voice(宁可出声也别哑)
  static const String modeTopic = 'wau-mode';

  /// ⭐⭐ **用户语音通道**(2026-12-31):服务端单独发「你说的话」
  static const String userSpeechTopic = 'wau-user';

  /// ⚠️ **懒建**:只有真的进房时才建 `lk.Room`
  ///   (Room 会拉起 livekit_ffi 的原生库 ⇒ 单元测试里建不出来
  ///    ⇒ UI 测试不连房也能跑)
  lk.Room? _room;

  /// 事件监听的取消函数(断开时收掉)。
  final List<lk.CancelListenFunc> _cancels = [];

  WauSessionState _state = WauSessionState.idle;
  String _lastError = '';

  /// ⭐⭐ **麦克风默认关**(2026-12-29 改:原来是 true)
  ///
  /// 🚨 **为什么改**(用户明确要求「常开不适合平时使用」):
  ///   · 麦克风常开 ⇒ 一直录音、**一直烧 ASR 额度**(阿里按音频时长计费,静音也计)
  ///   · 麦克风常开 ⇒ 背景噪音/旁人说话也可能触发一轮
  ///   · 麦克风常开 ⇒ 隐私上「一直在听」
  ///
  /// ⇒ 改成 **「按需开会话」**:
  ///   · 进房 **默认关麦**(安静、0 额度、麦克风图标不亮)
  ///   · 点麦克风按钮 ⇒ 进连续会话(可追问,麦一直开着)
  ///   · 空闲 30 秒没人声 ⇒ 自动关麦(=退出会话,见 [_armIdleTimer])
  bool _micOn = false;
  bool _camOn = false;
  String _roomName = '';
  String _identity = '';

  /// 远端参与者(主机那边的接线员)。
  final List<lk.RemoteParticipant> remotes = [];

  // ── 文字对话(官方同款)────────────────────────────────────────
  //
  // ⭐ **消息通道和官方一模一样**,只是没用 `livekit_components`:
  //   · 发:`TextMessageSender` → topic `lk.chat`
  //     ⇒ **Python 框架默认就收这个 topic**(`RoomOptions.text_input` 默认开)
  //       ⇒ 默认回调 `sess.interrupt() + sess.generate_reply(user_input=text)`
  //       ⇒ 文字会照样走 WAU 决策链 + TTS 播报(实测源码:
  //         livekit/agents/voice/room_io/types.py:55)
  //   · 收:`TranscriptionStreamReceiver` → topic `lk.transcription`
  //     ⇒ 主机(AI)的回答 + 你说话的转写,都会变成消息。
  final List<lk.ReceivedMessage> messages = [];

  /// ⭐⭐ **完整结果**(2026-12-17 呈现通道)
  ///
  /// ⚠️ **为什么单独一份**:框架的转写通道(`lk.transcription`)现在只承载
  ///   **口播句**(对话)⇒ 完整结果走**我们自己的 data message**
  ///   (topic `wau-answer`)⇒ ⇒ 耳朵听对话、眼睛看全文,两条通道不打架。
  final List<WauAnswer> answers = [];

  /// 手机侧接收完整结果的 topic(与接线员 present.py 保持一致)。
  static const String answerTopic = 'wau-answer';

  /// ⭐⭐⭐ **"我在说话"广播的 topic**(2026-12-18)
  ///
  /// 🚨 **为什么不用别的数据源**:
  ///   ① 原生 `createVisualizer` ⇒ Android 上 `MissingPluginException`(无原生实现)
  ///   ② 服务器说话人音量 ⇒ 协议 2 下服务器**不发** `SpeakersChanged`(实测 0 次)
  /// ⇒ 只能由**接线员自己广播**(它最清楚自己在不在合成音频)
  static const String voiceTopic = 'wau-voice';

  lk.TextMessageSender? _textSender;
  lk.TranscriptionStreamReceiver? _transcriptionReceiver;
  StreamSubscription<lk.ReceivedMessage>? _msgSubUser;
  StreamSubscription<lk.ReceivedMessage>? _msgSubAgent;

  /// 打点用的配对服务基址。
  String _traceBase() => _pairBase;

  /// 配对服务基址(诊断打点用)。
  String get pairBase => _pairBase;

  /// 发一条文字给主机(官方 `session.sendText` 的等价物)。
  Future<void> sendText(String text) async {
    final t = text.trim();
    if (t.isEmpty) return;
    final sender = _textSender;
    if (sender == null) {
      throw StateError('还没进房,发不出去');
    }
    await sender.sendText(t);
  }

  void _startChat() {
    _stopChat();
    final sender = lk.TextMessageSender(room: _room!);
    final receiver = lk.TranscriptionStreamReceiver(room: _room!);
    _textSender = sender;
    _transcriptionReceiver = receiver;
    // 发送端自带"本地回显"(用户消息立刻出现在气泡里)
    _msgSubUser = sender.messages().listen(_onMessage);
    _msgSubAgent = receiver.messages().listen(_onMessage);
  }

  void _stopChat() {
    unawaited(_msgSubUser?.cancel());
    unawaited(_msgSubAgent?.cancel());
    _msgSubUser = null;
    _msgSubAgent = null;
    unawaited(_transcriptionReceiver?.dispose());
    _transcriptionReceiver = null;
    _textSender = null;
    messages.clear();
    // ⭐⭐ **一轮会话的内容要一起清**(2026-12-31)
    //   🚨 **为什么**:原来只清了 `messages`,**`answers`/`userSpeechs` 留着**
    //   ⇒ 断线重进后,上一轮的 agent 回答**混在新消息里**
    //   ⇒ 看起来像「你说的话」⇒ 用户分不清谁说的(这正是要修的那个问题)
    // ⇒ ⇒ 一断线就清空 ⇒ 每次进房都是干净的一轮
    answers.clear();
    userSpeechs.clear();
    userSpeechTexts.clear();
  }

  /// 收到一条消息(用户输入 / 用户转写 / 主机回答)。
  void _onMessage(lk.ReceivedMessage m) {
    // ⭐ **诊断日志**(2026-12-31):打印 content 的真实类型
    //   ⇒ 「谁说的话渲染成了谁」这类问题,光看画面猜不出来 ⇒ 打出类型才有真相
    debugPrint(
      '[wau] msg type=${m.content.runtimeType} text="${m.content.text.replaceAll('\n', ' ')}"',
    );
    if (mergeWauMessage(messages, m)) {
      notifyListeners();
    }
  }

  /// 打点用的配对服务基址(进房时带进来 ⇒ 空时打点会被静默丢弃)。
  String _pairBase = '';

  /// ⭐⭐⭐ **服务器侧音量**(0..1):主机(远端)/本地各一份。
  ///
  /// 🚨 **为什么不用原生 visualizer**(2026-12-16 实测):
  ///   `livekit_client 2.15` 在 Android 上的引擎是 **livekit_ffi**
  ///   ⇒ 远端音轨**不是** flutter_webrtc 的 track
  ///   ⇒ `Native.startVisualizer` 报 **"track not found"**
  ///   ⇒ 条形波永远收不到样本 ⇒ **动画不动**。
  ///
  /// ⇒ 改用**音量驱动**(0..1),来源按优先级:
  ///   ① ⭐ **接线员广播**(topic `wau-voice`)⇒ **一定通**(实测服务器在协议 2
  ///      下**不发** `SpeakersChanged`,原生可视化在 Android 上也没实现)
  ///   ② 服务器算好的说话人音量(`Participant.audioLevel`)⇒ 万一哪天协议支持了
  ///   ⇒ 不依赖任何原生插件 ⇒ Android/iOS/桌面一致。
  // ignore: prefer_final_fields —— 在事件回调里会重新赋值
  double _remoteLevel = 0;
  // ignore: prefer_final_fields —— 在事件回调里会重新赋值
  double _localLevel = 0;

  /// 主机(远端)当前的音量(0..1)⇒ 条形波用它。
  double get remoteAudioLevel => _remoteLevel;

  /// 本地(麦克风)当前的音量(0..1)⇒ 麦克风按钮旁的小条用它。
  double get localAudioLevel => _localLevel;

  /// 在说话人列表里找远端/本地参与者。
  lk.Participant? _speakersParticipant(
    List<lk.Participant> speakers, {
    bool local = false,
  }) {
    for (final p in speakers) {
      if (local) {
        if (p.identity == _room?.localParticipant?.identity) return p;
      } else {
        if (p.identity == remoteParticipant?.identity) return p;
      }
    }
    return null;
  }

  WauSessionState get state => _state;
  String get lastError => _lastError;
  bool get micOn => _micOn;
  bool get camOn => _camOn;
  String get roomName => _roomName;
  String get identity => _identity;
  lk.Room? get room => _room;

  /// 本地视频轨(摄像头开了才有)。
  lk.LocalVideoTrack? get localVideoTrack {
    for (final pub
        in _room?.localParticipant?.videoTrackPublications ?? const <lk.LocalTrackPublication<lk.LocalVideoTrack>>[]) {
      final t = pub.track;
      if (t != null) return t;
    }
    return null;
  }

  /// 本地音频轨(麦克风开着就有)⇒ 官方控制条里麦克风按钮旁的小音量条。
  lk.LocalAudioTrack? get localAudioTrack {
    for (final pub
        in _room?.localParticipant?.audioTrackPublications ?? const <lk.LocalTrackPublication<lk.LocalAudioTrack>>[]) {
      final t = pub.track;
      if (t != null) return t;
    }
    return null;
  }

  /// 远端参与者(主机那边的接线员)。
  lk.RemoteParticipant? get remoteParticipant => remotes.isEmpty ? null : remotes.first;

  /// 远端音频轨(主机发回来的声音)⇒ 中间那排动画显示的就是它。
  lk.AudioTrack? get remoteAudioTrack {
    final p = remoteParticipant;
    if (p == null) return null;
    for (final pub in p.trackPublications.values) {
      if (pub.kind != lk.TrackType.AUDIO) continue;
      final t = pub.track;
      if (t != null) return t as lk.AudioTrack;
    }
    return null;
  }

  /// 连上。
  ///
  /// [token] 是刚换到的短期 token。
  Future<void> connect(PairToken token, {String pairBase = ''}) async {
    _pairBase = pairBase;
    _lastError = '';
    _setState(WauSessionState.idle);
    final room = lk.Room();
    _room = room;
    _listen();

    try {
      // ⭐ 自建 SFU 用 ws://;LiveKit Cloud 用 wss:// ⇒ 用主机给的原值
      await room.connect(token.url, token.token);
      _roomName = room.name ?? '';
      _identity = token.identity;

      // ⭐⭐ **麦克风默认关**(2026-12-29,「按需开会话」)
      //   ⇒ 这里**不发布**麦克风音轨(等价 setMicrophoneEnabled(false))
      //   ⇒ 用户点麦克风按钮才开始听;空闲 30 秒自动关(见 _armIdleTimer)
      //   ⚠️ 之前是**默认开**(语音遥控器)⇒ 平时一直录音 + 一直烧 ASR 额度
      await room.localParticipant?.setCameraEnabled(false);
      _micOn = false;
      _camOn = false;

      // ⭐⭐ **打点:进房时麦克风就是关的**(2026-12-29)
      //   🚨 **为什么**:以前「麦克风被关了」能靠 `stage=mic-off` 定位
      //     (2026-12-18 教训:用户以为还在语音模式 ⇒ 说了半天没反应)
      //   ⇒ 现在默认关 ⇒ **若不打点**,下次「怎么不答我了」就分不清
      //     「从没开过」还是「开了又被关」⇒ 明确打一发 by-default
      unawaited(trace(_traceBase(), 'mic-off', 'by-default'));

      // ⭐⭐ **换连接 ⇒ 模式要重发**(2026-12-31)
      //   ⇒ 新连接里服务器不知道我在文字模式 ⇒ 会照常念
      _modePublished = false;

      // ⭐ **文字通道**(topic lk.chat / lk.transcription)跟着房间一起开
      _startChat();

      // 🚨🚨🚨 **先把「已经在房间里的人」灌进来**(2026-12-16 真机踩到)
      //
      // ⚠️ **接线员是常驻参与者**:它可能**比手机早进房**几小时
      //    ⇒ 手机进房时它**不会**再触发 `ParticipantConnectedEvent`
      //    ⇒ 只靠事件的话 `remotes` 永远是空的
      //    ⇒ 后果:**中间那条形波拿不到主机音轨**(不动) + 状态判断失灵
      // ⇒ 进房后立刻从 `room.remoteParticipants` 把存量参与者补上。
      remotes
        ..clear()
        ..addAll(room.remoteParticipants.values);
      debugPrint('[wau] 进房后补齐远端参与者:${remotes.map((p) => p.identity).join(",")}');

      _setState(WauSessionState.connected);
    } catch (e) {
      _lastError = '进房失败:$e';
      _setState(WauSessionState.failed);
      rethrow;
    }
  }

  /// 断开。
  Future<void> disconnect() async {
    for (final cancel in _cancels) {
      await cancel();
    }
    _cancels.clear();
    // ⭐ 收掉空闲计时器(2026-12-29)⇒ 别在断开后还去 toggleMic
    _idleTimer?.cancel();
    _idleTimer = null;
    _stopChat();
    try {
      await _room?.disconnect();
    } catch (_) {
      // 已经在断了 ⇒ 无所谓
    }
    remotes.clear();
    _modePublished = false;
    // ⭐⭐ **麦克风状态要复位**(2026-12-29 修)
    //   🚨 **原来**:disconnect 之后 `_micOn` 还是 true
    //     ⇒ 房间页的麦克风图标**还显示开着**(其实早就断开了)
    //     ⇒ 用户看着「麦克风开着」却什么都听不见 ⇒ 以为坏了
    // ⇒ 断开 ⇒ 麦一定是关的
    _micOn = false;
    _setState(WauSessionState.idle);
  }

  /// 麦克风开关。
  ///
  /// [reason] ⭐ **谁关的**(2026-12-18 加):
  ///   · `by-user` —— 用户点的按钮
  ///   · `by-text-mode` —— **切到文字模式时自动静音**(见 room_screen)
  ///   ⇒ 之前两者都记成 `by-user` ⇒ 日志里分不清 ⇒ 曾经误判过一次
  ///     ("说了半天没回复" 其实是**麦克风被文字模式自动关了**)
  Future<void> toggleMic({String reason = 'by-user'}) async {
    final want = !_micOn;
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(want);
      _micOn = want;
      // ⭐ **打点**:服务器侧能看到 mic muted ⇒ 手机端自证"是谁关的"
      unawaited(trace(_traceBase(), want ? 'mic-on' : 'mic-off', reason));
      // ⭐⭐ **空闲自动关麦**(2026-12-29)
      if (want) {
        _armIdleTimer();
      } else {
        _idleTimer?.cancel();
        _idleTimer = null;
      }
    } catch (e) {
      _lastError = '麦克风切换失败:$e';
    }
    notifyListeners();
  }

  // ── 空闲自动关麦(2026-12-29)────────────────────────────────
  //
  // ⭐⭐ **为什么**:
  //   「按需开会话」⇒ 用户点麦克风才开始听 ⇒ 说完不该一直开着
  //   ⇒ 空闲自动关 ⇒ 回到"平时"状态(安静、不烧额度、隐私上不一直在听)
  //
  // ⭐ **判据**:`_localLevel`(服务器算好的**本地**说话人音量,0..1)
  //   ⇒ 有人声就重置计时;连续 [_idleMicTimeout] 秒没人声 ⇒ 自动关麦
  //
  // ⚠️ **只关不误开**:`toggleMic` 是**翻转**语义
  //   ⇒ 麦克风已经关着时**绝不能再触发**它(会把关的翻成开的!)
  //   ⇒ 回调里必须判 `_micOn`

  /// 空闲多久自动关麦(秒级)。
  ///
  /// ⚠️ **调大** ⇒ 更不容易打断长思考/追问后的思考时间
  /// ⚠️ **调小** ⇒ 更省额度、更早回到"平时"
  static const Duration _idleMicTimeout = Duration(seconds: 30);

  /// 人声音量高过这个值 ⇒ 算"有人在说话"(⇒ 重置空闲计时)。
  static const double _voiceActivityLevel = 0.05;

  Timer? _idleTimer;

  /// (重)起「空闲自动关麦」计时器。
  void _armIdleTimer() {
    _idleTimer?.cancel();
    _idleTimer = Timer(_idleMicTimeout, () {
      // ⚠️ **必须判 `_micOn`**:已经关了再 toggle 会把它翻成开!
      if (!_micOn) return;
      unawaited(toggleMic(reason: 'by-idle'));
    });
  }

  /// 摄像头开关(给主机看实时画面)。
  Future<void> toggleCamera() async {
    final want = !_camOn;
    try {
      await _room?.localParticipant?.setCameraEnabled(want);
      _camOn = want;
    } catch (e) {
      _lastError = '摄像头切换失败:$e';
    }
    notifyListeners();
  }

  /// ⭐ **拍照发给主机**。
  ///
  /// ⚠️ 走 **data message**(不是视频轨)⇒ 主机收到的是**一张确定的照片**,
  ///   而不是"实时画面里的一帧"⇒ 语义干净(用户按了快门)。
  Future<void> sendPhoto(Uint8List jpeg) async {
    if (_state != WauSessionState.connected) {
      throw StateError('没连上房间,发不出去');
    }
    final participant = _room?.localParticipant;
    if (participant == null) throw StateError('本地 participant 没了');
    await participant.publishData(
      jpeg,
      reliable: true,
      topic: photoTopic,
    );
  }

  /// ⭐⭐ **明确地把麦设成开/关**(2026-12-31)
  ///
  /// 🚨 **为什么不能用 toggleMic**:模式切换是「切到语音 ⇒ 麦**该开**」/「切到文字 ⇒ 麦**该关**」
  ///   ⇒ 用翻转语义就会出错:
  ///   「语音(麦开)→ 文字(麦关)→ 文字里手动开麦 → 切回语音」时
  ///   翻转会把麦**又关掉** ⇒ 切回语音模式却说不出话
  /// ⇒ 这里用**明确的目标状态**
  Future<void> setMic(bool on, {String reason = 'by-user'}) async {
    if (_micOn == on) return;
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(on);
      _micOn = on;
      unawaited(trace(_traceBase(), on ? 'mic-on' : 'mic-off', reason));
      if (on) {
        _armIdleTimer();
      } else {
        _idleTimer?.cancel();
        _idleTimer = null;
      }
    } catch (e) {
      _lastError = '麦克风切换失败:$e';
    }
    notifyListeners();
  }

  /// ⭐⭐ **告诉服务器我在哪个模式**(2026-12-29)
  ///
  /// ⇒ 文字模式 ⇒ 服务器**不发 TTS** ⇒ 只推文字、不念
  /// ⇒ 也顺带解决「同一段话显示两遍」(文字模式下只剩呈现通道一条)
  ///
  /// ⚠️ 发送失败**不影响使用**⇒ 服务器保持 voice(仍会念)⇒ 宁可念也别哑
  Future<void> setUiMode(String mode) async {
    final m = mode == 'text' ? 'text' : 'voice';
    final changed = m != _uiMode;
    _uiMode = m;
    // ⭐ **同一连接内,没变就不重复发**(省一次 data message)
    if (!changed && _modePublished) return;
    try {
      final participant = _room?.localParticipant;
      if (participant == null) return;
      await participant.publishData(
        utf8.encode(jsonEncode({'mode': _uiMode})),
        reliable: true,
        topic: modeTopic,
      );
      _modePublished = true;
    } catch (e) {
      debugPrint('[wau] 上报界面模式失败:$e');
    }
  }

  /// ⭐ 当前界面模式(text/voice)。
  String get uiMode => _uiMode;
  String _uiMode = 'voice';

  /// ⭐⭐ **用户这轮说过的话**(2026-12-31)
  ///
  /// 🚨 **为什么要有**:
  ///   手机聊天列表里,「**你说的话**」和「**它回的话**」长得一模一样
  ///   ⇒ **分不清谁在说话**(用户实测反馈)
  ///   ⇒ 而框架的转写流里**只有 agent 的话**(Python 侧只 publish `capture_text`)
  ///   ⇒ 用户的话从哪来、identity 是什么都不确定 ⇒ **不猜**
  ///   ⇒ 服务端单独发一条 `wau-user` 通道 ⇒ 这里记住 ⇒ 按**文本命中**判用户样式
  final Set<String> userSpeechTexts = <String>{};

  /// ⭐⭐ **「你说的话」列表**(2026-12-31)⇒ 直接渲染成**用户气泡**(右/深)
  ///
  /// 🚨 **为什么自己发一条通道**:
  ///   · 框架的转写流里**只有 agent 的话**(Python 侧只 publish `capture_text`)
  ///   · 用户的话从哪来、identity 是什么 ⇒ 探针验证过 ⇒ **不可靠**
  ///   ⇒ 服务端单独发 `wau-user` ⇒ 这里渲染 ⇒ **样式与顺序都归我们管**
  final List<WauUserSpeech> userSpeechs = <WauUserSpeech>[];

  /// ⭐ 归一化(去标点/空格)⇒ 文本命中判定用
  static String normText(String s) =>
      s.replaceAll(RegExp(r'[\s，,。.！!？?、~～…·]+'), '').trim();

  /// ⭐ 本次连接**有没有把模式告诉过服务器**(换连接要重发)。
  bool _modePublished = false;

  /// 订阅房间事件(⚠️ 2.15 的新 API)。
  void _listen() {
    for (final cancel in _cancels) {
      unawaited(cancel());
    }
    _cancels.clear();

    _cancels.add(
      _room!.events.on<lk.RoomConnectedEvent>((_) {
        _setState(WauSessionState.connected);
      }),
    );
    _cancels.add(
      _room!.events.on<lk.RoomReconnectingEvent>((_) {
        _setState(WauSessionState.reconnecting);
      }),
    );
    _cancels.add(
      _room!.events.on<lk.RoomResumingEvent>((_) {
        _setState(WauSessionState.reconnecting);
      }),
    );
    _cancels.add(
      _room!.events.on<lk.RoomReconnectedEvent>((_) {
        _setState(WauSessionState.connected);
      }),
    );
    _cancels.add(
      _room!.events.on<lk.RoomDisconnectedEvent>((e) {
        _lastError = '与主机的连接断了(${e.reason})';
        _setState(WauSessionState.failed);
      }),
    );
    // 🚨 **远端音轨是「订阅之后」才有的**
    //   ⇒ 只靠 `ParticipantConnectedEvent` 拿不到音轨对象
    //   ⇒ 必须在 `TrackSubscribedEvent` 时通知 UI 重建
    //   (条形波就是靠这个才接上主机的音频样本)
    // ⭐⭐⭐ **服务器侧音量**(2026-12-16):原生 visualizer 在 Android 上起不来
    //   (livekit_client 2.15 的 Android 引擎是 livekit_ffi ⇒ 没有 flutter_webrtc 的 track
    //    ⇒ `Native.startVisualizer` 报 "track not found" ⇒ 条形波永远没样本 ⇒ 动画不动)
    // ⇒ 改用**服务器算好的说话人音量**(`Participant.audioLevel`,0..1)
    //   ⇒ 与官方观感一致,且不依赖任何原生插件。
    _cancels.add(
      _room!.events.on<lk.ActiveSpeakersChangedEvent>((e) {
        // ⭐ 优先用接线员广播的值;没有才用服务器算的音量
        _remoteLevel = _remoteLevel > 0 ? _remoteLevel : (_speakersParticipant(e.speakers)?.audioLevel ?? 0);
        _localLevel = _speakersParticipant(e.speakers, local: true)?.audioLevel ?? 0;
        // ⭐⭐ **有人声 ⇒ 重置「空闲自动关麦」计时**(2026-12-29)
        //   ⇒ 说得越久越不会被打断;说完 30 秒没人声 ⇒ 自动关麦
        //
        // ⚠️ **两个信号都要重置**:
        //   ① 本地音量高 ⇒ **用户**正在说(长句子 ⇒ 事件会持续来 ⇒ 不会中途关麦)
        //   ② 远端音量高 ⇒ **维斯正在说** ⇒ 给用户留出完整的 30 秒来回答它的反问
        //      (否则「维斯问完 → 用户想 30 秒 → 麦已关」⇒ 用户的回答丢了)
        if (_micOn &&
            (_localLevel > _voiceActivityLevel || _remoteLevel > _voiceActivityLevel)) {
          _armIdleTimer();
        }
        notifyListeners();
      }),
    );

    // ⭐⭐ **呈现通道:收完整结果 + 收"我在说话"广播**(2026-12-17/18)
    _cancels.add(
      _room!.events.on<lk.DataReceivedEvent>((e) {
        if (e.topic == voiceTopic) {
          // ⭐ 接线员说"我在合成音频了" ⇒ 条形波立刻动
          try {
            final obj = jsonDecode(utf8.decode(e.data));
            if (obj is Map) {
              final lv = (obj['level'] as num?)?.toDouble() ?? 0;
              _remoteLevel = lv.clamp(0.0, 1.0);
              notifyListeners();
            }
          } catch (err) {
            debugPrint('[wau] 说话状态解析失败:$err');
          }
          return;
        }
        if (e.topic == userSpeechTopic) {
          try {
            final obj = jsonDecode(utf8.decode(e.data));
            final t = (obj is Map ? obj['text'] : null)?.toString() ?? '';
            if (t.trim().isNotEmpty) {
              userSpeechTexts.add(normText(t));
              userSpeechs.insert(0, WauUserSpeech(text: t.trim(), at: DateTime.now()));
              notifyListeners();
            }
          } catch (err) {
            debugPrint('[wau] 用户语音解析失败:$err');
          }
          return;
        }
        if (e.topic != answerTopic) return;
        try {
          final obj = jsonDecode(utf8.decode(e.data));
          final text = (obj is Map ? obj['text'] : null)?.toString() ?? '';
          if (text.trim().isEmpty) return;
          final agent = (obj is Map ? obj['agent'] : null)?.toString() ?? '';
          // ⭐ 解析 dup(2026-12-29)⇒ 文字模式下据此避免重复渲染
          final dup = (obj is Map ? obj['dup'] : null) == true;
          answers.insert(
            0,
            WauAnswer(
              text: text.trim(),
              agent: agent,
              at: DateTime.now(),
              dup: dup,
            ),
          );
          notifyListeners();
        } catch (err) {
          debugPrint('[wau] 完整结果解析失败:$err');
        }
      }),
    );

    _cancels.add(
      _room!.events.on<lk.TrackSubscribedEvent>((e) {
        if (e.track.kind == lk.TrackType.AUDIO) {
          // ⭐ **自证打点**(2026-12-16):服务器明明合成了音频,手机却没声音
          //   ⇒ 到底有没有**订阅到**主机的音轨?这里直接告诉服务器。
          unawaited(
            trace(
              _traceBase(),
              'audio-subscribed',
              'from=${e.participant.identity} sid=${e.track.sid}',
            ),
          );
          notifyListeners();
        }
      }),
    );
    _cancels.add(
      _room!.events.on<lk.TrackUnsubscribedEvent>((e) {
        if (e.track.kind == lk.TrackType.AUDIO) {
          notifyListeners();
        }
      }),
    );

    _cancels.add(
      _room!.events.on<lk.ParticipantConnectedEvent>((e) {
        final p = e.participant;
        if (!remotes.any((r) => r.identity == p.identity)) {
          remotes.add(p);
          notifyListeners();
        }
      }),
    );
    _cancels.add(
      _room!.events.on<lk.ParticipantDisconnectedEvent>((e) {
        final p = e.participant;
        remotes.removeWhere((r) => r.identity == p.identity);
        notifyListeners();
      }),
    );
  }

  void _setState(WauSessionState s) {
    if (_state == s) return;
    _state = s;
    notifyListeners();
  }
}

/// 消息的唯一键:「身份 + 段 id」。
///
/// ⭐ **为什么还要加身份**:转写的段 id(`lk.segment_id`)在**用户和主机之间会撞**
///   (两边都可能叫 "1")⇒ 只按 id 会把主机的话覆盖成用户的话。
String wauMessageKey(lk.ReceivedMessage m) {
  final content = m.content;
  final isUser = content is lk.UserInput || content is lk.UserTranscript;
  return '${isUser ? 'u' : 'a'}:${m.id}';
}

/// 把一条消息并进列表。
///
/// ⚠️ **转写是分片来的**(同一段会连发好几条,内容越来越长)
///   ⇒ 同键就**替换**(气泡长大),不是追加(不然会刷屏)。
///
/// 返回值:有没有真的并进去(空文本不算)。
bool mergeWauMessage(List<lk.ReceivedMessage> messages, lk.ReceivedMessage m) {
  if (m.content.text.trim().isEmpty) return false;
  final key = wauMessageKey(m);
  final idx = messages.indexWhere((x) => wauMessageKey(x) == key);
  if (idx >= 0) {
    messages[idx] = m;
  } else {
    messages.add(m);
  }
  return true;
}

/// ⭐⭐ **「你说的话」**(2026-12-31,服务端 `wau-user` 通道)
class WauUserSpeech {
  const WauUserSpeech({required this.text, required this.at});

  /// 你这轮说的话(转写结果)。
  final String text;

  /// 到达时间。
  final DateTime at;
}

/// ⭐ **一条完整结果**(2026-12-17 呈现通道)。
class WauAnswer {
  const WauAnswer({
    required this.text,
    this.agent = '',
    required this.at,
    this.dup = false,
  });

  /// 完整正文(已剔除内部段落)。
  final String text;

  /// 谁干的(执行方 agent 名)。
  final String agent;

  /// 到达时间。
  final DateTime at;

  /// ⭐⭐ **这段内容气泡里已经有了**(2026-12-29)
  ///
  /// ⇒ **对话场景**:同一段话走了两条通道
  ///   (呈现通道 `wau-answer` + 框架转写通道 `lk.transcription`)
  ///   ⇒ 手机上会**出现两遍** ⇒ 重复
  /// ⇒ 服务端标了 `dup=true` ⇒ **文字模式下不重复渲染**(气泡里已有)
  /// ⇒ **语音模式仍显示**(那是唯一能看到「它说了什么」的地方)
  /// ⇒ **执行场景**是 `dup=false`(卡片是更长的全文,气泡只有结论)⇒ 不是重复
  final bool dup;
}
