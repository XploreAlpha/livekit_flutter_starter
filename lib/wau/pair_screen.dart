/// pair_screen.dart —— 扫码配对页。
///
/// ⭐ **业务方案 §2.4 第 2 条「开机扫码 10 秒零配置配对」**:
///   ① 手机扫主机屏幕上的二维码
///   ② [PairPayload.tryParse] 解析出主机地址
///   ③ 要配对码就敲一下(主机屏幕上也显示着)
///   ④ 换一张短期 join token ⇒ 进房间
///   ⑤ 记住这台主机 ⇒ **下次打开直接进房**
library;

import 'dart:async';

import 'package:flutter/material.dart';
import 'package:mobile_scanner/mobile_scanner.dart';

import 'pairing.dart';
import 'room_screen.dart';
import 'session.dart';
import 'store.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, required this.session});

  final WauSession session;

  @override
  State<PairScreen> createState() => _PairScreenState();
}

class _PairScreenState extends State<PairScreen> {
  final _controller = TextEditingController();
  final _codeController = TextEditingController();

  PairPayload? _payload;
  bool _busy = false;
  String _error = '';

  @override
  void initState() {
    super.initState();
    // ⭐ 读上次记住的 ⇒ 打开就能直接连(真·零配置)
    unawaited(_restore());
  }

  @override
  void dispose() {
    _controller.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final payload = await PairStore.loadPayload();
    if (payload == null) return;
    final code = await PairStore.loadCode();
    if (!mounted) return;
    setState(() {
      _payload = payload;
      _controller.text = payload.toJsonString();
      if (code != null) _codeController.text = code;
    });
    // 直接连 ⇒ 成功就进房间
    await _connect();
  }

  // ── 扫码 ────────────────────────────────────────────────────
  Future<void> _openScanner() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    final raw = await Navigator.of(context).push<String>(
      MaterialPageRoute(
        builder: (_) => const _ScannerPage(),
      ),
    );
    if (!mounted) return;
    setState(() => _busy = false);
    if (raw == null || raw.isEmpty) return;

