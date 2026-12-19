part of 'main.dart';

Future<void> setBackground(Social m, bool value) async {
  final a = m.alerts;
  a.prompted = true;
  if (value && !a.permitted) await a.invoke<bool>('request');
  if (m.dead) return;
  a.background = value;
  m.change();
  await a.sync();
  if (value && !a.permitted) toast('Enable notification permission in Settings');
  m.change(false);
}

class ReminderPage extends StatelessWidget {
  final Social m;
  const ReminderPage(this.m, {super.key});
  Alerts get a => m.alerts;

  Future<void> diagnosis(BuildContext context) async {
    final exit = await a.invoke<String>('diagnosis');
    if (!context.mounted || m.dead) return;
    final count = m.queue.length;
    await showDialog<void>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Diagnostics'),
        content: SingleChildScrollView(
          child: SelectableText(
            'SpanSend Global 1.0.1 · Build 2\n'
            'Signaling: ${m.net.online ? "Online" : "Offline"} (${m.hasCustomBroker ? m.mqttUrl : "relay.minicastai.com"})\n'
            'Peers Responding: ${m.net.responding}  Negotiating: ${m.net.sessions.length - m.net.live.length}\n'
            'Direct P2P: ${m.net.live.length}  Encrypted Relay: ${m.net.relayed.length}  Queued: $count\n'
            'Last Call: ${m.callStatus}\n'
            'Background Service: ${a.running ? "Running" : "Stopped"}\n\n'
            '${exit ?? "No exit logs"}',
            style: type(14),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(ctx),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> powerSettings() async {
    if (!a.powerAsked) {
      a.powerAsked = true;
      m.change();
    }
    final opened = await a.invoke<bool>('power', {'automatic': false});
    if (opened != true && !m.dead) {
      toast('Open Android App Settings → Battery → Unrestricted for SpanSend');
    }
  }

  Future<void> choose(
    BuildContext context,
    String kind,
    String title,
    int old,
    ValueChanged<int> update,
  ) async {
    final names = kind == 'call' ? ringNames : toneNames;
    var choice = old;
    final selected = await showModalBottomSheet<int>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: white,
      builder: (sheet) => SafeArea(
        child: StatefulBuilder(
          builder: (c, refresh) => SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(18, 0, 18, 14),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Row(
                  children: [
                    space(10),
                    Expanded(child: Text(title, style: bold(19))),
                    TextButton(
                      onPressed: () => Navigator.pop(sheet, choice),
                      child: Text('Done', style: bold(16, jade)),
                    ),
                  ],
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(10, 0, 10, 16),
                  child: Text('Tap to preview, then tap Done to save', style: type(13, color: muted)),
                ),
                for (int i = 0; i <= names.length; i++)
                  Builder(
                    builder: (_) {
                      final value = i == names.length ? -1 : i;
                      final checked = choice == value;
                      return Padding(
                        padding: const EdgeInsets.only(bottom: 4),
                        child: Material(
                          color: checked ? mint : white,
                          borderRadius: rounded(14),
                          child: ListTile(
                            shape: RoundedRectangleBorder(
                              borderRadius: rounded(14),
                            ),
                            leading: Icon(
                              value < 0
                                  ? Icons.volume_off_rounded
                                  : Icons.graphic_eq_rounded,
                              color: checked ? jade : muted,
                            ),
                            title: Text(
                              value < 0 ? 'Silent' : names[value],
                              style: bold(16, checked ? jade : ink),
                            ),
                            trailing: checked
                                ? const Icon(
                                    Icons.check_circle_rounded,
                                    color: jade,
                                  )
                                : null,
                            onTap: () {
                              refresh(() => choice = value);
                              if (!m.quiet) a.preview(kind, value);
                            },
                          ),
                        ),
                      );
                    },
                  ),
                if (kind == 'friend' && a.voice)
                  Padding(
                    padding: const EdgeInsets.all(10),
                    child: Text(
                      'Voice announcement is enabled; choosing Silent plays voice only.',
                      style: type(13, color: muted),
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
    a.invoke<void>('stopPreview');
    if (selected != null && !m.dead) {
      update(selected);
      m.change();
    }
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: m,
    builder: (c, _) {
      Widget toggle(
        IconData icon,
        String title,
        bool value,
        ValueChanged<bool> update, {
        String? detail,
        Color color = jade,
      }) => tile(
        icon,
        title,
        () => update(!value),
        detail: detail,
        color: color,
        trailing: Switch.adaptive(
          value: value,
          onChanged: update,
          activeTrackColor: jade,
        ),
      );
      Widget tone(
        IconData icon,
        Color color,
        String label,
        String kind,
        int value,
        ValueChanged<int> update,
      ) => tile(
        icon,
        label,
        () => choose(c, kind, label, value, update),
        color: color,
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(
              value < 0
                  ? 'Silent'
                  : (kind == 'call' ? ringNames : toneNames)[value],
              style: type(14, color: muted),
            ),
            space(4),
            const Icon(Icons.chevron_right_rounded, size: 19, color: muted),
          ],
        ),
      );
      const divider = Divider(indent: 68);
      return Scaffold(
        appBar: AppBar(title: const Text('Settings')),
        body: bounded(
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 0, 16, 26),
            children: [
              caption('NETWORK & RELAY'),
              section([
                tile(
                  Icons.dns_rounded,
                  'Server & Relay (MQTT / TURN)',
                  () => page<void>(c, CallNetwork(social: m)),
                  color: jade,
                  detail: m.hasCustomBroker
                      ? m.mqttUrl
                      : 'Default relay.minicastai.com',
                ),
                divider,
                tile(
                  Icons.monitor_heart_outlined,
                  'Connection Diagnostics',
                  () => diagnosis(c),
                  color: ocean,
                  detail: 'Inspect signaling, P2P & relay status',
                ),
              ]),
              caption('BACKGROUND & NOTIFICATIONS'),
              section([
                toggle(
                  Icons.notifications_active_rounded,
                  'Background Sync',
                  a.background,
                  (v) => setBackground(m, v),
                  detail: !a.background
                      ? 'Keep active on both devices for background messages'
                      : a.running
                      ? (m.net.online || m.net.live.isNotEmpty
                            ? 'Service running'
                            : 'Reconnecting…')
                      : 'Check notification & battery settings',
                ),
                if (a.background) ...[
                  divider,
                  toggle(
                    Icons.lock_outline_rounded,
                    'Private Lock-Screen Alerts',
                    a.lock,
                    (v) {
                      a.lock = v;
                      m.change();
                    },
                    detail: 'Hide sender name and message preview',
                    color: ocean,
                  ),
                ],
                divider,
                tile(
                  Icons.tune_rounded,
                  'System Notification Settings',
                  () => a.invoke<void>('settings'),
                  color: ocean,
                ),
                divider,
                tile(
                  Icons.battery_charging_full_rounded,
                  'Battery Optimization',
                  powerSettings,
                  color: a.powerRestricted || a.powerAllowed == false
                      ? apricot
                      : jade,
                  detail: a.powerAllowed == true
                      ? 'Unrestricted background activity allowed'
                      : 'Allow unrestricted background running',
                ),
              ]),
              caption('SOUNDS'),
              section([
                tone(
                  Icons.chat_bubble_rounded,
                  jade,
                  'Message Tone',
                  'chat',
                  a.chat,
                  (v) => a.chat = v,
                ),
                divider,
                tone(
                  Icons.person_add_alt_1_rounded,
                  iris,
                  'Friend Request Tone',
                  'friend',
                  a.friend,
                  (v) => a.friend = v,
                ),
                divider,
                tone(
                  Icons.phone_in_talk_rounded,
                  ocean,
                  'Call Ringtone',
                  'call',
                  a.ring,
                  (v) => a.ring = v,
                ),
              ]),
              gap(14),
              section([
                toggle(
                  Icons.record_voice_over_rounded,
                  'Voice Request Announcement',
                  a.voice,
                  (v) {
                    a.voice = v;
                    m.change();
                    if (v && !m.quiet) a.preview('friend', a.friend);
                  },
                  color: apricot,
                  detail: 'Announce incoming friend requests',
                ),
                divider,
                toggle(Icons.volume_up_rounded, 'In-App Sounds', a.front, (v) {
                  a.front = v;
                  m.change();
                }, detail: 'Play message & request tones while open'),
              ]),
              gap(14),
              if (a.running && a.permitted)
                OutlinedButton.icon(
                  icon: const Icon(Icons.notifications_none_rounded),
                  label: const Text('Send Test Notification'),
                  onPressed: () async {
                    final ok = await a.test();
                    if (ok != true) toast('Check system notification settings');
                  },
                ),
              Padding(
                padding: const EdgeInsets.fromLTRB(5, 8, 5, 10),
                child: Text(
                  'Sounds follow system volume and Do Not Disturb. Background sync keeps a persistent notification.',
                  style: type(12, color: muted).copyWith(height: 1.6),
                ),
              ),
            ],
          ),
        ),
      );
    },
  );
}
