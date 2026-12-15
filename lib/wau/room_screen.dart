/// room_screen.dart —— 连上主机后的控制台。
///
/// ⭐ **手机 = 遥控器**:
///   · 麦克风 ⇒ 语音(主机那边在听)
///   · 拍照   ⇒ 发一张照片给主机
///   · 摄像头 ⇒ 给主机看实时画面(默认关)
///
/// ⭐ **UI 跟官方 `agent-starter-flutter` 对齐**(2026-12-15):
///   · 中间的动画 = 官方的**条形波**(`livekit_components` 的
///     `AudioVisualizerWidget`,本仓移植在 `audio_visualizer.dart`)
///     ⇒ 不再是那个在手机上渲染成黑方块的「光环」shader;
///   · 底部 = 官方的**玻璃条**(`FloatingGlassView` / `FloatingGlassButton`,
///     SF Symbols 图标);
///   · 状态提示 = 官方的 `AgentStatusIndicator` 样式(控制条正上方)。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_sficon/flutter_sficon.dart' as sf;
import 'package:image_picker/image_picker.dart';
import 'package:livekit_client/livekit_client.dart' as lk;

import 'audio_visualizer.dart';
import 'floating_glass.dart';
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
          body: Stack(
            children: [
              Positioned.fill(child: _body(theme)),
              Positioned(left: 0, right: 0, bottom: 0, child: _bottom(theme)),
            ],
          ),
        );
      },
    );
  }

  // ── 主区域 ────────────────────────────────────────────────
  Widget _body(ThemeData theme) {
    if (!_s.camOn) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _agentWave(theme, height: 140),
            const SizedBox(height: 16),
            Text('摄像头已关(语音是通的)', style: theme.textTheme.bodyMedium),
            const SizedBox(height: 4),
            Text('想给主机看画面就点下面的摄像头按钮', style: theme.textTheme.bodySmall),
          ],
        ),
      );
    }

    // 摄像头开着:本地画面预览 + 上面一个小号的波形。
    final track = _s.localVideoTrack;
    if (track == null) {
      return Center(
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _agentWave(theme, height: 140),
            const SizedBox(height: 16),
            const CircularProgressIndicator(),
          ],
        ),
      );
    }
    return Padding(
      padding: const EdgeInsets.fromLTRB(16, 16, 16, 0),
      child: Column(
        children: [
          _agentWave(theme, height: 88),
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

  /// ⭐ **官方同款条形波**:显示**主机(AI)发回来的声音**。
  ///
  /// · 官方 `agent_screen.dart` 的 `AgentTrackView` 在 agent 没有视频轨时
  ///   就是这么画的 ⇒ 我们的主机也没视频轨 ⇒ 一致。
  /// · 官方左右留 50 的边距、条数 5、间距 5。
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
        ),
      ),
    );
  }

  // ── 底部:状态 + 玻璃控制条(官方样式)────────────────────
  Widget _bottom(ThemeData theme) {
    return SafeArea(
      top: false,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(20, 0, 20, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            _statusLine(theme),
            const SizedBox(height: 8),
            FloatingGlassView(
              child: Padding(
                padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
                child: Row(
                  spacing: 5,
                  children: [
                    Expanded(child: _micButton(theme)),
                    Expanded(child: _camButton(theme)),
                    Expanded(child: _photoButton(theme)),
                    Expanded(child: _hangupButton(theme)),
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
  Widget _statusLine(ThemeData theme) {
    final (icon, label, color) = switch (_s.state) {
      WauSessionState.connected => (Icons.mic, '主机已连接', Colors.green),
      WauSessionState.reconnecting => (Icons.sync, '重连中…', Colors.orange),
      WauSessionState.failed => (Icons.error_outline, '与主机的连接断了', theme.colorScheme.error),
      WauSessionState.idle => (Icons.circle_outlined, '未连接', theme.colorScheme.outline),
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
              style: theme.textTheme.bodySmall?.copyWith(color: theme.colorScheme.outline),
            ),
          ),
        ],
      ],
    );
  }

  /// 麦克风(官方在图标右边塞了一个**本地**音量条)。
  Widget _micButton(ThemeData theme) {
    return FloatingGlassButton(
      sfIcon: _s.micOn ? sf.SFIcons.sf_microphone_fill : sf.SFIcons.sf_microphone_slash_fill,
      subWidget: _s.micOn
          ? SizedBox(
              width: 15,
              height: 15,
              child: WauAudioVisualizer(
                audioTrack: _s.localAudioTrack,
                participant: _s.room.localParticipant,
                options: const WauVisualizerOptions(barCount: 5, spacing: 1),
              ),
            )
          : null,
      onTap: () => _s.toggleMic(),
    );
  }

  /// 摄像头(给主机看实时画面)。
  Widget _camButton(ThemeData theme) {
    return FloatingGlassButton(
      sfIcon: _s.camOn ? sf.SFIcons.sf_video_fill : sf.SFIcons.sf_video_slash_fill,
      isActive: _s.camOn,
      onTap: () => _s.toggleCamera(),
    );
  }

  /// 拍照(发一张照片给主机)。
  Widget _photoButton(ThemeData theme) {
    return FloatingGlassButton(
      sfIcon: sf.SFIcons.sf_camera_circle_fill,
      onTap: _sending ? null : () => _takePhoto(),
    );
  }

  /// 挂断(官方那个红色电话按钮的位置)。
  Widget _hangupButton(ThemeData theme) {
    return FloatingGlassButton(
      sfIcon: sf.SFIcons.sf_phone_down_fill,
      // 官方用的 `LKColorPaletteLight().fgModerate`(#F7B752 琥珀色)
      iconColor: const Color(0xFFF7B752),
      onTap: () async {
        await _s.disconnect();
        if (!mounted) return;
        Navigator.of(context).popUntil((r) => r.isFirst);
      },
    );
  }
}
