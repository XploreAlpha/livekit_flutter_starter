/// store.dart —— 记住配对过的主机。
///
/// ⭐ **为什么要存**:业务方案 §2.4 第 2 条叫「开机扫码 10 秒零配置」
///   ⇒ 第一次扫码配对,之后**每次打开直接进房** ⇒ 才是零配置。
///
/// ⚠️ **存什么**:
///   · 主机定位信息(SN / 地址 / 房间)—— 不敏感
///   · **配对码** —— 敏感但只在本机
///   · **不存 join token** —— 它是短期的,存了也没用(还会误导人以为长期有效)
library;

import 'package:shared_preferences/shared_preferences.dart';

import 'pairing.dart';

class PairStore {
  static const _kPayload = 'wau.pair.payload';
  static const _kCode = 'wau.pair.code';

  /// 读出上次配对的主机(没有则 null)。
  static Future<PairPayload?> loadPayload() async {
    final prefs = await SharedPreferences.getInstance();
    final raw = prefs.getString(_kPayload);
    if (raw == null || raw.isEmpty) return null;
    return PairPayload.tryParse(raw);
  }

  /// 读出上次输入的配对码(没有则 null)。
  static Future<String?> loadCode() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString(_kCode);
  }

  /// 记住这次配对。
  static Future<void> save(PairPayload payload, String? code) async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.setString(_kPayload, payload.toJsonString());
    if (code != null && code.isNotEmpty) {
      await prefs.setString(_kCode, code);
    }
  }

  /// 忘记这台主机(换主机时用)。
  static Future<void> clear() async {
    final prefs = await SharedPreferences.getInstance();
    await prefs.remove(_kPayload);
    await prefs.remove(_kCode);
  }
}
