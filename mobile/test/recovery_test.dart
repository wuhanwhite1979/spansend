import 'dart:convert';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/lan.dart';
import 'package:spansend/direct.dart';
import 'package:spansend/social.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bridge =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Social a, b;
  final wire = <(Social, Social, Obj)>[];
  final calls = <MethodCall>[];
  Future<void> pump() async {
    for (var n = 0; n < 50; n++) {
      await Future<void>.delayed(Duration.zero);
      if (wire.isEmpty) return;
      final (from, to, p) = wire.removeAt(0);
      final sealed = await from.net.identity.seal(to.me, p);
      expect(utf8.decode(sealed, allowMalformed: true), isNot(contains('莲花')));
      final (peer, msg) = await to.net.identity.open(sealed);
      expect(peer, from.me);
      await to.net.incoming(peer, msg);
    }
    fail('unexpected signalling loop');
  }

  setUp(() async {
    wire.clear();
    calls.clear();
    bridge.setMockMethodCallHandler(rtc, (c) async {
      calls.add(c);
      return null; // RTC negotiation receives no remote SDP.
    });
    a = Social(fail);
    b = Social(fail);
    await a.init(connect: false, initial: '甲');
    await b.init(connect: false, initial: '乙');
    a.friends[b.me] = b.nick;
    b.friends[a.me] = a.nick;
    a.net.testSignal = (id, p) {
      expect(id, b.me);
      wire.add((a, b, p));
    };
    b.net.testSignal = (id, p) {
      expect(id, a.me);
      wire.add((b, a, p));
    };
  });
  tearDown(() async {
    a.dispose();
    b.dispose();
    await a.saving;
    await b.saving;
    bridge.setMockMethodCallHandler(rtc, null);
  });
  test('双方打开后，未进聊天页也会自动发起一次直连', () async {
    a.pulse();
    b.pulse();
    await pump();
    expect(a.net.heard(b.me), isTrue);
    expect(b.net.heard(a.me), isTrue);
    expect(calls.where((c) => c.method == 'open'), hasLength(1));
    a.chat(b.me, '莲花');
    await pump();
    expect(a.queue, hasLength(1));
    expect(b.items, isEmpty);
  });

  test('首次握手不误拆已有协商；同一好友重启才重置', () async {
    final sid = secret();
    await a.net.open(b.me, sid, false);
    await a.net.incoming(b.me, {'t': 'ready', 'boot': 'first', 'need': false});
    expect(a.net.sessions, contains(b.me));
    await a.net.incoming(b.me, {'t': 'ready', 'boot': 'next', 'need': false});
    expect(a.net.sessions[b.me], isNot(sid));
    expect(calls.where((c) => c.method == 'drop'), hasLength(1));
  });

  test('直连未通时消息只进本地队列，旧版本备用协商及回执均忽略', () async {
    a.chat(b.me, '莲花 🌷');
    await pump();
    final original = a.queue.single['p'];
    await a.net.incoming(b.me, {'t': 'ready', 'boot': b.net.boot, 'notes': 1});
    await a.net.incoming(b.me, {'t': 'noteAck', 'v': 1, 'mid': original['id']});
    await b.net.incoming(a.me, {'t': 'note', 'p': original, 'v': 1});
    a.scheduleContacts(refresh: true);
    expect(
      wire.any((e) => e.$3['t'] == 'note' || e.$3.containsKey('notes')),
      isFalse,
    );
    expect(b.items, isEmpty);
    expect(a.queue, hasLength(1));
  });

  test('断开后恢复直连自动补发，回执到达才出队，重复不入库', () async {
    a.chat(b.me, '莲花');
    final payload = a.queue.single['p'];
    final sid = secret();
    await a.net.open(b.me, sid, true);
    a.net.testSend = (id, p) async {
      b.receive(a.me, p);
      return true;
    };
    b.net.live.add(a.me);
    b.net.testSend = (id, p) async {
      a.receive(b.me, p);
      return true;
    };
    a.net.nativeEvent({'event': 'up', 'id': sid});
    await Future<void>.delayed(const Duration(milliseconds: 10));
    expect(a.queue, isEmpty);
    expect(b.items.single['body'], '莲花');
    b.receive(a.me, {'t': 'event', 'p': payload});
    expect(b.items, hasLength(1));
    expect(b.unread[a.me], 1);
  });

  test('新网络丢弃旧连接和短暂退避，已有消息仍会自动尝试', () async {
    a.chat(b.me, '莲花');
    final sid = secret();
    await a.net.open(b.me, sid, true);
    a.net.nativeEvent({'event': 'down', 'id': sid});
    wire.clear();
    a.scheduleContacts();
    expect(wire, isEmpty);
    a.routeChanged();
    a.scheduleContacts();
    expect(wire.any((e) => e.$3['t'] == 'hello'), isTrue);
    expect(a.queue, hasLength(1));
  });

  test('待发期间撤回，不在恢复连接时补发原始文字', () async {
    a.chat(b.me, '莲花');
    a.revoke(a.items.single);
    expect(a.queue.single['p']['k'], 'undo');
    await pump();
    expect(b.items, isEmpty);
    expect(a.queue.single['p']['k'], 'undo');
    expect(a.queue.single['p'].containsKey('body'), isFalse);
  });

  test('卡住的协商到期后自动重新握手，不用点击', () async {
    a.chat(b.me, '莲花');
    wire.clear();
    await a.net.open(b.me, secret(), true);
    a.net.created[b.me] = nowMs() - 16000;
    a.scheduleContacts();
    expect(a.net.sessions, isEmpty);
    expect(wire.single.$3['t'], 'hello');
    expect(wire.single.$3['need'], true);
    expect(a.queue, hasLength(1));
  });
}
