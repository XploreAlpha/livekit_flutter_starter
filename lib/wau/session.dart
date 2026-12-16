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

import 'package:flutter/foundation.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'pairing.dart';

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

  /// ⚠️ **懒建**:只有真的进房时才建 `lk.Room`
  ///   (Room 会拉起 livekit_ffi 的原生库 ⇒ 单元测试里建不出来
  ///    ⇒ UI 测试不连房也能跑)
  lk.Room? _room;

  /// 事件监听的取消函数(断开时收掉)。
  final List<lk.CancelListenFunc> _cancels = [];

  WauSessionState _state = WauSessionState.idle;
  String _lastError = '';
  bool _micOn = true;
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

  lk.TextMessageSender? _textSender;
  lk.TranscriptionStreamReceiver? _transcriptionReceiver;
  StreamSubscription<lk.ReceivedMessage>? _msgSubUser;
  StreamSubscription<lk.ReceivedMessage>? _msgSubAgent;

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
  }

  /// 收到一条消息(用户输入 / 用户转写 / 主机回答)。
  void _onMessage(lk.ReceivedMessage m) {
    if (mergeWauMessage(messages, m)) {
      notifyListeners();
    }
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
  Future<void> connect(PairToken token) async {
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

      // 🚨 **麦克风默认开**(这是语音遥控器)⇒ 摄像头默认关(省电 + 隐私)
      await room.localParticipant?.setMicrophoneEnabled(true);
      await room.localParticipant?.setCameraEnabled(false);
      _micOn = true;
      _camOn = false;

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
    _stopChat();
    try {
      await _room?.disconnect();
    } catch (_) {
      // 已经在断了 ⇒ 无所谓
    }
    remotes.clear();
    _setState(WauSessionState.idle);
  }

  /// 麦克风开关。
  Future<void> toggleMic() async {
    final want = !_micOn;
    try {
      await _room?.localParticipant?.setMicrophoneEnabled(want);
      _micOn = want;
    } catch (e) {
      _lastError = '麦克风切换失败:$e';
    }
    notifyListeners();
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
    _cancels.add(
      _room!.events.on<lk.TrackSubscribedEvent>((e) {
        if (e.track.kind == lk.TrackType.AUDIO) {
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
