/// chat_test.dart —— 文字对话的消息合并规则。
///
/// ⭐ **测的是最容易出错的两点**:
///   ① **转写是分片来的** ⇒ 同一段要**替换**而不是追加(否则气泡刷屏);
///   ② **用户和主机的段 id 会撞**(两边都可能是 "1")
///      ⇒ 键里必须带身份,不然主机的话会被用户的话盖掉。
library;

import 'package:flutter_test/flutter_test.dart';
import 'package:livekit_client/livekit_client.dart' as lk;
import 'package:wau_phone_app/wau/session.dart';

lk.ReceivedMessage _msg(String id, lk.ReceivedMessageContent content) => lk.ReceivedMessage(
  id: id,
  timestamp: DateTime.timestamp(),
  content: content,
);

void main() {
  test('同一段转写 ⇒ 替换而不是追加', () {
    final messages = <lk.ReceivedMessage>[];

    expect(mergeWauMessage(messages, _msg('SG_1', const lk.AgentTranscript('你好'))), isTrue);
    expect(mergeWauMessage(messages, _msg('SG_1', const lk.AgentTranscript('你好,我是'))), isTrue);
    expect(mergeWauMessage(messages, _msg('SG_1', const lk.AgentTranscript('你好,我是贾维斯'))), isTrue);

    expect(messages.length, 1);
    expect(messages.first.content.text, '你好,我是贾维斯');
  });

  test('用户和主机段 id 撞了也不会互相覆盖', () {
    final messages = <lk.ReceivedMessage>[];

    mergeWauMessage(messages, _msg('1', const lk.UserTranscript('我是用户')));
    mergeWauMessage(messages, _msg('1', const lk.AgentTranscript('我是主机')));

    expect(messages.length, 2);
    expect(messages[0].content.text, '我是用户');
    expect(messages[1].content.text, '我是主机');
  });

  test('空文本不并进列表', () {
    final messages = <lk.ReceivedMessage>[];
    expect(mergeWauMessage(messages, _msg('SG_2', const lk.AgentTranscript('   '))), isFalse);
    expect(messages, isEmpty);
  });

  test('用户输入(UserInput)和用户转写(UserTranscript)算同一身份', () {
    expect(wauMessageKey(_msg('x', const lk.UserInput('a'))), 'u:x');
    expect(wauMessageKey(_msg('x', const lk.UserTranscript('a'))), 'u:x');
    expect(wauMessageKey(_msg('x', const lk.AgentTranscript('a'))), 'a:x');
  });
}
