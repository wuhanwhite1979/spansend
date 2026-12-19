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
    mqttUrl.dispose();
    mqttUser.dispose();
    mqttPass.dispose();
    turnUrls.dispose();
    turnUser.dispose();
    turnPass.dispose();
    configToken.dispose();
    super.dispose();
  }

  void applyToken(String raw) {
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
      toast('Config imported — tap Save & Reconnect to apply');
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
      applyToken(code);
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

  Future<void> save({bool resetAll = false}) async {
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
      if (!mounted) return;
      Navigator.pop(context);
      toast(
        resetAll
            ? 'Reset to default public signaling'
            : 'Server & Relay settings saved',
      );
    } on FormatException catch (e) {
      toast(e.message);
    } catch (_) {
      toast('Check TURN URL format (e.g. turns:<host>:443?transport=tcp)');
    }
    if (mounted) setState(() => busy = false);
  }

  @override
  Widget build(BuildContext context) {
    final hasCustomMqtt = widget.social?.hasCustomBroker == true;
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
                                hasCustomMqtt || turnConfigured
                                    ? 'Custom Server / Relay Active'
                                    : 'Default Public Signaling Active',
                                style: bold(15, indigoDark),
                              ),
                            ),
                          ],
                        ),
                        gap(6),
                        Text(
                          'Direct LAN/P2P transfers are always free and unlimited. '
                          'Configure your own Docker server or paste a Pro Relay token for full-speed 443 TLS traversal on corporate/5G networks.',
                          style: type(12.5, color: muted).copyWith(height: 1.5),
                        ),
                        gap(10),
                        Wrap(
                          spacing: 8,
                          runSpacing: 8,
                          children: [
                            OutlinedButton.icon(
                              onPressed: () => showProRelaySheet(context),
                              icon: const Icon(
                                Icons.workspace_premium_rounded,
                                size: 17,
                              ),
                              label: const Text('Pro Relay Plans'),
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
                                  child: const Text('Import Token'),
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

void showProRelaySheet(BuildContext context) {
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
            Text('SpanSend Pro Relay', style: bold(20)),
            gap(6),
            Text(
              'Open-source & free on LAN or self-hosted Docker. Upgrade for zero-config global 443 TLS relay nodes.',
              style: type(13.5, color: muted).copyWith(height: 1.5),
            ),
            gap(16),
            _planTile(
              title: 'Free / Self-Hosted',
              price: '\$0',
              features:
                  '• Unlimited full-speed LAN / P2P transfers\n• Public MQTT fallback (small files)\n• Bring your own Docker MQTT + TURN server',
            ),
            gap(10),
            _planTile(
              title: 'Pro Relay (Personal)',
              price: '\$4.99/mo · \$39/yr',
              highlight: true,
              features:
                  '• Dedicated global 443 TLS TURN + MQTT nodes\n• Works behind strict corporate / 5G firewalls\n• Instant MC-CFG activation across Android & Web/Safari',
            ),
            gap(10),
            _planTile(
              title: 'Team Self-Hosted License',
              price: '\$299/yr',
              features:
                  '• Private cluster deployment & custom branding\n• Seat control & instant member offboarding\n• Priority email support',
            ),
            gap(16),
            FilledButton(
              onPressed: () => Navigator.pop(c),
              style: FilledButton.styleFrom(
                minimumSize: const Size.fromHeight(46),
              ),
              child: const Text('Got it — Subscribe on SpanSend Web or Play'),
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
