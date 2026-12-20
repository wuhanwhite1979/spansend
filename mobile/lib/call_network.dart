part of 'main.dart';

/// Unified Server & Relay configuration page (MQTT broker with optional auth +
/// WebRTC TURN relay + one-tap MC-CFG import/export + Pro Relay upgrade info).
class CallNetwork extends StatefulWidget {
  final Social? social;
  const CallNetwork({super.key, this.social});
  @override
  State<CallNetwork> createState() => _CallNetworkState();
}

class _CallNetworkState extends State<CallNetwork> {
  final mqttUrl = TextEditingController(),
      mqttUser = TextEditingController(),
      mqttPass = TextEditingController(),
      turnUrls = TextEditingController(),
      turnUser = TextEditingController(),
      turnPass = TextEditingController(),
      configToken = TextEditingController();
  bool busy = true, turnConfigured = false;
  Timer? _trialTicker;

  String _fmtCountdown(int sec) {
    final s = sec < 0 ? 0 : sec;
    final mm = (s ~/ 60).toString().padLeft(2, '0');
    final ss = (s % 60).toString().padLeft(2, '0');
    return '$mm:$ss';
  }

  @override
  void initState() {
    super.initState();
    final m = widget.social;
    if (m != null) {
      mqttUrl.text = m.mqttUrl;
      mqttUser.text = m.mqttUser;
      mqttPass.text = m.mqttPass;
    }
    load();
    _trialTicker = Timer.periodic(const Duration(seconds: 1), (_) {
      if (mounted && widget.social?.isTrialTurnActive == true) {
        setState(() {});
      }
    });
  }

