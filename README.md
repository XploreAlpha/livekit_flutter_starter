# WAU 主机 · 手机端(wau_phone_app)

> ⭐ **它是 WAU AI Agent 主机的「遥控器」**,不是另一个 LiveKit demo。
>
> 主机上跑着「接线员」(`wau-voice-agent`)—— 它收语音 → 调 WAU 内核派活 →
> 回答案 + 开 A2UI 窗口。
> **手机只负责三件事**:扫码配对 → 进房间 → 送语音 / 送照片。

---

## 一、它做什么

```
┌──────────────┐   ① 扫码(二维码里只有定位信息,无凭据)
│   手机        │ ─────────────────────────────────────► ┌──────────────┐
│ wau_phone_app│   ② 换一张短期 join token(1 小时)        │  WAU 主机    │
│              │ ◄───────────────────────────────────── │ 接线员       │
│ 麦克风 ──────┼──③ WebRTC 音频(语音遥控)───────────────►│ wau-voice-   │
│ 摄像头(可关)┼──► WebRTC 视频(给主机看实时画面)         │  agent       │
│ 拍照 ────────┼──④ data message(topic=wau-photo)──────►│  → 落盘本地 │
└──────────────┘                                          └──────────────┘
```

| 能力 | 实现 | 说明 |
|---|---|---|
| 扫码配对 | `mobile_scanner` | 二维码内容 = 主机生成的 JSON(见下) |
| 换 token | `http` POST `/api/pair/token` | ⚠️ 主机非回环暴露时**要配对码** |
| 进房 | `livekit_client` | 自建 SFU 用 `ws://`;LiveKit Cloud 用 `wss://` |
| 语音 | 麦克风轨(默认开) | 主机那边在听 |
| 实时画面 | 摄像头轨(默认关) | 省电 + 隐私;按需开 |
| 拍照 | `image_picker` → `publishData` | **一张确定的照片**,不是抽帧 |

### 🚨 零长期凭据

每次进房都现换一张**短期** join token(1 小时)。
手机本地只存:主机定位信息(SN/地址/房间)+ 配对码。
⇒ 主机那边 key 泄露,影响面也只到 1 小时。

---

## 二、二维码格式(⚠️ 与主机的对偶契约)

主机侧:`wau-voice-agent/wau_voice_agent/pairing.py` 的 `pairing_payload()`。
**那边改这边必须跟着改**(`test/pairing_test.dart` 把格式钉死了)。

```json
{
  "sf": "wau://pair",
  "sn": "dev-inamoto888-IMINI-Series",
  "host": "ws://100.125.198.80:7880",
  "pair": "http://100.125.198.80:9110",
  "room": "wau-host-dev-inamoto888-IMINI-Series",
  "code_required": "1"
}
```

🚨 **`host` 与 `pair` 不是一回事**:

| 字段 | 是什么 | 拿来干什么 |
|---|---|---|
| `host` | **WebSocket**(LiveKit) | **进房** |
| `pair` | **HTTP**(配对服务) | **换 token** |

混用必然失败。也认 `wau://pair?sn=..&host=..` 这种 URI 形态。

**二维码里没有任何凭据** ⇒ 扫到码的人**不能**直接进房,
必须调配对服务换 token(那一步才有鉴权)。

---

## 三、跑起来

### 1. 依赖

```bash
flutter pub get
```

### 2. 🚨 `livekit_ffi` 的坑(必读)

`livekit_ffi` 的 native asset hook 会从 GitHub releases **下载预编译库**,
而 **Dart 的 `http.get` 不走环境代理** ⇒ 国内直连 GitHub 会超时
(实测:`TimeoutException after 0:01:00`)。

**解决**:手工预取,放到 pub cache 的包根目录 ⇒ hook 走「Local mode」不再下载。

```bash
# Linux x64
V=0.16.0; T=x86_64-unknown-linux-gnu
curl -sSL -o /tmp/lkffi.zip \
  "https://github.com/livekit/rust-sdks/releases/download/livekit-ffi/v$V/build-$T.zip"
unzip -o -j /tmp/lkffi.zip liblivekit_ffi.so -d \
  ~/.pub-cache/hosted/pub.flutter-io.cn/livekit_ffi-$V/
```

各平台 triple 见 `livekit_ffi/hook/build.dart` 的 `_targetTriple()`:

| 平台 | triple | 库名 |
|---|---|---|
| Android arm64 | `aarch64-linux-android` | `liblivekit_ffi.so` |
| Android arm | `armv7-linux-androideabi` | `liblivekit_ffi.so` |
| Android x64 | `x86_64-linux-android` | `liblivekit_ffi.so` |
| iOS arm64 | `aarch64-apple-ios` | `liblivekit_ffi.dylib` |
| Windows x64 | `x86_64-pc-windows-msvc` | `livekit_ffi.dll` |

> ⚠️ **本机只验到 Linux**(analyze + 单测)。
> 移动端编译(APK/IPA)**待用户在 Windows 上执行**。

### 3. 跑测试

```bash
flutter test        # 11 个测试(配对协议)
flutter analyze     # 0 issue
```

---

## 四、主机侧要对齐的配置

```bash
# 主机 wau-voice-agent 的 env:
WAU_HOST_SN=dev-host-001          # 房间名/身份由它派生(安全边界)
WAU_PAIR_HOST=0.0.0.0             # 监听所有网卡 ⇒ 手机能连
WAU_PAIR_CODE=842137              # 🚨 非回环必填(否则主机拒绝启动)
WAU_PAIR_PUBLIC_BASE=http://<mesh IP>:9110   # 二维码里给手机的地址
WAU_PHOTO_DIR=/home/<user>/wau-photos        # 照片落盘位置
```

---

## 五、目录

```
lib/
  main.dart              入口
  wau/
    pairing.dart         ⭐ 二维码解析 + 换 token(与主机的对偶契约)
    store.dart           记住配对的主机 ⇒ 下次打开直接进房
    session.dart         LiveKit 会话(进房/重连/拍照/开关)
    pair_screen.dart     扫码页
    room_screen.dart     控制台(麦克风/摄像头/拍照)
test/
  pairing_test.dart      ⭐ 配对协议测试(断言落在生产实采字节上)
```

---

## 六、许可证

原 starter 为 MIT(`LICENSE`,LiveKit, Inc.)。
WAU 改动部分沿用同一许可证。
