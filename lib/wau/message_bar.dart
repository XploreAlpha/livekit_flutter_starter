/// message_bar.dart —— 官方 agent-starter-flutter 的输入条。
///
/// ⭐ **移植自官方**:`agent-starter-flutter/lib/widgets/message_bar.dart`
///    (圆角输入框 + 右侧圆形发送按钮,SF Symbol `arrow.up`)。
library;

import 'package:flutter/material.dart';
import 'package:flutter_sficon/flutter_sficon.dart' as sf;

import 'color_palette.dart';

class MessageBarButton extends StatelessWidget {
  const MessageBarButton({super.key, this.onTap, this.isEnabled = true});

  final GestureTapCallback? onTap;
  final bool isEnabled;

  @override
  Widget build(BuildContext ctx) => ClipOval(
    child: Material(
      color: isEnabled ? Theme.of(ctx).buttonTheme.colorScheme?.surface : LKColorPaletteDark().bg3,
      child: InkWell(
        onTap: isEnabled ? onTap : null,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 10),
          width: 40,
          height: 40,
          alignment: Alignment.center,
          child: const sf.SFIcon(sf.SFIcons.sf_arrow_up, color: Colors.white, fontSize: 16),
        ),
      ),
    ),
  );
}

class MessageBar extends StatelessWidget {
  const MessageBar({
    super.key,
    this.controller,
    this.focusNode,
    this.onSendTap,
    this.isSendEnabled = true,
  });

  final TextEditingController? controller;
  final FocusNode? focusNode;
  final GestureTapCallback? onSendTap;
  final bool isSendEnabled;

  @override
  Widget build(BuildContext context) => Container(
    decoration: BoxDecoration(
      color: Theme.of(context).inputDecorationTheme.fillColor,
      borderRadius: BorderRadius.circular(25),
    ),
    padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 10),
    child: Row(
      children: [
        Expanded(
          child: TextField(
            focusNode: focusNode,
            controller: controller,
            textInputAction: TextInputAction.send,
            onSubmitted: isSendEnabled ? (_) => onSendTap?.call() : null,
            decoration: const InputDecoration.collapsed(hintText: '说点什么…'),
            minLines: 1,
            maxLines: 3,
          ),
        ),
        MessageBarButton(isEnabled: isSendEnabled, onTap: onSendTap),
      ],
    ),
  );
}
