import 'dart:convert';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/lan.dart';

Future<void> waitFor(bool Function() condition) async {
  final deadline = DateTime.now().add(const Duration(seconds: 8));
  while (!condition()) {
    if (DateTime.now().isAfter(deadline)) {
      fail('Timed out waiting for peers or message');
    }
    await Future<void>.delayed(const Duration(milliseconds: 20));
  }
}

void main() {
  test('地址与昵称校验', () {
    expect(localAddress('127.0.0.1'), isFalse);
    expect(localAddress('192.168.1.12'), isTrue);
    expect(localAddress('172.31.255.255'), isTrue);
    expect(localAddress('172.32.255.255'), isFalse);
    expect(userName('  小陈\n'), '小陈');
    expect(() => userName(' '), throwsFormatException);
  });
  test('三节点实测：邀请码、重复昵称、群聊、互发私信、图片、掉线与重新加入', () async {
    final messages = <String, List<Message>>{};
    final nodes = <ChatLink>[];
    final pin = newPin();
    final seeds = <String, String>{};
    addTearDown(() {
      for (final node in nodes.reversed) {
        node.close();
      }
    });
    Future<ChatLink> open(
      String name, {
      String? override,
      String? overrideSeed,
    }) async {
      final box = messages.putIfAbsent(name, () => []);
      final c = ChatLink(
        hosting: nodes.isEmpty,
        addr: '127.0.0.1',
        port: nodes.isEmpty ? 0 : nodes.first.port,
        name: name,
        code: override ?? pin,
        changed: () {},
        incoming: box.add,
        notice: (_) {},
      );
      nodes.add(c);
      await c.start(
        overrideSeed ?? seeds.putIfAbsent(name, () => secret(24)),
        loopback: true,
      );
      return c;
    }

    final h = await open('荷花');
    await expectLater(
      open('访客', override: pin == '00000000' ? '11111111' : '00000000'),
      throwsA(anything),
    );
    expect(h.members.length, 1);
    final a = await open('阿青');
    await expectLater(
      open('阿青', overrideSeed: secret(24)),
      throwsFormatException,
    );
    final b = await open('阿莲');
    await waitFor(() => a.members.length == 3);
    expect(h.members.length, 3);
    await a.send(lobby, '你好，许昌！🌸');
    await waitFor(() => messages[b.name]!.length == 1);
    for (final c in [h, a, b]) {
      expect(messages[c.name]!.single.body, '你好，许昌！🌸');
      expect(messages[c.name]!.single.thread(c.id), lobby);
    }
    await a.send(b.id, '私聊一下');
    await waitFor(() => messages[b.name]!.length == 2);
    expect(messages[b.name]!.last.thread(b.id), a.id);
    expect(messages[a.name]!.last.thread(a.id), b.id);
    expect(messages[h.name]!.length, 1);
    await b.send(a.id, '好的');
    await waitFor(() => messages[a.name]!.length == 3);
    final bytes = base64Encode([
      255,
      216,
      255,
      ...List.generate(180000, (i) => i % 256),
    ]);
    await b.send(h.id, bytes, photo: true);
    expect(messages[h.name]!.last.body, bytes);
    expect(messages[h.name]!.last.photo, true);
    expect(messages[a.name]!.length, 3);
    await h.send(b.id, '收到');
    await waitFor(() => messages[b.name]!.last.body == '收到');
    b.close();
    await waitFor(() => a.members.length == 2);
    await expectLater(a.send(b.id, '断线'), throwsFormatException);
    final b2 = await open('阿莲');
    expect(b2.id, b.id);
    await b2.send(lobby, '回来啦');
    await waitFor(() => messages[a.name]!.last.body == '回来啦');
    h.close();
    await waitFor(() => !a.connected && !b2.connected);
  });
}
