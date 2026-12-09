/// room_screen.dart —— 连上主机后的控制台。
///
/// ⭐ **手机 = 遥控器**:
///   · 麦克风 ⇒ 语音(主机那边在听)
///   · 拍照   ⇒ 发一张照片给主机
///   · 摄像头 ⇒ 给主机看实时画面(默认关)
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:image_picker/image_picker.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'aura_visualizer.dart';
import 'session.dart';

class RoomScreen extends StatefulWidget {
  const RoomScreen({super.key, required this.session});

  final WauSession session;

  @override
  State<RoomScreen> createState() => _RoomScreenState();
}

class _RoomScreenState extends State<RoomScreen> {
  final ImagePicker _picker = ImagePicker();
  bool _sending = false;

  WauSession get _s => widget.session;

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

  void _toast(String msg) {
    ScaffoldMessenger.of(context)
      ..hideCurrentSnackBar()
      ..showSnackBar(SnackBar(content: Text(msg)));
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    return AnimatedBuilder(
      animation: _s,
      builder: (context, _) {
        return Scaffold(
          backgroundColor: theme.colorScheme.surface,
          appBar: AppBar(
            title: const Text('WAU 主机'),
            actions: [
              IconButton(
                tooltip: '断开',
                icon: const Icon(Icons.logout),
                onPressed: () async {
                  await _s.disconnect();
                  if (context.mounted) {
                    Navigator.of(context).popUntil((r) => r.isFirst);
                  }
                },
              ),
            ],
          ),
          body: Column(
            children: [
              _statusBar(theme),
              Expanded(child: _preview(theme)),
              _controlBar(theme),
            ],
          ),
        );
      },
    );
  }

  Widget _statusBar(ThemeData theme) {
    final label = switch (_s.state) {
      WauSessionState.idle => '未连接',
      WauSessionState.connected => '已连接',
      WauSessionState.reconnecting => '重连中…',
      WauSessionState.failed => '已断开',
    };
    final color = switch (_s.state) {
      WauSessionState.connected => Colors.green,
      WauSessionState.reconnecting => Colors.orange,
      WauSessionState.failed => theme.colorScheme.error,
      WauSessionState.idle => theme.colorScheme.outline,
    };

    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 10),
      color: theme.colorScheme.surfaceContainerHighest,
      child: Row(
        children: [
          Icon(Icons.circle, size: 12, color: color),
          const SizedBox(width: 8),
          Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
          const Spacer(),
          if (_s.roomName.isNotEmpty)
            Flexible(
              child: Text(
                _s.roomName,
                overflow: TextOverflow.ellipsis,
                style: theme.textTheme.bodySmall,
              ),
            ),
        ],
      ),
    );
  }

  Widget _preview(ThemeData theme) {
    // ⭐⭐ **官方光环**(LiveKit 官网那个流体极光环)
    //   · 显示的是**主机(AI)发回来的声音** ⇒ 手机是遥控器,不是渲染端
    //   · 摄像头关着的时候也能看到(那正是最常见的状态)
    //   ⚠️ 远端音轨要等主机真的出声才有 ⇒ 拿不到就画静止的呼吸环
    final remoteTrack = findRemoteAudioTrack(_s.room);

    if (!_s.camOn) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            // ⭐ 光环
            AuraVisualizer(
              track: remoteTrack,
              size: 200,
              active: _s.state == WauSessionState.connected,
            ),
            const SizedBox(height: 16),
            Text('摄像头已关(语音是通的)', style: theme.textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text('想给主机看画面就点下面的摄像头按钮', style: theme.textTheme.bodySmall),
          ],
        ),
      );
    }
    // ⭐ 本地画面预览
    //   ⚠️ 2.15 里渲染组件叫 `VideoTrackRenderer`(老版的 `VideoView` 已没了)
    final track = _s.localVideoTrack;
    if (track == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            AuraVisualizer(
              track: remoteTrack,
              size: 200,
              active: _s.state == WauSessionState.connected,
            ),
            const SizedBox(height: 16),
            const CircularProgressIndicator(),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.all(16),
      child: Column(
        children: [
          // ⭐ 光环(小一点,给摄像头画面让位)
          AuraVisualizer(
            track: remoteTrack,
            size: 132,
            active: _s.state == WauSessionState.connected,
          ),
          const SizedBox(height: 12),
          Expanded(
            child: ClipRRect(
              borderRadius: BorderRadius.circular(16),
              child: lk.VideoTrackRenderer(
                track,
                fit: lk.VideoViewFit.cover,
                // ⚠️ 前置摄像头要镜像(不然自拍是反的)
                mirrorMode: lk.VideoViewMirrorMode.mirror,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _controlBar(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.spaceEvenly,
          children: [
            _circleButton(
              icon: _s.micOn ? Icons.mic : Icons.mic_off,
              label: _s.micOn ? '麦克风开' : '麦克风关',
              active: _s.micOn,
              onTap: _s.toggleMic,
            ),
            _circleButton(
              icon: _s.camOn ? Icons.videocam : Icons.videocam_off,
              label: _s.camOn ? '摄像头开' : '摄像头关',
              active: _s.camOn,
              onTap: _s.toggleCamera,
            ),
            _circleButton(
              icon: Icons.photo_camera_outlined,
              label: '拍照',
              active: true,
              busy: _sending,
              onTap: _takePhoto,
            ),
          ],
        ),
      ),
    );
  }

  Widget _circleButton({
    required IconData icon,
    required String label,
    required bool active,
    required Future<void> Function() onTap,
    bool busy = false,
  }) {
    final theme = Theme.of(context);
    return Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        InkWell(
          onTap: busy ? null : () => onTap(),
          customBorder: const CircleBorder(),
          child: Container(
            width: 60,
            height: 60,
            decoration: BoxDecoration(
              shape: BoxShape.circle,
              color: active ? theme.colorScheme.primaryContainer : theme.colorScheme.surfaceContainerHighest,
            ),
            child: busy
                ? const Padding(
                    padding: EdgeInsets.all(20),
                    child: CircularProgressIndicator(strokeWidth: 2),
                  )
                : Icon(icon, size: 26),
          ),
        ),
        const SizedBox(height: 6),
        Text(label, style: theme.textTheme.bodySmall),
      ],
    );
  }
}
