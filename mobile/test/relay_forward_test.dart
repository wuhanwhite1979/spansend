import 'dart:convert';
import 'dart:io';
import 'package:crypto/crypto.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/direct.dart';
import 'package:spansend/lan.dart';
import 'package:spansend/model.dart';
import 'package:spansend/social.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
  late Directory folder;
  late Social a, b, c;
  final notices = <String>[];

  Future<void> waitFor(bool Function() check, [int tries = 300]) async {
    for (int n = 0; n < tries; n++) {
      if (check()) return;
      await Future<void>.delayed(const Duration(milliseconds: 12));
    }
    fail('等待超时：$notices');
  }

  void wireEncryptedMailbox(Social x, Social y) {
    void forward(Social from, Social to, Obj p) {
      Future<void>(() async {
        final sealed = await from.net.identity.seal(to.me, p);
        expect(sealed.length, lessThanOrEqualTo(24000));
        final (peer, msg) = await to.net.identity.open(sealed);
        expect(peer, from.me);
        await to.net.incoming(peer, msg);
      });
    }

    x.net.online = true;
    y.net.online = true;
    x.net.relayFallbackDelay = const Duration(milliseconds: 40);
    y.net.relayFallbackDelay = const Duration(milliseconds: 40);
    x.net.testSignal = (id, p) {
      if (id == y.me) forward(x, y, p);
    };
    y.net.testSignal = (id, p) {
      if (id == x.me) forward(y, x, p);
    };
  }

  setUp(() async {
    folder = await Directory.systemTemp.createTemp('mc_relay_fwd');
    notices.clear();
    bus.setMockMethodCallHandler(rtc, (call) async => null);
    bus.setMockMethodCallHandler(
      native,
      (call) async => call.method == 'storage' ? (1 << 40) : null,
    );
    a = Social(notices.add);
    b = Social(notices.add);
    c = Social(notices.add);
    for (final (m, name) in [(a, '电脑端'), (b, '手机端'), (c, '好友丙')]) {
      final dir = await Directory('${folder.path}/$name').create();
      await m.init(dir: dir.path, connect: false, initial: name);
    }
    a.friends[b.me] = b.nick;
    b.friends[a.me] = a.nick;
    a.friends[c.me] = c.nick;
    c.friends[a.me] = a.nick;
  });

  tearDown(() async {
    a.dispose();
    b.dispose();
    c.dispose();
    await Future.wait([a.saving, b.saving, c.saving]);
    bus.setMockMethodCallHandler(rtc, null);
    bus.setMockMethodCallHandler(native, null);
    await folder.delete(recursive: true);
  });

  test('P2P 不通时自动切换加密 MQTT 中继，支持文字、大图分片、文件传输及恢复 P2P 升级', () async {
    wireEncryptedMailbox(a, b);
    a.net.check(b.me, urgent: true);
    b.net.check(a.me, urgent: true);

    await waitFor(() => a.net.isRelayed(b.me) && b.net.isRelayed(a.me));
    expect(a.net.live, isEmpty);
    expect(b.net.live, isEmpty);

    // 1. 普通文字消息经加密中继收发并回执出队
    a.chat(b.me, '受限公司网测试消息');
    await waitFor(() => b.items.any((m) => m['body'] == '受限公司网测试消息'));
    await waitFor(() => a.queue.isEmpty);

    // 2. 超过 16KB 的大图自动触发 relayPart 分片传输并重组
    final fakeJpegBytes = Uint8List(28000);
    fakeJpegBytes[0] = 0xff;
    fakeJpegBytes[1] = 0xd8;
    fakeJpegBytes[2] = 0xff;
    for (var i = 3; i < fakeJpegBytes.length; i++) {
      fakeJpegBytes[i] = (i * 13) % 251;
    }
    final imgB64 = base64Encode(fakeJpegBytes);
    a.chat(b.me, imgB64, kind: 'image');
    await waitFor(() => b.items.any((m) => m['kind'] == 'image' && m['body'] == imgB64));
    await waitFor(() => a.queue.isEmpty);

    // 3. 文件经 12KB 中继块传输并完成 SHA-256 校验
    final fileBytes = Uint8List.fromList(List.generate(45000, (i) => (i * 31) % 251));
    final fileId = secret();
    await a.transfers.local(transferKey(a.me, fileId)).writeAsBytes(fileBytes);
    a.transfers.send(b.me, fileId, {
      'kind': 'file',
      'name': '报销单.pdf',
      'size': fileBytes.length,
      'sha': sha256.convert(fileBytes).toString(),
    });
    await waitFor(() => b.items.any((m) => m['id'] == fileId));
    final remoteFileMsg = b.items.firstWhere((m) => m['id'] == fileId);
    b.transfers.toggle(remoteFileMsg);
    await waitFor(() => b.transfers.present(remoteFileMsg));
    expect(
      await b.transfers.local(b.transfers.key(remoteFileMsg)).readAsBytes(),
      fileBytes,
    );

    // 4. WebRTC 后续打通时无缝从加密中继升级回 P2P 直连
    final sid = a.net.sessions[b.me] ?? secret();
    a.net.sessions[b.me] = sid;
    a.net.nativeEvent({'event': 'up', 'id': sid});
    expect(a.net.live.contains(b.me), isTrue);
    expect(a.net.isRelayed(b.me), isFalse);
  });

  test('仿微信单条转发（含本地文件零重选转发）、合并转发与附带留言', () async {
    final fileBytes = Uint8List.fromList(List.generate(30000, (i) => (i * 7) % 241));
    final fileId = secret();
    await a.transfers.local(transferKey(a.me, fileId)).writeAsBytes(fileBytes);
    a.transfers.send(b.me, fileId, {
      'kind': 'file',
      'name': '方案.docx',
      'size': fileBytes.length,
      'sha': sha256.convert(fileBytes).toString(),
    });
    a.chat(b.me, '第一条文字');
    a.chat(b.me, '第二条文字');

    final msgs = a.history(b.me);
    expect(msgs, hasLength(3));

    // 单条逐条转发（包含文字与文件）+ 附带留言给好友丙
    final res1 = await a.forwardMessages(
      [c.me],
      [msgs[0], msgs[1]],
      merged: false,
      comment: '麻烦查收一下',
    );
    expect(res1.sent, 2);
    expect(res1.skipped, isEmpty);

    final toC = a.history(c.me);
    expect(toC, hasLength(3));
    expect(toC[0]['kind'], 'file');
    expect(toC[0]['body'], '方案.docx');
    expect(a.transfers.present(toC[0]), isTrue);
    expect(
      await a.transfers.local(a.transfers.key(toC[0])).readAsBytes(),
      fileBytes,
    );
    expect(toC[1]['body'], '第一条文字');
    expect(toC[2]['body'], '麻烦查收一下');

    // 合并转发多条消息
    final res2 = await a.forwardMessages([c.me], msgs, merged: true);
    expect(res2.sent, 1);
    final digestMsg = a.history(c.me).last;
    expect(digestMsg['kind'], 'text');
    expect(digestMsg['body'], contains('[Forwarded Chat History]'));
    expect(digestMsg['body'], contains('第一条文字'));
    expect(digestMsg['body'], contains('[File] 方案.docx'));
  });
}
