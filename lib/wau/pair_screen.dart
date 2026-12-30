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
import 'trace.dart';
import 'room_screen.dart';
import 'session.dart';
import 'store.dart';

class PairScreen extends StatefulWidget {
  const PairScreen({super.key, required this.session, this.autoConnect = true});

  final WauSession session;

  /// ⭐⭐ **进页面要不要自动连上**(2026-12-29)
  ///
  /// · `true`(**默认**)⇒ **冷启动**路径:打开 app 就直接连上(真·零配置)
  /// · `false` ⇒ **从房间页「结束」回来**:不自动连 ⇒
  ///   停在配对页让用户自己决定(扫码 / 点「连接」)
  ///
  /// 🚨 **为什么要有这个开关**:
  ///   「结束并返回」后若还自动连 ⇒ 用户刚点结束就又进房间了 ⇒ 违背意图
  final bool autoConnect;

  @override
  State<PairScreen> createState() => _PairScreenState();
}

/// ⭐ 打点用的配对服务基址(全局;进页面时刷新一次)。
String _pairBaseGlobal = '';

class _PairScreenState extends State<PairScreen> {
  final _controller = TextEditingController();
  final _codeController = TextEditingController();

  PairPayload? _payload;
  bool _busy = false;
  String _error = '';

  /// ⭐ **心跳打点**(2026-12-18):每 3 秒报一次 ⇒ 用来区分
  /// 「**进程死了**」(心跳断)vs「**活着但画面黑**」(心跳继续)。
  Timer? _hb;

  @override
  void initState() {
    super.initState();
    _hb = Timer.periodic(const Duration(seconds: 3), (_) {
      unawaited(trace(_pairBaseGlobal, 'hb'));
    });
    // ⭐ 读上次记住的 ⇒ 打开就能直接连(真·零配置)
    unawaited(_restore());
  }

  @override
  void dispose() {
    _hb?.cancel();
    _controller.dispose();
    _codeController.dispose();
    super.dispose();
  }

  Future<void> _restore() async {
    final payload = await PairStore.loadPayload();
    if (payload == null) return;
    final code = await PairStore.loadCode();
    if (!mounted) return;
    setTracePairBase(payload.pairBase);
    setState(() {
      _payload = payload;
      _controller.text = payload.toJsonString();
      if (code != null) _codeController.text = code;
    });
    // ⭐⭐ **「结束并返回」回来的 ⇒ 不要自动连**(2026-12-29)
    //   ⇒ 停在配对页,用户点「连接」或扫码 ⇒ **一步恢复**,且不会"刚结束就连上"
    if (!widget.autoConnect) return;
    // 直接连 ⇒ 成功就进房间
    await _connect();
  }

