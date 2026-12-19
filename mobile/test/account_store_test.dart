import 'dart:convert';
import 'dart:io';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/account_store.dart';
import 'package:spansend/lan.dart';
import 'package:spansend/signal.dart';
import 'package:spansend/social.dart';

void main() {
  final bus =
      TestWidgetsFlutterBinding.ensureInitialized().defaultBinaryMessenger;
  late Directory dir;
  late File json;
  late String? stored;
  final calls = <String>[];
  const envelope = 'mocked-platform-result';
  const vault = AccountStore(accountChannel);
  setUp(() async {
    dir = await Directory.systemTemp.createTemp('lotus-migration-');
    json = File('${dir.path}/social2.json');
    stored = null;
    calls.clear();
    bus.setMockMethodCallHandler(accountChannel, (call) async {
      calls.add(call.method);
      if (call.method == 'seal') {
        stored = call.arguments;
        return envelope;
      }
      if (call.method == 'open' &&
          call.arguments == envelope &&
          stored != null) {
        return stored;
      }
      throw PlatformException(code: 'ACCOUNT');
    });
  });
  tearDown(() async {
    bus.setMockMethodCallHandler(accountChannel, null);
    await dir.delete(recursive: true);
  });

  Future<Social> start({bool restore = false}) async {
    final client = Social(fail, accountStore: vault);
    await client.init(dir: dir.path, connect: false, restoreInbox: restore);
    addTearDown(() async {
      client.dispose();
      await client.saving;
    });
    return client;
  }

  test('旧账号原地迁移保留公钥；后续发送、写入和重连只用封装的密钥', () async {
    final id = await Identity.create();
    await json.writeAsString(
      jsonEncode({
        'seed': id.seed,
        'name': '听雨',
        'account': 'Lotus2026',
        'region': '许昌',
        'gender': '保密',
        'alerts': {'asked': true, 'background': true},
      }),
    );
    final m = await start();
    expect(m.me, id.id);
    expect(m.account, 'Lotus2026');
    final friend = (await Identity.create()).id;
    m.friends[friend] = '小荷';
    m.chat(friend, '早上好');
    m.chat(friend, '晚上好');
    await m.save();
    expect(calls, ['seal']);
    final data = await json.readAsString();
    expect(data, isNot(contains(id.seed)));
    expect(jsonDecode(data)['seed'], isNull);
    expect(jsonDecode(data)['sealedSeed'], envelope);
    final restored = await start(restore: true);
    expect(restored.me, id.id);
    expect(restored.history(friend), hasLength(2));
    expect(restored.queue, hasLength(2));
    expect(calls, ['seal', 'open']);
  });

  test('新注册确认封装密钥落盘；密钥失效时中止而非覆盖身份', () async {
    final m = await start();
    await m.register('Test88', '小满', '许昌', '保密');
    final data = await json.readAsString();
    expect(data, isNot(contains(m.identity.seed)));
    expect(m.registered, true);
    stored = null;
    await expectLater(start(), throwsA(isA<PlatformException>()));
    expect(await json.readAsString(), data);
    expect(calls, ['seal', 'open']);
  });

  test('拒绝丢失密钥、混用明文与密文、或加密失败后退回明文存储', () async {
    final raw = secret(32);
    for (final value in <Obj>[
      {},
      {'seed': '错误'},
      {'sealedSeed': envelope, 'seed': raw},
    ]) {
      await json.writeAsString(jsonEncode(value));
      await expectLater(start(), throwsStateError);
      expect(jsonDecode(await json.readAsString()), value);
    }
    bus.setMockMethodCallHandler(accountChannel, (call) async => null);
    final old = jsonEncode({'seed': raw});
    await json.writeAsString(old);
    await expectLater(start(), throwsStateError);
    expect(await json.readAsString(), old);
    expect(calls, isEmpty);
  });
}
