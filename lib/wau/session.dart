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

  final lk.Room _room = lk.Room();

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

  WauSessionState get state => _state;
  String get lastError => _lastError;
  bool get micOn => _micOn;
  bool get camOn => _camOn;
  String get roomName => _roomName;
  String get identity => _identity;
  lk.Room get room => _room;

  /// 本地视频轨(摄像头开了才有)。
  lk.LocalVideoTrack? get localVideoTrack {
    for (final pub
        in _room.localParticipant?.videoTrackPublications ?? const <lk.LocalTrackPublication<lk.LocalVideoTrack>>[]) {
      final t = pub.track;
      if (t != null) return t;
    }
    return null;
  }

  /// 本地音频轨(麦克风开着就有)⇒ 官方控制条里麦克风按钮旁的小音量条。
  lk.LocalAudioTrack? get localAudioTrack {
    for (final pub
        in _room.localParticipant?.audioTrackPublications ?? const <lk.LocalTrackPublication<lk.LocalAudioTrack>>[]) {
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
    _listen();

    try {
      // ⭐ 自建 SFU 用 ws://;LiveKit Cloud 用 wss:// ⇒ 用主机给的原值
      await _room.connect(token.url, token.token);
      _roomName = _room.name ?? '';
      _identity = token.identity;

      // 🚨 **麦克风默认开**(这是语音遥控器)⇒ 摄像头默认关(省电 + 隐私)
      await _room.localParticipant?.setMicrophoneEnabled(true);
      await _room.localParticipant?.setCameraEnabled(false);
      _micOn = true;
      _camOn = false;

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
    try {
      await _room.disconnect();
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
      await _room.localParticipant?.setMicrophoneEnabled(want);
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
      await _room.localParticipant?.setCameraEnabled(want);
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
    final participant = _room.localParticipant;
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
      _room.events.on<lk.RoomConnectedEvent>((_) {
        _setState(WauSessionState.connected);
      }),
    );
    _cancels.add(
      _room.events.on<lk.RoomReconnectingEvent>((_) {
        _setState(WauSessionState.reconnecting);
      }),
    );
    _cancels.add(
      _room.events.on<lk.RoomResumingEvent>((_) {
        _setState(WauSessionState.reconnecting);
      }),
    );
    _cancels.add(
      _room.events.on<lk.RoomReconnectedEvent>((_) {
        _setState(WauSessionState.connected);
      }),
    );
    _cancels.add(
      _room.events.on<lk.RoomDisconnectedEvent>((e) {
        _lastError = '与主机的连接断了(${e.reason})';
        _setState(WauSessionState.failed);
      }),
    );
    _cancels.add(
      _room.events.on<lk.ParticipantConnectedEvent>((e) {
        final p = e.participant;
        if (!remotes.any((r) => r.identity == p.identity)) {
          remotes.add(p);
          notifyListeners();
        }
      }),
    );
    _cancels.add(
      _room.events.on<lk.ParticipantDisconnectedEvent>((e) {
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