  // ── 扫码 ────────────────────────────────────────────────────
  Future<void> _openScanner() async {
    setState(() {
      _busy = true;
      _error = '';
    });
    // ⭐ 打点基址:优先当前 payload ⇒ 否则用**上次记住的**(首次扫码时 payload 还是 null)
    final base = _payload?.pairBase ?? (await PairStore.loadPayload())?.pairBase ?? '';
    _pairBaseGlobal = base;
    _ScannerPageState.setPairBase(base);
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
    // ⭐ **记下 pair base**(崩溃捕获要往哪报)
    setTracePairBase(payload.pairBase);
    await trace(payload.pairBase, 'scanned', 'sn=${payload.sn}');
    // ⚠️⚠️ **有配对码时不能自动连**(2026-12-13 实测踩到):
    //   主机要求配对码(`code_required=1`)⇒ 扫码那一刻用户**还没输码**
    //   ⇒ 自动连必然 403「配对码不对」⇒ 用户以为坏了
    //   (实测服务器日志:POST /api/pair/token → 403 两次)
    //
    //   ⇒ 有码 ⇒ **等用户输完码自己点「连接」**;
    //   ⇒ 无码 ⇒ 自动连(一步到位)。
    if (payload.codeRequired) {
      // ⭐ **逐步打点**(2026-12-16):之前只知道「扫完就黑」,
      //   不知道死在 setState / build / 还是 native ⇒ 一步步标出来
      await trace(payload.pairBase, 'scanned-code-required');
      setState(() {
        _error = '请输入主机屏幕上的配对码,再点「连接」';
      });
      await trace(payload.pairBase, 'scanned-code-shown');
      return;
    }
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
      // ⭐⭐ **诊断打点**(2026-12-13)⇒ 崩在哪一步一眼可见
      await trace(payload.pairBase, 'connect-begin', 'code=${code.isEmpty ? "空" : "有"}');
      final token = await PairClient.exchange(
        payload,
        code: payload.codeRequired ? code : null,
      );
      await trace(payload.pairBase, 'token-ok', token.identity);
      // ⭐ 记住这台主机 + 配对码 ⇒ 下次打开直接进房
      await PairStore.save(payload, payload.codeRequired ? code : null);
      await trace(payload.pairBase, 'saved-ok');

      // ⚠️ **这一行是「首次调用 livekit native」的边界**
      //   ⇒ 若 livekit_ffi 的 .so 架构不对,**在这里 dlopen 崩** ⇒ 整个 App 挂
      await trace(payload.pairBase, 'before-livekit-connect');
      // ⭐ 把配对服务基址带进 session ⇒ 断线/音轨等诊断打点知道往哪报
      await widget.session.connect(token, pairBase: payload.pairBase);
      await trace(payload.pairBase, 'after-livekit-connect');
      if (!mounted) return;
      await Navigator.of(context).pushReplacement(
        MaterialPageRoute(builder: (_) => RoomScreen(session: widget.session)),
      );
      await trace(payload.pairBase, 'room-screen-pushed');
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

  /// 打点用的配对服务基址(全局;扫码页拿不到 payload ⇒ 用全局那份)。
  static String _pairBase = '';

  /// ⭐ **扫到了 ⇒ 把 MobileScanner 从树上摘掉**(见 onDetect 的注释)
  bool _scanned = false;

  @visibleForTesting
  static void setPairBase(String base) => _pairBase = base;

  @override
  void dispose() {
    unawaited(_scannerController.dispose());
    unawaited(trace(_pairBase, 'scanner-disposed'));
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [
          if (!_scanned)
            MobileScanner(
              controller: _scannerController,
              onDetect: (capture) async {
                // ⭐ 扫到第一个有内容的码就返回
                for (final barcode in capture.barcodes) {
                  final raw = barcode.rawValue;
                  if (raw != null && raw.trim().isNotEmpty) {
                    if (_scanned) return;
                    _scanned = true;
                    // 🚨🚨🚨 **必须先把 MobileScanner 从树上摘掉**(2026-12-18 实测)
                    //
                    // **现象**:扫完码 ⇒ 界面停留一秒 ⇒ **整屏黑**。
                    //   而服务器打点 `scanned-code-required` 证明**表单已经渲染好了**
                    //   ⇒ ⇒ **黑的不是页面,是相机那一层**。
                    //
                    // **关键机制**:Android 上 `PlatformView`(相机预览)是**独立图层**
                    //   ⇒ **永远盖在 Flutter 内容之上** ⇒ 相机一旦停掉/黑掉,
                    //   它就把底下的表单**整片遮住** ⇒ 用户只看到黑屏。
                    //   ⇒ 只 `stop()` 相机**不够**(平台视图还在,只是变黑);
                    //   ⇒ **必须让组件离开树**(平台视图随之销毁)。
                    setState(() {
                      // 摘掉 MobileScanner ⇒ 纹理随组件一起销毁
                    });
                    await WidgetsBinding.instance.endOfFrame;
                    // ⚠️ **不再显式 stop()**(2026-12-18):
                    //   组件离开树时 dispose 会自己停相机 ⇒ 少走一条 native 路径
                    //   (之前显式 stop() 之后症状没变 ⇒ 相机停止本身不是黑屏的根因)
                    if (mounted) Navigator.of(context).pop(raw);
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
