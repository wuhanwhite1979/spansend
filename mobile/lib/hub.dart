part of 'main.dart';

Future<String?> inputBox(
  BuildContext c,
  String title,
  String prompt, {
  String initial = '',
  int limit = 18,
  String ok = 'OK',
}) async {
  String value = initial;
  final field = GlobalKey<FormFieldState<String>>();
  return showDialog<String>(
    context: c,
    builder: (c) => AlertDialog(
      scrollable: true,
      title: Text(title, style: bold(20)),
      content: TextFormField(
        key: field,
        validator: (s) =>
            ContentPolicy.blocked(s ?? '') ? ContentPolicy.notice : null,
        autofocus: true,
        initialValue: initial,
        onChanged: (s) => value = s,
        maxLength: limit,
        minLines: 1,
        maxLines: limit > 40 ? 3 : 1,
        decoration: InputDecoration(hintText: prompt),
      ),
      actions: [
        TextButton(onPressed: () => Navigator.pop(c), child: const Text('Cancel')),
        FilledButton(
          onPressed: () {
            if (field.currentState!.validate()) Navigator.pop(c, value.trim());
          },
          child: Text(ok),
        ),
      ],
    ),
  );
}

bool attempt(void Function() f) {
  try {
    f();
    return true;
  } on FormatException catch (e) {
    toast(e.message);
    return false;
  }
}

Widget tile(
  IconData icon,
  String title,
  VoidCallback action, {
  String? detail,
  Widget? trailing,
  Color color = jade,
}) => ListTile(
  onTap: action,
  leading: glyph(icon, color),
  title: Text(title, style: bold(15)),
  subtitle: detail == null ? null : Text(detail, style: type(12, color: muted)),
  trailing:
      trailing ??
      const Icon(Icons.chevron_right_rounded, color: muted, size: 20),
);
Widget section(List<Widget> kids) => Container(
  decoration: BoxDecoration(
    color: white,
    borderRadius: rounded(16),
    border: Border.all(color: line.withValues(alpha: .7)),
    boxShadow: const [
      BoxShadow(color: Color(0x0a0f172a), blurRadius: 8, offset: Offset(0, 2)),
    ],
  ),
  clipBehavior: Clip.antiAlias,
  child: Material(color: Colors.transparent, child: Column(children: kids)),
);
Widget caption(String text) => Padding(
  padding: const EdgeInsets.fromLTRB(5, 19, 4, 10),
  child: Text(text, style: bold(13, muted)),
);
Future<T?> page<T>(BuildContext c, Widget child) =>
    Navigator.push<T>(c, MaterialPageRoute(builder: (_) => child));

Future<void> openChat(BuildContext c, Social m, String key) async {
  m.active = key;
  m.readChat(key);
  if (m.friends.containsKey(key)) m.net.warm(key);
  m.change(false);
  await page<void>(c, ChatPage(m, key));
  if (m.active == key) m.active = null;
}

Widget glyph(IconData icon, [Color color = jade]) => Container(
  width: 38,
  height: 38,
  decoration: panel(Color.lerp(white, color, .12)!, 12),
  child: Icon(icon, size: 21, color: color),
);
const iris = Color(0xff58579b),
    apricot = Color(0xfff59e0b),
    ocean = Color(0xff3b82f6);

class Hub extends StatefulWidget {
  final Social m;
  final LotusModel local;
  const Hub(this.m, this.local, {super.key});
  @override
  State<Hub> createState() => _HubState();
}

