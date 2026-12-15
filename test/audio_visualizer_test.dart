/// audio_visualizer_test.dart —— 官方条形波组件的测试。
///
/// ⭐ **回归重点**:2026-12-15 手机上中间那个动画变成了**一个黑方块**。
///   根因是旧的自研「光环」shader:
///   · `runtime_effect` 在 Android(Impeller)上渲染不出来;
///   · uniform 下标算错(vec2/vec3 占的 float 数不一样);
///   · painter 里先 `drawRect(..., Paint())` ⇒ `Paint()` 默认**纯黑**
///     ⇒ shader 一透明,屏幕上就是一个黑方块。
///
/// ⇒ 这三条断言把「别再退回 shader 方案」钉死:
///   ① 没有音轨时也能构建(不崩);
///   ② 画出来的是 **N 根条**(不是一块 CustomPaint 方块);
///   ③ `pubspec.yaml` 里**不再声明 `shaders:`**。
library;

import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:wau_phone_app/wau/audio_visualizer.dart';

void main() {
  testWidgets('没有音轨时也能构建(降级路径)', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(width: 200, height: 140, child: WauAudioVisualizer()),
          ),
        ),
      ),
    );
    expect(find.byType(WauAudioVisualizer), findsOneWidget);
    // 推进几帧,确认动画在跑(没抛异常)
    await tester.pump(const Duration(milliseconds: 100));
    expect(tester.takeException(), isNull);
  });

  testWidgets('渲染的是 N 根条(官方 BarsView),不是一块黑方块', (tester) async {
    await tester.pumpWidget(
      const MaterialApp(
        home: Scaffold(
          body: Center(
            child: SizedBox(
              width: 200,
              height: 140,
              child: WauAudioVisualizer(
                options: WauVisualizerOptions(barCount: 5, spacing: 5),
              ),
            ),
          ),
        ),
      ),
    );
    await tester.pump(const Duration(milliseconds: 100));

    // 官方 BarsView = 一排 AnimatedContainer(每根条一个)
    expect(find.byType(AnimatedContainer), findsNWidgets(5));
    // ⭐ 关键:条形波**不走 CustomPaint** ⇒ 不会再出现"一整块纯黑"
    //   (只查组件自己子树里的,MaterialApp/Scaffold 内部本来就有 CustomPaint)
    expect(
      find.descendant(of: find.byType(WauAudioVisualizer), matching: find.byType(CustomPaint)),
      findsNothing,
    );
    // 每根条都得真的有尺寸(别渲染成 0×0 的"空气")
    for (final bar in find.byType(AnimatedContainer).evaluate()) {
      final size = tester.getSize(find.byWidget(bar.widget));
      expect(size.width, greaterThan(0));
      expect(size.height, greaterThan(0));
    }
    // 别有布局溢出之类的异常
    expect(tester.takeException(), isNull);
  });

  test('pubspec.yaml 不再声明 shaders(黑方块的根因已移除)', () {
    final pubspec = File('pubspec.yaml').readAsStringSync();
    // 只看"生效的键"(注释里提到过没关系)
    expect(RegExp(r'^\s*shaders\s*:', multiLine: true).hasMatch(pubspec), isFalse);
    expect(Directory('shaders').existsSync(), isFalse);
  });
}