  Future<void> load() async {
    try {
      final info = await rtc.invokeMapMethod<String, String>('relayInfo');
      if (!mounted) return;
      turnUrls.text = info?['urls'] ?? '';
      turnUser.text = info?['user'] ?? '';
      turnConfigured = turnUrls.text.isNotEmpty;
    } catch (_) {
      // Non-Android / unit tests
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  void dispose() {
    _trialTicker?.cancel();
    mqttUrl.dispose();
    mqttUser.dispose();
    mqttPass.dispose();
    turnUrls.dispose();
    turnUser.dispose();
    turnPass.dispose();
    configToken.dispose();
    super.dispose();
  }

  Future<void> applyToken(String raw) async {
    try {
      final cfg = decodeBridgeConfig(raw);
      setState(() {
        if (cfg['mqtt'] is String) mqttUrl.text = (cfg['mqtt'] as String).trim();
        if (cfg['mqttUser'] is String) {
          mqttUser.text = (cfg['mqttUser'] as String).trim();
        }
        if (cfg['mqttPass'] is String) {
          mqttPass.text = cfg['mqttPass'] as String;
        }
        if (cfg['turn'] is String) {
          turnUrls.text = (cfg['turn'] as String).trim();
        }
        if (cfg['turnUser'] is String) {
          turnUser.text = (cfg['turnUser'] as String).trim();
        }
        if (cfg['turnPass'] is String) {
          turnPass.text = cfg['turnPass'] as String;
        }
      });
      await save(fromToken: true);
    } on FormatException catch (e) {
      toast(e.message);
    } catch (_) {
      toast('Invalid MC-CFG config token');
    }
  }

  Future<void> scanConfigQr() async {
    try {
      final code = await native.invokeMethod<String>('scan');
      if (code == null || !mounted) return;
      configToken.text = code.trim();
      await applyToken(code);
    } catch (_) {
      toast('QR scanner unavailable');
    }
  }

  Future<void> exportConfigToken() async {
    final token = encodeBridgeConfig(
      mqtt: mqttUrl.text,
      mqttUser: mqttUser.text,
      mqttPass: mqttPass.text,
      turn: turnUrls.text,
      turnUser: turnUser.text,
      turnPass: turnPass.text,
    );
    await copy(token);
    toast('Copied MC-CFG token (paste into SpanSend Web or another phone)');
  }

  Future<void> save({bool resetAll = false, bool fromToken = false}) async {
    if (busy) return;
    final cleanTurn = resetAll ? '' : turnUrls.text.trim();
    if (cleanTurn.isNotEmpty &&
        (turnUser.text.trim().isEmpty ||
            (!turnConfigured && turnPass.text.isEmpty))) {
      toast('Enter TURN URL, username, and password');
      return;
    }
    setState(() => busy = true);
    try {
      final m = widget.social;
      m?.clearTrialTurnFlag();
      if (m != null) {
        m.updateBrokerConfig(
          url: resetAll ? '' : mqttUrl.text.trim(),
          user: resetAll ? '' : mqttUser.text.trim(),
          pass: resetAll ? '' : mqttPass.text,
        );
      }
      try {
        final ok = await rtc.invokeMethod<bool>('relaySave', {
          'urls': cleanTurn,
          'user': resetAll ? '' : turnUser.text.trim(),
          'password': resetAll ? '' : turnPass.text,
        });
        if (ok != true) throw const FormatException('Invalid TURN settings');
      } on MissingPluginException {
        // Non-Android / unit test environment
      }
      m?.reconnectAfterRelayChange();
      if (!mounted) return;
      Navigator.pop(context);
      toast(
        resetAll
            ? 'Reset to default signaling — reconnecting…'
            : fromToken
            ? 'MC-CFG token applied — reconnecting via WebRTC…'
            : 'Server & Relay saved — reconnecting via WebRTC…',
      );
    } on FormatException catch (e) {
      toast(e.message);
    } catch (_) {
      toast('Check TURN URL format (e.g. turns:relay.minicastai.com:5349?transport=tcp)');
    }
    if (mounted) setState(() => busy = false);
  }

  Future<void> _toggleTrial() async {
    final m = widget.social;
    if (m == null || busy) return;
    if (m.isTrialTurnActive) {
      setState(() => busy = true);
      await m.stopProTurnTrial();
      if (mounted) await load();
      return;
    }
    if (turnConfigured) {
      toast('You already have a custom or Pro TURN relay configured');
      return;
    }
    setState(() => busy = true);
    try {
      await m.startProTurnTrial();
      if (mounted) await load();
    } on FormatException catch (e) {
      toast(e.message);
      if (mounted) setState(() => busy = false);
    } catch (_) {
      toast('Could not start 10-minute Pro TURN trial');
      if (mounted) setState(() => busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final m = widget.social;
    final hasCustomMqtt = m?.hasCustomBroker == true;
    final trialActive = m?.isTrialTurnActive == true;
    final trialRem = trialActive ? _fmtCountdown(m!.trialTurnRemainingSec) : '';
    return Scaffold(
      appBar: AppBar(title: const Text('Server & Relay')),
      body: bounded(
        busy
            ? Center(child: busyIcon())
            : ListView(
                padding: const EdgeInsets.fromLTRB(16, 8, 16, 30),
                children: [
                  Container(
                    padding: const EdgeInsets.all(16),
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xfff0fdfa), Color(0xfff8fafc)],
                      ),
                      borderRadius: rounded(16),
                      border: Border.all(color: const Color(0xff99f6e4)),
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Row(
                          children: [
                            const Icon(Icons.bolt_rounded, color: jade),
                            space(6),
                            Expanded(
                              child: Text(
                                trialActive
                                    ? 'Pro TURN Trial Active · $trialRem left'
                                    : hasCustomMqtt || turnConfigured
                                    ? 'Custom Server / Relay Active'
                                    : 'Default Public Signaling Active',
                                style: bold(15, indigoDark),
                              ),
                            ),
                          ],
                        ),
                        gap(6),
                        Text(
                          trialActive
                              ? 'Your 10-minute managed TLS TURN trial is running. It automatically reverts to standard mode when time expires.'
                              : 'Direct LAN/P2P transfers are always free and unlimited. '
                                'Try managed TLS TURN free for 10 minutes (no card), self-host with Docker, or paste a Pro Relay token.',
                          style: type(12.5, color: muted).copyWith(height: 1.5),
                        ),
                        gap(10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            if (m != null && (!turnConfigured || trialActive))
                              FilledButton.icon(
                                onPressed: _toggleTrial,
                                icon: Icon(
                                  trialActive ? Icons.stop_rounded : Icons.bolt_rounded,
                                  size: 17,
                                ),
                                label: Text(
                                  trialActive
                                      ? 'Stop Trial ($trialRem)'
                                      : 'Try Pro TURN Free (10m)',
                                ),
                              ),
                            OutlinedButton.icon(
                              onPressed: () => showProRelaySheet(context, social: m),
                              icon: const Icon(
                                Icons.workspace_premium_rounded,
                                size: 17,
                              ),
                              label: const Text('Early Bird Plans'),
                            ),
                            OutlinedButton.icon(
                              onPressed: exportConfigToken,
                              icon: const Icon(Icons.share_rounded, size: 17),
                              label: const Text('Copy MC-CFG'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ),
                  caption('QUICK IMPORT (PRO RELAY / SELF-HOSTED)'),
                  section([
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: configToken,
                            autocorrect: false,
                            enableSuggestions: false,
                            minLines: 1,
                            maxLines: 3,
                            decoration: const InputDecoration(
                              hintText: 'Paste MC-CFG:... config token',
                            ),
                          ),
                          gap(10),
                          Row(
                            children: [
                              Expanded(
                                child: OutlinedButton.icon(
                                  onPressed: scanConfigQr,
                                  icon: const Icon(
                                    Icons.qr_code_scanner_rounded,
                                    size: 18,
                                  ),
                                  label: const Text('Scan QR'),
                                ),
                              ),
                              space(10),
                              Expanded(
                                child: FilledButton(
                                  onPressed: () =>
                                      applyToken(configToken.text),
                                  child: const Text('Apply'),
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ]),
                  caption('MQTT SIGNALING & ENCRYPTED RELAY'),
                  section([
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: mqttUrl,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'Custom MQTT URL (optional)',
                              hintText: 'wss://<your-server>/mqtt',
                              helperText:
                                  'Leave blank for default relay.minicastai.com. Supports wss://, ws://, mqtts://, mqtt://',
                              helperMaxLines: 2,
                            ),
                          ),
                          gap(12),
                          TextField(
                            controller: mqttUser,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'MQTT Username (optional)',
                            ),
                          ),
                          gap(12),
                          TextField(
                            controller: mqttPass,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: const InputDecoration(
                              labelText: 'MQTT Password (optional)',
                            ),
                          ),
                        ],
                      ),
                    ),
                  ]),
                  caption('WEBRTC TURN RELAY (OPTIONAL)'),
                  section([
                    Padding(
                      padding: const EdgeInsets.all(14),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            controller: turnUrls,
                            autocorrect: false,
                            enableSuggestions: false,
                            minLines: 2,
                            maxLines: 5,
                            decoration: const InputDecoration(
                              labelText: 'TURN Server URLs (one per line)',
                              hintText: 'turns:<your-server>:443?transport=tcp',
                            ),
                          ),
                          gap(12),
                          TextField(
                            controller: turnUser,
                            autocorrect: false,
                            decoration: const InputDecoration(
                              labelText: 'TURN Username',
                            ),
                          ),
                          gap(12),
                          TextField(
                            controller: turnPass,
                            obscureText: true,
                            autocorrect: false,
                            enableSuggestions: false,
                            decoration: InputDecoration(
                              labelText: turnConfigured
                                  ? 'TURN Password (leave blank to keep)'
                                  : 'TURN Password',
                            ),
                          ),
                          gap(8),
                          Text(
                            'Stored locally in AndroidKeyStore. Used only when direct P2P hole-punching is blocked.',
                            style: type(12, color: muted),
                          ),
                        ],
                      ),
                    ),
                  ]),
                  gap(20),
                  FilledButton(
                    onPressed: () => save(),
                    style: FilledButton.styleFrom(
                      minimumSize: const Size.fromHeight(48),
                    ),
                    child: const Text('Save & Reconnect'),
                  ),
                  if (hasCustomMqtt || turnConfigured) ...[
                    gap(8),
                    TextButton(
                      onPressed: () => save(resetAll: true),
                      child: const Text('Reset to Default Public Servers'),
                    ),
                  ],
                ],
              ),
      ),
    );
  }
}

