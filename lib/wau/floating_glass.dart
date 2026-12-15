/// floating_glass.dart —— 官方 agent-starter-flutter 的底部「玻璃条」控件。
///
/// ⭐ **移植自官方**:`agent-starter-flutter/lib/widgets/floating_glass.dart`
///    (官方叫 `FloatingGlassView` / `FloatingGlassButton`)。
///    官方用的是 SF Symbols 图标(`flutter_sficon`)⇒ 这里也用同一套。
///
/// 官方结构:
///   · `FloatingGlassView` = 圆角 100 的 `BackdropFilter` 模糊条 + 1px 描边;
///   · `FloatingGlassButton` = 透明 `Material` + `InkWell` + SF Symbol 图标。
library;

import 'dart:ui' show ImageFilter;

import 'package:flutter/material.dart';
import 'package:flutter_sficon/flutter_sficon.dart' as sf;

/// 底部那条模糊玻璃。
class FloatingGlassView extends StatelessWidget {
  const FloatingGlassView({super.key, required this.child});

  final Widget child;

  @override
  Widget build(BuildContext ctx) => ClipRRect(
    borderRadius: BorderRadius.circular(100),
    child: BackdropFilter(
      filter: ImageFilter.blur(sigmaX: 10.0, sigmaY: 10.0),
      child: Container(
        foregroundDecoration: BoxDecoration(
          borderRadius: BorderRadius.circular(100),
          border: Border.all(width: 1, color: Theme.of(ctx).colorScheme.outline.withValues(alpha: 0.2)),
        ),
        child: child,
      ),
    ),
  );
}

/// 玻璃条里的一个按钮。
class FloatingGlassButton extends StatelessWidget {
  const FloatingGlassButton({
    super.key,
    required this.sfIcon,
    this.onTap,
    this.iconColor,
    this.isActive = false,
    this.isEnabled = true,
    this.subWidget,
  });

  /// SF Symbol 图标。
  final IconData sfIcon;

  final GestureTapCallback? onTap;

  final Color? iconColor;

  /// 高亮(相当于"当前模式已选中")。
  final bool isActive;

  final bool isEnabled;

  /// 图标右边的小控件(官方在麦克风按钮里塞了一个本地音量条)。
  final Widget? subWidget;

  @override
  Widget build(BuildContext ctx) => Material(
    borderRadius: BorderRadius.circular(10),
    clipBehavior: Clip.antiAlias,
    type: MaterialType.transparency,
    child: Ink(
      color: isActive ? Theme.of(ctx).cardColor : null,
      child: InkWell(
        onTap: isEnabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
          alignment: Alignment.center,
          child: _buildContent(ctx),
        ),
      ),
    ),
  );

  Widget _buildContent(BuildContext context) {
    final icon = sf.SFIcon(sfIcon, color: iconColor, fontSize: 20);
    if (subWidget != null) {
      return Row(
        mainAxisSize: MainAxisSize.min,
        children: [icon, subWidget!],
      );
    }
    return Opacity(opacity: onTap == null ? 0.1 : 1.0, child: icon);
  }
}
