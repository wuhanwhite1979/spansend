import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:spansend/content_policy.dart';
import 'package:spansend/direct.dart';
import 'package:spansend/main.dart';
import 'package:spansend/model.dart';
import 'package:spansend/social.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  test('MC-CFG token encodes and decodes MQTT auth + TURN settings cleanly', () {
    final token = encodeBridgeConfig(
      mqtt: 'wss://bridge.local:443/mqtt',
      mqttUser: 'alice',
      mqttPass: 's3cr3t!',
      turn: 'turns:bridge.local:5349?transport=tcp',
      turnUser: 'turnuser',
      turnPass: 'turnpass',
    );
    expect(token, startsWith('MC-CFG:'));
    final parsed = decodeBridgeConfig(token);
    expect(parsed['mqtt'], 'wss://bridge.local:443/mqtt');
    expect(parsed['mqttUser'], 'alice');
    expect(parsed['mqttPass'], 's3cr3t!');
    expect(parsed['turn'], 'turns:bridge.local:5349?transport=tcp');
    expect(parsed['turnUser'], 'turnuser');
    expect(parsed['turnPass'], 'turnpass');
    expect(() => decodeBridgeConfig('INVALID'), throwsFormatException);
  });

  test('Global edition disables keyword censorship and supports custom MQTT broker config', () async {
    expect(ContentPolicy.blocked('any normal text'), isFalse);
    final m = Social((_) {});
    await m.init(connect: false, initial: 'Alice');
    addTearDown(() async {
      m.dispose();
      await m.saving;
    });
    expect(m.hasCustomBroker, isFalse);
    m.updateBrokerConfig(
      url: 'wss://selfhosted.local:8084/mqtt',
      user: 'demo',
      pass: 'pw123',
    );
    expect(m.hasCustomBroker, isTrue);
    expect(m.mqttUrl, 'wss://selfhosted.local:8084/mqtt');
    expect(m.mqttUser, 'demo');
    expect(m.mqttPass, 'pw123');
    expect(
      () => m.updateBrokerConfig(url: 'http://bad.local', user: '', pass: ''),
      throwsFormatException,
    );

    // Verify reconnectAfterRelayChange rotates boot and drops MQTT relay fallback
    final oldBoot = m.net.boot;
    m.net.relayed.add('peer-test-id');
    expect(m.net.isRelayed('peer-test-id'), isTrue);
    m.reconnectAfterRelayChange();
    expect(m.net.boot, isNot(oldBoot));
    expect(m.net.isRelayed('peer-test-id'), isFalse);

    // Verify 10-minute Pro TURN trial activation and auto-revert cleanup
    final relayCalls = <Map<dynamic, dynamic>>[];
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(rtc, (call) async {
      if (call.method == 'relaySave') {
        relayCalls.add(Map<dynamic, dynamic>.from(call.arguments as Map));
        return true;
      }
      return null;
    });
    addTearDown(() => bus.setMockMethodCallHandler(rtc, null));
    m.trialTurnFetcher = () async => {
      'ok': true,
      'turn': 'turns:relay.minicastai.com:5349?transport=tcp',
      'turnUser': '9999999999:trial_test',
      'turnPass': 'testpass==',
      'ttlSec': 600,
    };
    await m.startProTurnTrial();
    expect(m.isTrialTurnActive, isTrue);
    expect(m.trialTurnRemainingSec, greaterThan(500));
    expect(relayCalls.last['urls'], 'turns:relay.minicastai.com:5349?transport=tcp');

    await m.stopProTurnTrial(expired: true);
    expect(m.isTrialTurnActive, isFalse);
    expect(m.trialTurnRemainingSec, 0);
    expect(relayCalls.last['urls'], '');
  });

  testWidgets('Global Hub uses 3-tab English layout without Moments and opens Server & Relay', (t) async {
    final bus = TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;
    bus.setMockMethodCallHandler(
      rtc,
      (call) async => call.method == 'relayInfo' ? <String, String>{} : null,
    );
    addTearDown(() => bus.setMockMethodCallHandler(rtc, null));

    final social = Social((_) {});
    final local = LotusModel((_) {});
    await t.runAsync(() async {
      await social.init(connect: false, initial: 'Alice');
      social.lookupTest = (_, _) async => {};
      await social.register('Alice01', 'Alice', '', '');
    });
    addTearDown(() {
      social.dispose();
      local.dispose();
    });

    await t.pumpWidget(Lotus(local, social: social));
    await t.pump(const Duration(milliseconds: 300));

    expect(find.byKey(const ValueKey('tab:Chats')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab:Contacts')), findsOneWidget);
    expect(find.byKey(const ValueKey('tab:Me')), findsOneWidget);
    expect(find.text('Moments'), findsNothing);
    expect(find.text('朋友圈'), findsNothing);

    await t.tap(find.byKey(const ValueKey('tab:Me')));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('Server & Relay (MQTT / TURN)'), findsOneWidget);
    expect(find.text('Upgrade to Pro Relay'), findsOneWidget);

    await t.tap(find.text('Server & Relay (MQTT / TURN)'));
    await t.pump();
    await t.pump(const Duration(milliseconds: 500));
    expect(find.text('Server & Relay'), findsOneWidget);
    expect(find.text('QUICK IMPORT (PRO RELAY / SELF-HOSTED)'), findsOneWidget);
    final listFinder = find.descendant(
      of: find.byType(CallNetwork),
      matching: find.byType(ListView),
    );
    await t.drag(listFinder, const Offset(0, -400));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('MQTT SIGNALING & ENCRYPTED RELAY'), findsOneWidget);
    await t.drag(listFinder, const Offset(0, -500));
    await t.pump(const Duration(milliseconds: 300));
    expect(find.text('WEBRTC TURN RELAY (OPTIONAL)'), findsOneWidget);
    await t.pumpWidget(const SizedBox());
    await t.pump();
  });
}