    final payload = PairPayload.tryParse(raw);
    if (payload == null) {
      setState(() => _error = '这不是 WAU 主机的二维码');
      return;
    }
    final legacy = payload.legacyHint();
    if (legacy != null) {
      setState(() => _error = legacy);
      return;
    }
    final bad = payload.validate();
    if (bad != null) {
      setState(() => _error = bad);
      return;
    }
    setState(() {
      _payload = payload;
      _controller.text = payload.toJsonString();
      _error = '';
    });
    await _connect();
  }

  /// 手输模式:填**配对服务地址**,由**主机自己**报配对信息。
  ///
  /// 🚨 **2026-12-13 修的 bug**:
  ///   之前这里自己拼 payload,把 `host`(LiveKit 地址)也填成用户输入的
  ///   配对地址 ⇒ 两者都是 `http://host:9110`
  ///   ⇒ 进房时拿 `http://` 当 WebSocket 地址 ⇒ **必然连不上**。
  ///   ⇒ 正确做法:调 `/api/pair/info` 拿**主机自报**的(host=ws://…, pair=http://…)
  ///   —— 一份真源,以后主机改地址也不用改 App。
  Future<void> _useManual() async {
    final base = _controller.text.trim();
    if (base.isEmpty) {
      setState(() => _error = '填一下主机的配对地址');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });
    try {
      final payload = await PairClient.fetchInfo(base);
      if (!mounted) return;
      setState(() {
        _payload = payload;
        _controller.text = payload.toJsonString();
        _busy = false;
      });
    } on PairException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '连不上:$e';
        _busy = false;
      });
    }
  }

  // ── 换 token + 进房 ────────────────────────────────────────
  Future<void> _connect() async {
    final payload = _payload;
    if (payload == null) {
      setState(() => _error = '先扫二维码');
      return;
    }
    setState(() {
      _busy = true;
      _error = '';
    });

    try {
      final code = _codeController.text.trim();
      final token = await PairClient.exchange(
        payload,
        code: payload.codeRequired ? code : null,
      );
      // ⭐ 记住这台主机 + 配对码 ⇒ 下次打开直接进房
      await PairStore.save(payload, payload.codeRequired ? code : null);

      await widget.session.connect(token);
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => RoomScreen(session: widget.session)),
      );
    } on PairException catch (e) {
      if (!mounted) return;
      setState(() {
        _error = e.message;
        _busy = false;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _error = '连不上:$e';
        _busy = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final payload = _payload;

    return Scaffold(
      body: SafeArea(
        child: Center(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 480),
            child: ListView(
              padding: const EdgeInsets.all(24),
              children: [
                const SizedBox(height: 24),
                Icon(Icons.hub_outlined, size: 56, color: theme.colorScheme.primary),
                const SizedBox(height: 16),
                Text('WAU 主机', textAlign: TextAlign.center, style: theme.textTheme.headlineSmall),
                const SizedBox(height: 8),
                Text('扫主机屏幕上的二维码,10 秒连上', textAlign: TextAlign.center, style: theme.textTheme.bodyMedium),
                const SizedBox(height: 32),
                FilledButton.icon(
                  onPressed: _busy ? null : _openScanner,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('扫一扫'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(52),
                  ),
                ),
                const SizedBox(height: 12),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _useManual,
                  icon: const Icon(Icons.keyboard),
                  label: const Text('手输主机地址'),
                  style: OutlinedButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
                const SizedBox(height: 24),
                TextField(
                  controller: _controller,
                  maxLines: 3,
                  minLines: 1,
                  decoration: const InputDecoration(
                    labelText: '主机信息(扫出来的内容)',
                    border: OutlineInputBorder(),
                    helperText: '正常不用填 —— 扫码会自动填好',
                  ),
                ),
                if (payload?.codeRequired ?? false) ...[
                  const SizedBox(height: 12),
                  TextField(
                    controller: _codeController,
                    keyboardType: TextInputType.number,
                    decoration: const InputDecoration(
                      labelText: '配对码(主机屏幕上显示着)',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.pin_outlined),
                    ),
                  ),
                ],
                const SizedBox(height: 16),
                FilledButton(
                  onPressed: _busy ? null : _connect,
                  child: _busy
                      ? const SizedBox(
                          height: 20,
                          width: 20,
                          child: CircularProgressIndicator(strokeWidth: 2),
                        )
                      : const Text('连接'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(48),
                  ),
                ),
                if (_error.isNotEmpty) ...[
                  const SizedBox(height: 16),
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                      color: theme.colorScheme.errorContainer,
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: Row(
                      children: [
                        Icon(Icons.error_outline, color: theme.colorScheme.onErrorContainer),
                        const SizedBox(width: 8),
                        Expanded(
                          child: Text(_error, style: TextStyle(color: theme.colorScheme.onErrorContainer)),
                        ),
                      ],
                    ),
                  ),
                ],
                const SizedBox(height: 32),
              ],
            ),
          ),
        ),
      ),
    );
  }
}

/// 扫码页(全屏)。
class _ScannerPage extends StatefulWidget {
  const _ScannerPage();

  @override
  State<_ScannerPage> createState() => _ScannerPageState();
}

class _ScannerPageState extends State<_ScannerPage> {
  final MobileScannerController _scannerController = MobileScannerController();

  @override
  void dispose() {
    unawaited(_scannerController.dispose());
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          MobileScanner(
            controller: _scannerController,
            onDetect: (capture) {
              // ⭐ 扫到第一个有内容的码就返回
              for (final barcode in capture.barcodes) {
                final raw = barcode.rawValue;
                if (raw != null && raw.trim().isNotEmpty) {
                  Navigator.of(context).pop(raw);
                  return;
                }
              }
            },
          ),
          SafeArea(
            child: Column(
              children: [
                Row(
                  children: [
                    IconButton(
                      icon: const Icon(Icons.close, color: Colors.white),
                      onPressed: () => Navigator.of(context).pop(),
                    ),
                    const Expanded(
                      child: Text(
                        '对准主机屏幕上的二维码',
                        style: TextStyle(color: Colors.white),
                        textAlign: TextAlign.center,
                      ),
                    ),
                    const SizedBox(width: 48),
                  ],
                ),
                const Spacer(),
                IconButton(
                  icon: const Icon(Icons.flashlight_on, color: Colors.white),
                  onPressed: () => _scannerController.toggleTorch(),
                ),
                const SizedBox(height: 24),
              ],
            ),
          ),
        ],
      ),
    );
  }
}
