/// room_screen_test.dart —— 房间页的**语音 ⇄ 文字**模式切换。
///
/// ⭐ **测什么**:
///   ① 默认是**语音模式**(中间是条形波);
///   ② 点控制条上的第 4 个按钮 ⇒ 切到**文字模式**(出现输入条);
///   ③ 再点一次 ⇒ 切回语音模式。
library;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wau_phone_app/wau/floating_glass.dart';
import 'package:wau_phone_app/wau/message_bar.dart';
import 'package:wau_phone_app/wau/room_screen.dart';
import 'package:wau_phone_app/wau/session.dart';

void main() {
  testWidgets('语音 ⇄ 文字 模式可切换', (tester) async {
    final session = WauSession();
    addTearDown(session.dispose);

    await tester.pumpWidget(MaterialApp(home: RoomScreen(session: session)));
    await tester.pump();

    // ① 默认语音模式
    double opacityOf(String key) => tester.widget<AnimatedOpacity>(find.byKey(ValueKey(key))).opacity;
    expect(opacityOf('wau-voice-pane'), 1.0);
    expect(opacityOf('wau-text-pane'), 0.0);

    // ② 点第 4 个玻璃按钮(语音⇄文字)
    final modeButton = find.byType(FloatingGlassButton).at(3);
    expect(modeButton, findsOneWidget);
    await tester.tap(modeButton);
    // ⚠️ 不用 pumpAndSettle:条形波是**无限重复**的动画 ⇒ 永远 settle 不了
    await tester.pump(const Duration(milliseconds: 600));

    expect(opacityOf('wau-voice-pane'), 0.0);
    expect(opacityOf('wau-text-pane'), 1.0);
    expect(find.byType(MessageBar), findsOneWidget);

    // ③ 再点一次 ⇒ 切回语音模式
    await tester.tap(modeButton);
    // ⚠️ 不用 pumpAndSettle:条形波是**无限重复**的动画 ⇒ 永远 settle 不了
    await tester.pump(const Duration(milliseconds: 600));

    expect(opacityOf('wau-voice-pane'), 1.0);
    expect(opacityOf('wau-text-pane'), 0.0);
  });
}
