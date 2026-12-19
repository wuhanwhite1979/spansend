import 'dart:io';
import 'dart:convert';
import 'dart:typed_data';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/social.dart';
import 'package:spansend/signal.dart';
import 'package:spansend/lan.dart';
import 'package:spansend/direct.dart';

Future<void> settle() => Future<void>.delayed(const Duration(milliseconds: 80));
void main() {
  test('名片、密文、篡改和重放', () async {
    final a = await Identity.create(),
        b = await Identity.create(),
        c = await Identity.create();
    expect(validId(a.id), true);
    final packet = await a.seal(b.id, {
      't': 'hello',
      'name': 'LotusPrivateName',
    });
    expect(
      utf8.decode(packet, allowMalformed: true),
      isNot(contains('LotusPrivateName')),
    );
    await expectLater(c.open(packet), throwsA(anything));
    final bad = [...packet];
    bad.last ^= 1;
    await expectLater(b.open(bad), throwsA(anything));
    expect((await b.open(packet)).$2['name'], 'LotusPrivateName');
    await expectLater(b.open(packet), throwsFormatException);
  });
  test('四端：加好友、群聊、追加成员、私聊隔离、语音、朋友圈、改名、离线排队、重启和退群', () async {
    final dir = await Directory.systemTemp.createTemp('lx-p2p-');
    final all = <Social>[], nodes = <String, Social>{};
    addTearDown(() async {
      for (final n in all) {
        n.dispose();
        await n.saving;
      }
      await dir.delete(recursive: true);
    });
    Future<Social> make(String name, {bool disk = false}) async {
      final a = Social((_) {});
      await a.init(dir: disk ? dir.path : null, connect: false, initial: name);
      all.add(a);
      nodes[a.me] = a;
      a.net.testSignal = (id, p) {
        if (['request', 'approved', 'rejected'].contains(p['t'])) {
          nodes[id]!.control(a.me, p);
        }
      };
      a.net.testSend = (id, p) async {
        final q = jsonDecode(jsonEncode(p)) as Obj;
        if (nodes[id]!.net.live.contains(a.me)) nodes[id]!.receive(a.me, q);
        return true;
      };
      return a;
    }

    final a = await make('甲', disk: true),
        b = await make('乙'),
        c = await make('丙'),
        d = await make('丁');
    void online(Social a, Social b) {
      a.net.live.add(b.me);
      b.net.live.add(a.me);
      a.net.touched[b.me] = nowMs();
      b.net.touched[a.me] = nowMs();
      a.connected(b.me, true);
      b.connected(a.me, true);
    }

    for (final s in [b, c, d]) {
      s.add('这是我的名片 ${a.card}');
      expect(a.requests.containsKey(s.me), isTrue);
      a.approve(s.me);
      expect(s.friends.containsKey(a.me), isTrue);
      online(a, s);
    }
    expect(() => a.add(a.card), throwsFormatException);
    a.chat(b.me, '你好👋');
    await settle();
    expect(b.items.single['body'], '你好👋');
    expect(c.items, isEmpty);
    a.revoke(a.items.single);
    await settle();
    expect(b.items.single['kind'], 'gone');
    final gid = a.group('朋友', {b.me, c.me});
    await settle();
    expect(c.groups[gid]?['name'], '朋友');
    expect(d.groups, isEmpty);
    online(b, c);
    b.chat(gid, '三个人');
    await settle();
    expect(c.history(gid).last['body'], '三个人');
    expect(() => b.group('不允许', {a.me}, existing: gid), throwsFormatException);
    a.group('周末', {d.me}, existing: gid);
    await settle();
    expect(d.members(gid).length, 4);
    expect(b.members(gid).length, 4);
    online(d, b);
    online(d, c);
    final voice = base64Encode(List.generate(30000, (i) => i % 256));
    d.chat(gid, voice, kind: 'audio', seconds: 10);
    await settle();
    expect(c.history(gid).last['body'], voice);
    expect(b.queue, isEmpty);
    a.publish('下午茶', '');
    await settle();
    b.react(b.posts.first);
    await settle();
    c.react(c.posts.first, comment: '一起呀');
    await settle();
    expect(a.posts.first['likes'][b.me], '乙');
    expect(a.posts.first['comments'].first['text'], '一起呀');
    expect(c.posts.first['comments'].length, 1);
    expect(b.posts.first['comments'], isEmpty);
    a.deletePost(a.posts.first);
    await settle();
    expect(b.posts, isEmpty);
    final sample = Uint8List.fromList([
      255,
      216,
      255,
      ...List.generate(3000, (i) => i % 256),
    ]);
    a.setPortrait(sample);
    await settle();
    expect(b.portraits[a.me], sample);
    a.setPortrait(null);
    await settle();
    expect(b.portraits.containsKey(a.me), false);
    a.setPortrait(sample);
    a.rename('小荷');
    await settle();
    expect(c.label(a.me), '小荷');
    a.net.live.remove(b.me);
    b.net.live.remove(a.me);
    a.chat(b.me, '稍后再见');
    await settle();
    expect(a.queue.length, 1);
    await a.save();
    final aa = await make('', disk: true);
    expect(aa.me, a.me);
    expect(aa.nick, '小荷');
    expect(aa.portraits[aa.me], sample);
    expect(aa.members(gid).length, 4);
    online(aa, b);
    await settle();
    expect(aa.queue, isEmpty);
    expect(b.items.last['body'], '稍后再见');
    online(aa, d);
    online(aa, c);
    d.leave(gid);
    await settle();
    expect(aa.members(gid).length, 3);
    expect(b.members(gid).length, 3);
    aa.leave(gid);
    await settle();
    expect(c.groups, isEmpty);
  });
}
