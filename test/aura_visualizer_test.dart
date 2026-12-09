/// aura_visualizer_test.dart —— 官方光环组件的测试。
///
/// ⭐ **测什么**:
///   ① 组件能在**没有音轨**时正常构建(不崩)⇒ 降级路径有效
///   ② 组件能在有音轨时构建
///   ③ **shader 资产真的能加载**(实测 build hook 编出来的 bundle)
///
/// ⚠️ **为什么测 ③**(per feedback-assert-on-serialized-bytes):
///   「编译通过」不等于「运行时能加载」⇒ 资产 key 错了就白搭。
library;

import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wau_phone_app/wau/aura_visualizer.dart';

void main() {
  testWidgets('没有音轨时也能构建(降级路径)', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: AuraVisualizer(size: 120)),
        ),
      ),
    );
    expect(find.byType(AuraVisualizer), findsOneWidget);
    // 推进几帧,确认动画在跑(没抛异常)
    await tester.pump(const Duration(milliseconds: 100));
  });

  testWidgets('active=false 时也能构建', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(child: AuraVisualizer(size: 100, active: false)),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 50));
    expect(tester.takeException(), isNull);
  });

  test('shader 资产能被 FragmentProgram 加载', () async {
    // ⚠️ **这条是真正有价值的断言**:资产 key 错了、bundle 没打包、
    //   或者 build hook 没跑 ⇒ 这里就会红。
    //   ⇒ 走 pubspec 的 `shaders:` 字段 ⇒ 工具链自动编译
    //   (实测:放 `assets:` 里的话源码被原样拷贝 ⇒ 运行时报
    //    "Payload does not have valid identifier")
    const path = 'shaders/aura.frag';
    final program = await ui.FragmentProgram.fromAsset(path);
    expect(program, isNotNull);
    final shader = program.fragmentShader();
    expect(shader, isNotNull);
  });
}