class _HubState extends State<Hub> with WidgetsBindingObserver {
  Social get m => widget.m;
  int index = 0;
  final filter = TextEditingController();
  String query = '';
  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    m.alerts.listen(onNative);
    if (WidgetsBinding.instance.lifecycleState == AppLifecycleState.resumed) {
      m.visible = true;
      m.backgrounded = false;
    }
  }

  final _backClock = Stopwatch();
  bool prepared = false, settingUp = false;
  bool get canAsk =>
      mounted &&
      m.visible &&
      m.caller == null &&
      m.active == null &&
      !m.recording &&
      m.alerts.background &&
      ModalRoute.of(context)?.isCurrent == true;

  Future<void> setupAlerts() async {
    if (!mounted || !m.registered || settingUp) return;
    settingUp = true;
    try {
      await refreshAlerts();
      if (!canAsk || !m.alerts.supported) return;
      final a = m.alerts;
      if (!a.prompted) {
        a.prompted = true;
        m.change();
        if (!a.permitted) {
          await a.invoke<bool>('request');
          if (!mounted) return;
          await a.sync();
          if (mounted) m.change(false);
        }
      }
      // Opening a vendor power manager may background the activity.
      // Only an explicit tap in Settings should launch another activity.
    } finally {
      settingUp = false;
    }
  }

  void onNative(String event) {
    if (!mounted) return;
    switch (event) {
      case 'maintain':
        if (!m.visible && m.alerts.background) m.maintainConnection();
      case 'network':
        if (m.net.enabled && m.registered) {
          m.routeChanged();
        }
      case 'started':
      case 'stopped':
      case 'failed':
        m.alerts.running = event == 'started' && m.alerts.background;
        m.change(false);
      case 'tap':
        if (m.visible) consumeAlert();
    }
  }

  Future<void> consumeAlert() async {
    final target = await m.alerts.invoke<String>('consume');
    if (!mounted || target == null || !m.registered) return;
    if (target == 'ongoing') {
      m.showCall(true);
      return;
    }
    if (m.caller != null && !m.minimized) return;
    if (target == 'requests') {
      Navigator.of(context).popUntil((r) => r.isFirst);
      m.alerts.clear('requests');
      page<void>(context, NewFriends(m));
    } else if (target.startsWith('chat:')) {
      final key = target.substring(5);
      if (!m.friends.containsKey(key) && !m.groups.containsKey(key)) return;
      if (m.active == key) {
        m.readChat(key);
        return;
      }
      Navigator.of(context).popUntil((r) => r.isFirst);
      openChat(context, m, key);
    }
  }

  Future<void> refreshAlerts() async {
    await consumeAlert();
    if (!mounted) return;
    if (m.visible && m.active != null && (m.caller == null || m.minimized)) {
      m.readChat(m.active!);
    }
    await m.alerts.sync();
    if (mounted) m.change(false);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    filter.dispose();
    m.alerts.listen(null);
    m.feedSeen = false;
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    m.visible = state == AppLifecycleState.resumed;
    m.backgrounded =
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached;
    if (m.visible) {
      _backClock.stop();
      if (m.net.enabled) m.net.box.maintain();
      m.pulse();
      if (m.registered) setupAlerts();
    }
    if (state == AppLifecycleState.paused && m.alerts.background) {
      m.maintainConnection();
    }
    if (state == AppLifecycleState.paused &&
        m.caller != null &&
        m.phase != '来电' &&
        !m.keepAudio &&
        !m.systemPip) {
      m.endCall();
    }
  }

  void rename(String s) {
    if (attempt(() => m.rename(s))) {
      widget.local.nickname = m.nick;
      widget.local.save();
    }
  }

  void add() => showAdd(context, m);
  Future<void> group() async {
    if (m.friends.isEmpty) {
      toast('Add a device or contact first');
      return;
    }
    final id = await chooseGroup(context, m);
    if (id != null && mounted) openChat(context, m, id);
  }

  bool menuOpen = false;
  void setMenu(bool open) {
    if (mounted && menuOpen != open) setState(() => menuOpen = open);
  }

  Widget menu() {
    PopupMenuItem<int> item(int i, IconData icon, String text, Color col) =>
        PopupMenuItem(
          value: i,
          height: 57,
          child: Row(
            children: [
              glyph(icon, col),
              space(13),
              Text(text, style: bold(15)),
            ],
          ),
        );
    return PopupMenuButton<int>(
      tooltip: 'More',
      position: PopupMenuPosition.under,
      offset: const Offset(0, 5),
      iconSize: 38,
      padding: const EdgeInsets.all(5),
      splashRadius: 24,
      onOpened: () => setMenu(true),
      onCanceled: () => setMenu(false),
      icon: AnimatedRotation(
        key: const ValueKey('quickAdd'),
        turns: menuOpen ? 0.125 : 0,
        duration: const Duration(milliseconds: 160),
        curve: Curves.easeOut,
        child: Container(
          width: 36,
          height: 36,
          alignment: Alignment.center,
          decoration: const BoxDecoration(
            shape: BoxShape.circle,
            color: surfaceContainer,
          ),
          child: const Icon(Icons.add_rounded, size: 22, color: ink),
        ),
      ),
      color: white,
      surfaceTintColor: white,
      elevation: 6,
      shadowColor: const Color(0x41122d3c),
      shape: RoundedRectangleBorder(borderRadius: rounded(20)),
      onSelected: (i) {
        setMenu(false);
        switch (i) {
          case 1:
            group();
          case 2:
            add();
          case 3:
            scanFriend(context, m);
        }
      },
      itemBuilder: (context) => [
        item(1, Icons.groups_rounded, 'New Group', iris),
        item(2, Icons.person_add_alt_1_rounded, 'Add Device / Contact', jade),
        item(3, Icons.qr_code_scanner_rounded, 'Scan QR Code', ocean),
      ],
    );
  }

  Widget search() => TextField(
    controller: filter,
    onChanged: (s) => setState(() => query = s.trim().toLowerCase()),
    decoration: InputDecoration(
      hintText: index == 0 ? 'Search devices, chats & files' : 'Search devices & groups',
      prefixIcon: const Icon(Icons.search_rounded, size: 20),
      fillColor: white,
      isDense: true,
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 11),
      enabledBorder: OutlineInputBorder(
        borderRadius: rounded(999),
        borderSide: const BorderSide(color: line),
      ),
      border: OutlineInputBorder(
        borderRadius: rounded(999),
        borderSide: const BorderSide(color: line),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: rounded(999),
        borderSide: const BorderSide(color: jade, width: 1.4),
      ),
      suffixIcon: query.isEmpty
          ? null
          : IconButton(
              onPressed: () {
                filter.clear();
                setState(() => query = '');
              },
              icon: const Icon(Icons.close, size: 18),
            ),
    ),
  );
  Widget row(String id, {bool contact = false}) {
    final g = m.groups.containsKey(id);
    final last = contact ? null : m.history(id).lastOrNull;
    final n = m.unread[id] ?? 0;
    final pin = m.pins.contains(id);
    final info = g
        ? '${m.groups[id]!['members'].length} members'
        : m.net.live.contains(id)
        ? 'Direct P2P'
        : m.net.isRelayed(id)
        ? 'Encrypted Relay'
        : 'Connecting…';
    String preview = info;
    if (!contact && last != null) {
      final prefix = last['from'] == m.me
          ? (m.pending(last['id']) > 0 ? '[Pending] ' : 'Me: ')
          : g
          ? '${m.allowed(last['from']) ? m.label(last['from']) : last['name']}: '
          : '';
      preview = prefix + summary(last).replaceAll('\n', ' ');
    }
    if (!g && !m.friends.containsKey(id)) preview = '[Removed] $preview';
    return ListTile(
      key: ValueKey('row:$id'),
      dense: true,
      titleAlignment: ListTileTitleAlignment.center,
      minTileHeight: 64,
      minVerticalPadding: 6,
      horizontalTitleGap: 12,
      contentPadding: const EdgeInsets.symmetric(horizontal: 14),
      onTap: () => openChat(context, m, id),
      onLongPress: () async {
        if (contact && !g) {
          await deleteContact(context, m, id);
          return;
        }
        if (pin) {
          m.pins.remove(id);
        } else {
          m.pins.add(id);
        }
        m.change();
        toast(pin ? 'Unpinned' : 'Pinned');
      },
      leading: g
          ? face(m, id, group: true, size: 44)
          : contactFace(
              context,
              m,
              id,
              live: m.friends.containsKey(id) && m.net.reachable(id),
              size: 44,
              tag: 'profile:$id',
            ),
      tileColor: pin && !contact ? mint : null,
      title: Row(
        children: [
          Flexible(
            child: Text(
              m.label(id),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: bold(16),
            ),
          ),
          if (pin && !contact) ...[
            space(4),
            const Icon(Icons.push_pin_rounded, color: jade, size: 14),
          ],
        ],
      ),
      subtitle: contact && !g
          ? null
          : Text(
              preview,
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
              style: type(13, color: pin ? indigoDark : muted),
            ),
      trailing: contact && n == 0
          ? null
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                if (!contact && last != null)
                  Text(
                    timeAt(last['at']),
                    style: type(12, color: pin ? indigoDark : muted),
                  ),
                if (!contact) gap(4),
                if (n > 0)
                  Badge.count(
                    key: ValueKey('unread:$id'),
                    count: n,
                    backgroundColor: coralRose,
                    textColor: white,
                    largeSize: 21,
                  )
                else
                  gap(15),
              ],
            ),
    );
  }

  Widget entries() {
    final contacts = index == 1;
    final latest = <String, int>{};
    final matching = <String>{};
    for (final e in m.items) {
      latest[e['chat']] = e['at'];
      if (query.isNotEmpty &&
          !contacts &&
          summary(e).toLowerCase().contains(query)) {
        matching.add(e['chat']);
      }
    }
    final keys =
        [
              ...m.friends.keys,
              ...m.groups.keys,
              if (!contacts) ...m.former.keys.where(latest.containsKey),
            ]
            .where(
              (id) =>
                  query.isEmpty ||
                  m.label(id).toLowerCase().contains(query) ||
                  m.publicName(id).toLowerCase().contains(query) ||
                  (m.numbers[id] ?? '').toLowerCase().contains(query) ||
                  matching.contains(id),
            )
            .toList();
    int stamp(String k) =>
        (latest[k] ?? 0) + (m.pins.contains(k) ? 5000000000000 : 0);
    keys.sort(
      (a, b) => contacts
          ? m.label(a).compareTo(m.label(b))
          : stamp(b).compareTo(stamp(a)),
    );
    final groups = keys.where(m.groups.containsKey).toList(),
        friends = keys.where(m.friends.containsKey).toList();
    Widget block(List<String> list) => SliverList.builder(
      itemCount: list.length,
      itemBuilder: (_, i) {
        const edge = Radius.circular(16);
        final id = list[i];
        final pinned = !contacts && m.pins.contains(id);
        return Material(
          color: pinned ? mint : white,
          clipBehavior: Clip.antiAlias,
          borderRadius: BorderRadius.vertical(
            top: i == 0 ? edge : Radius.zero,
            bottom: i == list.length - 1 ? edge : Radius.zero,
          ),
          child: Column(
            children: [
              if (i > 0 && !contacts) const Divider(indent: 72),
              row(id, contact: contacts),
            ],
          ),
        );
      },
    );
    return CustomScrollView(
      key: ValueKey(index),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      slivers: [
        SliverPadding(
          padding: const EdgeInsets.fromLTRB(16, 6, 16, 28),
          sliver: SliverMainAxisGroup(
            slivers: [
              SliverToBoxAdapter(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    search(),
                    gap(14),
                    if (!m.net.online && m.net.live.isEmpty)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 12),
                        child: Text('Connecting…', style: type(13, color: muted)),
                      ),
                    if (contacts || m.requests.isNotEmpty) ...[
                      section([
                        tile(
                          Icons.person_add_alt_1_rounded,
                          'Friend Requests',
                          () {
                            m.alerts.clear('requests');
                            page<void>(context, NewFriends(m));
                          },
                          color: jade,
                          trailing: m.requests.isEmpty
                              ? null
                              : Badge.count(
                                  key: const ValueKey('friendRequestEntry'),
                                  count: m.requests.length,
                                  textColor: white,
                                  backgroundColor: coralRose,
                                  largeSize: 22,
                                ),
                        ),
                      ]),
                      gap(10),
                    ],
                    if (keys.isEmpty && query.isNotEmpty)
                      const Center(child: Text('No matches found')),
                    if (keys.isEmpty && query.isEmpty && !contacts)
                      Container(
                        padding: const EdgeInsets.symmetric(
                          vertical: 44,
                          horizontal: 20,
                        ),
                        decoration: panel(),
                        child: Column(
                          children: [
                            mark(66),
                            gap(20),
                            Text('Bridge Your Devices', style: bold(20)),
                            gap(9),
                            Text(
                              'Scan a SpanSend Web QR code or enter a device ID to start transferring files & messages.',
                              textAlign: TextAlign.center,
                              style: type(14, color: muted),
                            ),
                            gap(24),
                            Wrap(
                              spacing: 10,
                              runSpacing: 10,
                              alignment: WrapAlignment.center,
                              children: [
                                FilledButton.icon(
                                  onPressed: () => scanFriend(context, m),
                                  icon: const Icon(
                                    Icons.qr_code_scanner_rounded,
                                    size: 19,
                                  ),
                                  label: const Text('Scan QR'),
                                ),
                                OutlinedButton.icon(
                                  onPressed: add,
                                  icon: const Icon(
                                    Icons.person_add_alt_rounded,
                                    size: 19,
                                  ),
                                  label: const Text('Add by ID'),
                                ),
                              ],
                            ),
                          ],
                        ),
                      ),
                  ],
                ),
              ),
              if (!contacts) block(keys),
              if (contacts && groups.isNotEmpty) ...[
                SliverToBoxAdapter(child: caption('GROUPS · ${groups.length}')),
                block(groups),
              ],
              if (contacts && friends.isNotEmpty) ...[
                SliverToBoxAdapter(child: caption('DEVICES & CONTACTS · ${friends.length}')),
                block(friends),
              ],
            ],
          ),
        ),
      ],
    );
  }

  void about() => showDialog<void>(
    context: context,
    builder: (c) => AlertDialog(
      backgroundColor: white,
      content: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          gap(10),
          mark(70),
          gap(15),
          Text('SpanSend', style: bold(24)),
          gap(6),
          Text('Open-Source Global v1.0.2 (Build 3)', style: type(14, color: muted)),
          gap(8),
          Text(
            'Zero-cloud cross-network P2P file & message bridge.',
            textAlign: TextAlign.center,
            style: type(12.5, color: muted),
          ),
          gap(21),
          SizedBox(
            width: double.infinity,
            child: FilledButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Close'),
            ),
          ),
        ],
      ),
    ),
  );
  Widget profile() => ListView(
    padding: const EdgeInsets.fromLTRB(16, 8, 16, 24),
    children: [
      Container(
        decoration: BoxDecoration(
          color: white,
          borderRadius: rounded(16),
          border: Border.all(color: line.withValues(alpha: .7)),
          boxShadow: const [
            BoxShadow(
              color: Color(0x0a0f172a),
              blurRadius: 10,
              offset: Offset(0, 2),
            ),
          ],
        ),
        padding: const EdgeInsets.fromLTRB(16, 20, 12, 20),
        child: Column(
          children: [
            Row(
              children: [
                editFace(context, m),
                space(14),
                Expanded(
                  child: Material(
                    color: Colors.transparent,
                    child: InkWell(
                      key: const ValueKey('editName'),
                      borderRadius: rounded(10),
                      onTap: () async {
                        final s = await inputBox(
                          context,
                          'Edit Display Name',
                          'Device or user name',
                          initial: m.nick,
                          ok: 'Save',
                        );
                        if (s != null && mounted) rename(s);
                      },
                      child: Padding(
                        padding: const EdgeInsets.symmetric(vertical: 4),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                Flexible(
                                  child: Text(
                                    m.nick,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: bold(20),
                                  ),
                                ),
                                space(6),
                                const Icon(
                                  Icons.edit_outlined,
                                  size: 16,
                                  color: jade,
                                ),
                              ],
                            ),
                            gap(4),
                            Text(
                              'SpanSend ID: ${m.account}',
                              style: type(13, color: muted),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: 'My QR Code',
                  onPressed: () => page<void>(context, MyQr(m)),
                  icon: Container(
                    width: 40,
                    height: 40,
                    decoration: panel(surfaceContainer, 12),
                    child: const Icon(
                      Icons.qr_code_rounded,
                      color: ink,
                      size: 24,
                    ),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
      gap(16),
      section([
        tile(
          Icons.dns_rounded,
          'Server & Relay (MQTT / TURN)',
          () => page<void>(context, CallNetwork(social: m)),
          color: jade,
          detail: m.hasCustomBroker
              ? m.mqttUrl
              : 'Default relay.minicastai.com (tap for self-hosted / Pro)',
        ),
        const Divider(indent: 68),
        tile(
          Icons.workspace_premium_rounded,
          'Upgrade to Pro Relay',
          () => showProRelaySheet(context, social: m),
          color: apricot,
          detail: m.isTrialTurnActive
              ? 'Pro TURN Trial active · ${(m.trialTurnRemainingSec ~/ 60).toString().padLeft(2, '0')}:${(m.trialTurnRemainingSec % 60).toString().padLeft(2, '0')} left'
              : 'Early Bird \$19/yr (\$2.99/mo) · 10-min free trial',
        ),
        const Divider(indent: 68),
        tile(
          Icons.bookmark_rounded,
          'Saved Items',
          () => page<void>(context, Saved(m)),
          color: iris,
        ),
      ]),
      gap(16),
      section([
        tile(
          Icons.settings_rounded,
          'Settings & Notifications',
          () => page<void>(context, ReminderPage(m)),
          color: jade,
        ),
        const Divider(indent: 68),
        tile(Icons.cleaning_services_rounded, 'Clear Local History', () async {
          if (await confirm(
            context,
            'Clear local chat history?',
            'Removes local messages and cached attachments on this device. Contacts and groups remain intact.',
            'Clear',
          )) {
            for (final p in m.items) {
              m.transfers.remove(p);
            }
            m.items.clear();
            m.held.clear();
            m.unread.clear();
            m.alerts.clear('*');
            m.queue.removeWhere((x) => x['p']['k'] == 'chat');
            m.change();
            toast('Cleared');
          }
        }, color: ocean),
        const Divider(indent: 68),
        tile(Icons.info_outline_rounded, 'About SpanSend', about, color: muted),
      ]),
    ],
  );
  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: m,
    builder: (c, _) {
      if (!m.registered) return Enroll(m);
      if (!prepared) {
        prepared = true;
        WidgetsBinding.instance.addPostFrameCallback((_) => setupAlerts());
      }
      Widget dest(
        String name,
        IconData outline,
        IconData filled, {
        int count = 0,
        bool dot = false,
      }) {
        Widget icon(IconData data, Color color) => Badge(
          isLabelVisible: dot || count > 0,
          backgroundColor: coralRose,
          textColor: white,
          largeSize: 19,
          smallSize: 9,
          label: count > 0
              ? Text(
                  count > 99 ? '99+' : '$count',
                  style: const TextStyle(
                    fontWeight: FontWeight.w600,
                    color: white,
                  ),
                )
              : null,
          child: Icon(data, color: color, size: 24),
        );
        return NavigationDestination(
          key: ValueKey('tab:$name'),
          icon: icon(outline, inactiveSlate),
          selectedIcon: icon(filled, jade),
          label: name,
        );
      }

      return PopScope(
        canPop: !m.alerts.supported && m.caller == null,
        onPopInvokedWithResult: (didPop, _) {
          if (didPop) return;
          if (m.canMinimize && !m.minimized) {
            m.showCall(false);
          } else if (m.minimized || m.caller == null) {
            if (!m.visible) return;
            if (!_backClock.isRunning ||
                _backClock.elapsedMilliseconds > 2000) {
              _backClock
                ..reset()
                ..start();
              toast('Press back again to minimize');
              return;
            }
            _backClock.stop();
            m.alerts.invoke<bool>('background');
          }
        },
        child: Scaffold(
          appBar: index >= 2
              ? null
              : AppBar(
                  toolbarHeight: 66,
                  title: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Flexible(
                        child: Text(
                          ['SpanSend', 'Contacts', 'Me'][index],
                          style: bold(24),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (index == 1 && m.requests.isNotEmpty) ...[
                        space(8),
                        Badge.count(
                          key: const ValueKey('friendRequestHeader'),
                          count: m.requests.length,
                          backgroundColor: coralRose,
                          textColor: white,
                          largeSize: 22,
                        ),
                      ],
                      if (index == 0 && m.count > 0) ...[
                        space(8),
                        Badge.count(
                          key: const ValueKey('allUnread'),
                          count: m.count,
                          backgroundColor: coralRose,
                          textColor: white,
                          largeSize: 22,
                        ),
                      ],
                    ],
                  ),
                  actions: [if (index < 2) menu(), space(9)],
                ),
          body: bounded(
            index < 2
                ? entries()
                : SafeArea(
                    bottom: false,
                    child: Padding(
                      padding: const EdgeInsets.only(top: 16),
                      child: profile(),
                    ),
                  ),
          ),
          bottomNavigationBar: DecoratedBox(
            decoration: const BoxDecoration(
              border: Border(top: BorderSide(color: line)),
            ),
            child: NavigationBar(
              selectedIndex: index,
              onDestinationSelected: (i) {
                FocusScope.of(c).unfocus();
                filter.clear();
                setState(() {
                  index = i;
                  query = '';
                });
              },
              destinations: [
                dest(
                  'Chats',
                  Icons.chat_bubble_outline_rounded,
                  Icons.chat_bubble_rounded,
                  count: m.count,
                ),
                dest(
                  'Contacts',
                  Icons.people_alt_outlined,
                  Icons.people_alt_rounded,
                  count: m.requests.length,
                ),
                dest('Me', Icons.person_outline_rounded, Icons.person_rounded),
              ],
            ),
          ),
        ),
      );
    },
  );
}
