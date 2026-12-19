import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:crypto/crypto.dart';
import 'package:spansend/social.dart';
import 'package:spansend/direct.dart';
import 'package:spansend/model.dart';
import 'package:spansend/lan.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory folder;
  late Social a, b;
  final notices = <String>[];
  final pulls = <int>[];
  int? interrupt;
  bool corrupt = false;
  int available = (1 << 40);
  final data = Uint8List.fromList(List.generate(1220807, (i) => i % 233));

  Future<void> waitFor(bool Function() check) async {
    for (int n = 0; n < 500; n++) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    fail('操作超时 $notices / $pulls');
  }

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('lotusfile');
    notices.clear();
    pulls.clear();
    available = (1 << 40);
    corrupt = false;
    interrupt = null;
    bus.setMockMethodCallHandler(
      native,
      (c) async => c.method == 'storage' ? available : null,
    );
    a = Social(notices.add);
    b = Social(notices.add);
    for (final (m, other) in [(a, b), (b, a)]) {
      final dir = await Directory(
        '${folder.path}/${m == a ? 'a' : 'b'}',
      ).create();
      await m.init(
        dir: dir.path,
        connect: false,
        initial: m == a ? '小满' : '青禾',
      );
      m.net.testSend = (id, p) async {
        final frame = jsonDecode(jsonEncode(p)) as Obj;
        if (p['t'] == 'filePull') pulls.add(p['offset']);
        if (p['t'] == 'fileBlock') {
          expect(jsonEncode(p).length, lessThan(150000));
          if (interrupt != null && p['offset'] >= interrupt!) {
            m.net.live.clear();
            other.net.live.clear();
            return false;
          }
          if (corrupt) {
            final bytes = base64Decode(frame['data']);
            bytes[0] ^= 0xff;
            frame['data'] = base64Encode(bytes);
          }
        }
        other.receive(m.me, frame);
        return true;
      };
    }
    for (final (m, other) in [(a, b), (b, a)]) {
      m.friends[other.me] = other.nick;
      m.net.live.add(other.me);
    }
  });
  tearDown(() async {
    a.dispose();
    b.dispose();
    await Future.wait([a.saving, b.saving]);
    bus.setMockMethodCallHandler(native, null);
    await folder.delete(recursive: true);
  });
  Future<Obj> dispatch({Uint8List? body, bool video = false}) async {
    final bytes = body ?? data;
    final id = secret();
    await a.transfers.local(transferKey(a.me, id)).writeAsBytes(bytes);
    a.transfers.send(b.me, id, {
      'kind': video ? 'video' : 'file',
      'name': video ? '莲湖.mp4' : '资料.xz',
      'size': bytes.length,
      'sha': sha256.convert(bytes).toString(),
    });
    await waitFor(() => b.items.any((p) => p['id'] == id));
    return b.items.last;
  }

  test('大文件跨窗口二进制流水传输并校验，聊天和进度回执并行', () async {
    final large = Uint8List(7 * 1024 * 1024 + 233);
    for (int i = 0; i < large.length; i++) {
      large[i] = (i * 17) % 251;
    }
    final msg = await dispatch(body: large);
    final sid = secret();
    a.net.sessions[b.me] = sid;
    b.net.sessions[a.me] = sid;
    a.net.testSend = null;
    var blocks = 0;
    bool blocked = false;
    bus.setMockMethodCallHandler(rtc, (c) async {
      if (c.method != 'send') return null;
      final raw = c.arguments['data'] as Uint8List;
      if (raw.first == 0xf1) {
        if (blocks == 3 && !blocked) {
          blocked = true;
          return false;
        }
        blocks++;
      }
      b.net.nativeEvent({'id': sid, 'event': 'data', 'data': raw});
      return true;
    });
    addTearDown(() => bus.setMockMethodCallHandler(rtc, null));
    b.transfers.toggle(msg);
    await waitFor(() => blocks > 3);
    a.chat(b.me, '边传边聊');
    await waitFor(() => b.transfers.present(msg) && b.items.length == 2);
    expect(blocked, true);
    expect(blocks, lessThan((large.length / (96 * 1024)).ceil()));
    expect(blocks, greaterThanOrEqualTo((large.length / (288 * 1024)).ceil()));
    expect(pulls.length, greaterThan(1));
    expect(b.items.last['body'], '边传边聊');
    expect(a.transfers.fraction(a.items.first), 1.0);
    expect(
      await b.transfers.local(b.transfers.key(msg)).length(),
      large.length,
    );
  });

  test('朋友圈九张照片保持顺序只出现一条动态，拒绝十张或混合视频', () async {
    final photos = List.generate(
      9,
      (i) => base64Encode([255, 216, 255, i, 255, 217]),
    );
    a.publish('九张', photos.first, more: photos.skip(1).toList());
    await waitFor(
      () =>
          b.posts.length == 1 &&
          !(b.posts.single['extra'] as List).contains(''),
    );
    expect([b.posts.single['photo'], ...b.posts.single['extra']], photos);
    expect(b.feedDot, true);
    expect(
      () => a.publish('', photos.first, more: photos),
      throwsFormatException,
    );
    expect(
      () =>
          a.publish('', photos.first, more: photos.skip(1).toList(), reel: {}),
      throwsFormatException,
    );
    expect(a.posts.length, 1);
    expect(b.posts.length, 1);
  });

  test('实际落盘速率、停顿和断点恢复不混算', () {
    final meter = TransferMeter()
      ..record(2000000, 0)
      ..record(2000000 + 2097152, 1000);
    expect(meter.text(2000000 + 4194304, 1000), '2.0 MB/s · ~1s left');
    expect(meter.text(2000000 + 4194304, 6000), isNull);
    meter.record(1000, 7000);
    expect(meter.text(4194304, 7000), isNull);
  });

  test('文件通道超前送达、重复帧和非法帧不会破坏落盘顺序', () async {
    final p = await dispatch();
    b.net.testSend = (id, p) async {
      if (p['t'] == 'filePull') pulls.add(p['offset']);
      return true;
    };
    b.transfers.toggle(p);
    await waitFor(() => pulls.isNotEmpty);
    const span = 96 * 1024;
    void deliver(int offset, int n) {
      b.receive(a.me, {
        't': 'fileBlock',
        'id': p['id'],
        'offset': offset,
        'data': Uint8List.sublistView(data, offset, offset + n),
      });
    }

    deliver(1, span);
    deliver(0, span * 4);
    deliver(span * 3, span * 3);
    deliver(span * 3, span * 3);
    deliver(0, span * 3);
    for (int at = span * 6; at < data.length; at += span) {
      deliver(at, (data.length - at).clamp(1, span));
    }
    await waitFor(() => b.transfers.present(p));
    expect(
      sha256.convert(await b.transfers.local(b.transfers.key(p)).readAsBytes()),
      sha256.convert(data),
    );
  });

  test('旧版请求仍为96KB，通话中自动缩小每次提交量', () async {
    final p = await dispatch();
    a.net.sessions[b.me] = secret();
    a.net.testSend = null;
    final sent = <int>[];
    bus.setMockMethodCallHandler(rtc, (c) async {
      if (c.method == 'send') {
        sent.add((c.arguments['data'] as Uint8List).length - 29);
      }
      return true;
    });
    addTearDown(() => bus.setMockMethodCallHandler(rtc, null));
    final req = <String, dynamic>{
      'v': 2,
      'id': p['id'],
      'offset': 0,
      'blocks': 3,
    };
    await a.transfers.serve(b.me, req);
    expect(sent, [98304, 98304, 98304]);
    sent.clear();
    req.addAll({'burst': 3, 'batch': 3});
    await a.transfers.serve(b.me, req);
    expect(sent, [294912]);
    sent.clear();
    a.caller = b.me;
    await a.transfers.serve(b.me, req);
    expect(sent, [98304, 98304, 98304]);
    a.caller = null;
  });

  test('大于四吉的偏移量走二进制，不经过文本编码', () {
    final id = secret();
    final raw = Direct.encodeBlock(id, 8589934739, data);
    final frame = Direct.readBlock(raw);
    expect(raw.length, data.length + 29);
    expect(frame['offset'], 8589934739);
    expect(frame['id'], id);
    expect(sha256.convert(frame['data']), sha256.convert(data));
  });

  test('发送方进度只跟随对方落盘字节，完成后收到文件摘要回执', () async {
    final p = await dispatch();
    final sent = a.items.single;
    final token = b.transfers.key(p);
    interrupt = 196608;
    b.transfers.toggle(p);
    await waitFor(
      () => b.transfers.partial[token] == interrupt && b.net.live.isEmpty,
    );
    // Simulate the ACK arriving just before a radio change.
    a.receive(b.me, {
      't': 'fileProgress',
      'id': p['id'],
      'bytes': 196608,
      'state': '接收中',
    });
    expect(a.transfers.fraction(sent), greaterThan(0));
    expect(a.transfers.fraction(sent), lessThan(1));
    interrupt = null;
    a.net.live.add(b.me);
    b.net.live.add(a.me);
    b.connected(a.me, true);
    await waitFor(() => b.transfers.present(p));
    expect(a.transfers.fraction(sent), 1);
    expect(a.transfers.sending(sent), 'Received');
  });

  test('按需收视频，分块、断网重连和校验；附件不进入聊天快照', () async {
    final p = await dispatch(video: true);
    expect(p['kind'], 'video');
    expect(pulls, isEmpty);
    interrupt = 196608;
    b.transfers.toggle(p);
    final token = b.transfers.key(p);
    await waitFor(
      () => b.transfers.partial[token] == interrupt && b.net.live.isEmpty,
    );
    interrupt = null;
    a.net.live.add(b.me);
    b.net.live.add(a.me);
    b.connected(a.me, true);
    await waitFor(() => b.transfers.present(p));
    expect(pulls.take(2), [0, 196608]);
    expect(a.items.first['received'], true);
    expect(
      sha256.convert(await b.transfers.local(token).readAsBytes()),
      sha256.convert(data),
    );
    await b.saving;
    expect(await b.file!.length(), lessThan(16000));
    expect(notices, isEmpty);
  });

  test('连续暂停、重启后从磁盘断点接收，撤回清理双方附件', () async {
    final p = await dispatch();
    final token = b.transfers.key(p);
    await b.transfers
        .local(token, part: true)
        .writeAsBytes(data.sublist(0, 911));
    await b.transfers.load();
    expect(b.transfers.partial[token], 911);
    for (int i = 0; i < 3; i++) {
      b.transfers.toggle(p);
    }
    await waitFor(() => b.transfers.present(p));
    expect(pulls.first, 911);
    a.revoke(a.items.single);
    await waitFor(() => p['kind'] == 'gone');
    expect(a.transfers.ready, isEmpty);
    expect(b.transfers.ready, isEmpty);
    await Future<void>.delayed(const Duration(milliseconds: 40));
    expect(await b.transfers.local(token).exists(), false);
  });
  test('磁盘不足、损坏分片、空文件和重新接收', () async {
    final p = await dispatch();
    available = 128;
    b.transfers.toggle(p);
    await waitFor(() => !b.transfers.running(p));
    expect(pulls, isEmpty);
    expect(notices.last, contains('Low device storage'));
    available = (1 << 40);
    corrupt = true;
    b.transfers.toggle(p);
    await waitFor(() => !b.transfers.running(p));
    expect(b.transfers.present(p), false);
    expect(notices.last, contains('verification failed'));
    corrupt = false;
    b.transfers.toggle(p);
    await waitFor(() => b.transfers.present(p));
    final empty = await dispatch(body: Uint8List(0));
    b.transfers.toggle(empty);
    await waitFor(() => b.transfers.present(empty));
    expect(await b.transfers.local(b.transfers.key(empty)).length(), 0);
  });
  test('名称越界、大文件、非收件人读取与删除好友后接收被拦截', () async {
    final p = await dispatch();
    expect(validAttachment({...p, 'body': '../x'}), false);
    expect(validAttachment({...p, 'size': -1}), false);
    expect(validAttachment({...p, 'size': 10 << 30}), true);
    expect(validAttachment({...p, 'size': (1 << 40)}), true);
    final sent = <String>[];
    final other = 'X' * 43;
    a.friends[other] = '其他人';
    a.net.live.add(other);
    a.net.testSend = (id, frame) async {
      sent.add(frame['t']);
      return true;
    };
    await a.transfers.serve(other, {'id': p['id'], 'offset': 0});
    expect(sent, ['fileMissing']);
    b.friends.remove(a.me);
    b.transfers.toggle(p);
    expect(b.transfers.running(p), false);
    expect(pulls, isEmpty);
  });
}