void showProRelaySheet(BuildContext context, {Social? social}) {
  showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: white,
    builder: (c) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(20, 4, 20, 24),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('SpanSend Pro Relay · Early Bird', style: bold(20)),
            gap(6),
            Text(
              'Open-source & free on LAN or self-hosted Docker. Try managed TLS TURN free for 10 minutes, or lock Founding Member Early Bird pricing (first 200 users).',
              style: type(13.5, color: muted).copyWith(height: 1.5),
            ),
            gap(16),
            _planTile(
              title: 'Free / Self-Hosted',
              price: '\$0',
              features:
                  '• Unlimited full-speed LAN / P2P transfers\n• Daily 10-minute free Pro TURN trial (no card)\n• Public MQTT fallback + Docker self-hosting',
            ),
            gap(10),
            _planTile(
              title: 'Pro Relay (Founding Early Bird)',
              price: '\$19/yr · \$2.99/mo',
              highlight: true,
              features:
                  '• First 200 Founding Members lock this rate forever (reg. \$39/yr · \$4.99/mo)\n• Managed TLS TURN + dedicated MQTT relay (Singapore · expanding to US/EU)\n• Instant MC-CFG activation across Android & Web/Safari',
            ),
            gap(10),
            _planTile(
              title: 'Team Self-Hosted License',
              price: '\$99/yr (reg. \$299)',
              features:
                  '• Early Bird private cluster & custom branding\n• Seat control & instant member offboarding\n• Priority email support',
            ),
            gap(16),
            if (social != null) ...[
              FilledButton.icon(
                onPressed: () async {
                  Navigator.pop(c);
                  if (social.isTrialTurnActive) {
                    await social.stopProTurnTrial();
                    return;
                  }
                  try {
                    await social.startProTurnTrial();
                  } on FormatException catch (e) {
                    toast(e.message);
                  } catch (_) {
                    toast('Could not start 10-minute Pro TURN trial');
                  }
                },
                icon: Icon(
                  social.isTrialTurnActive ? Icons.stop_rounded : Icons.bolt_rounded,
                ),
                style: FilledButton.styleFrom(
                  minimumSize: const Size.fromHeight(46),
                ),
                label: Text(
                  social.isTrialTurnActive
                      ? 'Stop Active Pro TURN Trial'
                      : 'Try Pro TURN Free (10 min · No Card)',
                ),
              ),
              gap(8),
            ],
            OutlinedButton(
              onPressed: () => Navigator.pop(c),
              style: OutlinedButton.styleFrom(
                minimumSize: const Size.fromHeight(44),
              ),
              child: const Text('Subscribe at spansend.minicastai.com'),
            ),
          ],
        ),
      ),
    ),
  );
}

Widget _planTile({
  required String title,
  required String price,
  required String features,
  bool highlight = false,
}) => Container(
  padding: const EdgeInsets.all(14),
  decoration: BoxDecoration(
    color: highlight ? mint : canvas,
    borderRadius: rounded(14),
    border: Border.all(color: highlight ? jade : line, width: highlight ? 1.5 : 1),
  ),
  child: Column(
    crossAxisAlignment: CrossAxisAlignment.start,
    children: [
      Row(
        children: [
          Expanded(child: Text(title, style: bold(15, highlight ? indigoDark : ink))),
          Text(price, style: bold(14, highlight ? jade : ink)),
        ],
      ),
      gap(6),
      Text(features, style: type(12.5, color: muted).copyWith(height: 1.55)),
    ],
  ),
);
