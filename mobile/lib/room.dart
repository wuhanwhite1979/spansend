part of 'main.dart';

Future<void> invite(BuildContext context, LotusModel m) async {
  final host = m.link.hosting;
  if (host) unawaited(m.refresh());
  await showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    showDragHandle: true,
    useSafeArea: true,
    builder: (c) => ListenableBuilder(
      listenable: m,
      builder: (context, _) {
        if (!m.joined) return const SizedBox.shrink();
        final list = host ? m.ips : [m.link.addr];
        return SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(24, 0, 24, 25),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              mainAxisSize: MainAxisSize.min,
              children: [
                Row(
                  children: [
                    mark(43),
                    space(13),
                    Text(host ? '邀请朋友' : '房间信息', style: bold(22)),
                    const Spacer(),
                    IconButton(
                      onPressed: () => Navigator.pop(c),
                      icon: const Icon(Icons.close_rounded),
                    ),
                  ],
                ),
                gap(18),
                Text('让朋友连上相同的 Wi-Fi 或热点，在 SpanSend 首页选「加入房间」。', style: type(15)),
                gap(18),
                Container(
                  padding: const EdgeInsets.all(18),
                  decoration: panel(canvas),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text('房间地址  ·  IP', style: bold(13, muted)),
                      gap(5),
                      if (list.isEmpty)
                        Text('暂未找到地址。请打开热点或连上 Wi-Fi，然后刷新。', style: type(14)),
                      for (final ip in list)
                        Row(
                          children: [
                            Expanded(
                              child: SelectableText(ip, style: bold(21)),
                            ),
                            IconButton(
                              tooltip: '复制地址',
                              onPressed: () => copy(ip),
                              icon: const Icon(
                                Icons.copy_rounded,
                                size: 20,
                                color: jade,
                              ),
                            ),
                          ],
                        ),
                      if (host)
                        TextButton.icon(
                          onPressed: m.refresh,
                          icon: const Icon(Icons.refresh, size: 17),
                          label: const Text('刷新地址'),
                        ),
                      const Divider(),
                      gap(14),
                      Text('邀请码  ·  仅分享给信任的人', style: bold(13, muted)),
                      gap(6),
                      SelectableText(
                        m.link.code,
                        style: bold(30, jade).copyWith(letterSpacing: 3),
                      ),
                    ],
                  ),
                ),
                gap(15),
                Text(
                  '房主需保持 SpanSend 在前台。私聊由房主设备中转，并非端到端加密。',
                  style: type(13, color: muted),
                ),
                gap(20),
                SizedBox(
                  height: 50,
                  child: FilledButton(
                    onPressed: () => Navigator.pop(c),
                    child: const Text('知道了'),
                  ),
                ),
              ],
            ),
          ),
        );
      },
    ),
  );
}

class Room extends StatefulWidget {
  final LotusModel model;
  const Room(this.model, {super.key});
  @override
  State<Room> createState() => _RoomState();
}

class _RoomState extends State<Room> {
  int index = 0;
  final search = TextEditingController();
  LotusModel get m => widget.model;
  String query = '';
  @override
  void initState() {
    super.initState();
    if (m.link.hosting) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && m.joined) invite(context, m);
      });
    }
  }

  @override
  void dispose() {
    search.dispose();
    super.dispose();
  }

  Future<void> showThread(String key) async {
    FocusScope.of(context).unfocus();
    m.open(key);
    await Navigator.push<void>(
      context,
      MaterialPageRoute(builder: (_) => Conversation(m, key)),
    );
    m.active = null;
  }

  Future<void> exit() async {
    if (m.link.connected &&
        !await confirm(
          context,
          m.link.hosting ? '解散房间？' : '离开房间？',
          m.link.hosting ? '所有成员将断开连接，本机聊天记录会保留。' : '聊天记录会保留在这台设备上。',
          m.link.hosting ? '解散' : '离开',
        )) {
      return;
    }
    if (mounted) m.leave();
  }

  Widget get status {
    final live = m.link.connected;
    final n = m.link.members.length;
    return Container(
      padding: const EdgeInsets.fromLTRB(18, 13, 8, 13),
      decoration: BoxDecoration(
        borderRadius: rounded(20),
        gradient: LinearGradient(
          colors: live
              ? const [Color(0xff053f3e), Color(0xff097964)]
              : const [Color(0xff6d4941), Color(0xffa75541)],
        ),
      ),
      child: Row(
        children: [
          Icon(
            live ? Icons.wifi_rounded : Icons.wifi_off_rounded,
            color: const Color(0xffd6ffd5),
            size: 25,
          ),
          space(13),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  live
                      ? '$n 人在线  ·  ${m.link.hosting ? '我是房主' : '已连接'}'
                      : '已断开连接',
                  style: bold(15, white),
                ),
                gap(3),
                Text(
                  live
                      ? (m.link.hosting
                            ? '请保持应用在前台'
                            : '本地房间  /  ${m.link.addr}')
                      : '返回首页重新加入',
                  style: type(12, color: const Color(0xffd4eee6)),
                ),
              ],
            ),
          ),
          TextButton(
            onPressed: live ? () => invite(context, m) : exit,
            child: Text(
              live ? (m.link.hosting ? '邀请朋友' : '房间信息') : '返回首页',
              style: bold(14, white),
            ),
          ),
        ],
      ),
    );
  }

  Widget searchField() => TextField(
    controller: search,
    onChanged: (v) => setState(() {
      query = v.trim().toLowerCase();
    }),
    decoration: InputDecoration(
      fillColor: white,
      hintText: index == 0 ? '搜索聊天和消息' : '搜索联系人',
      prefixIcon: const Icon(Icons.search),
      suffixIcon: query.isEmpty
          ? null
          : IconButton(
              icon: const Icon(Icons.close),
              onPressed: () {
                search.clear();
                setState(() => query = '');
              },
            ),
    ),
  );
  Widget row(String k, Entry? last) {
    final group = k == lobby;
    final name = m.label(k);
    final n = m.unread[k] ?? 0;
    final live = m.available(k);
    final subtitle = last == null
        ? (group ? '和房间里所有人聊一聊' : '点击开始私聊')
        : (last.mine
                  ? '我：'
                  : group
                  ? '${last.msg.nick}：'
                  : '') +
              last.msg.preview.replaceAll('\n', ' ');
    return ListTile(
      contentPadding: const EdgeInsets.symmetric(horizontal: 15, vertical: 6),
      onTap: () => showThread(k),
      leading: avatar(name, group: group, live: live && !group),
      title: Text(
        name,
        style: bold(16),
        overflow: TextOverflow.ellipsis,
        maxLines: 1,
      ),
      subtitle: Text(
        live ? subtitle : '[已离线] $subtitle',
        maxLines: 1,
        overflow: TextOverflow.ellipsis,
        style: type(13, color: muted),
      ),
      trailing: last == null
          ? const Icon(Icons.chevron_right_rounded, color: muted)
          : Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                Text(timeAt(last.msg.ts), style: type(12, color: muted)),
                gap(3),
                if (n > 0)
                  Badge.count(count: n)
                else
                  const SizedBox(height: 16),
              ],
            ),
    );
  }

  Widget list() {
    final contacts = index == 1;
    final latest = m.latest;
    final keys = contacts
        ? m.link.members.keys.where((k) => k != m.link.id).toList()
        : <String>{lobby, ...latest.keys}.toList();
    if (!contacts) {
      keys.sort(
        (a, b) => (latest[b]?.msg.ts ?? 0).compareTo(latest[a]?.msg.ts ?? 0),
      );
    }
    if (query.isNotEmpty) {
      keys.removeWhere(
        (k) =>
            !m.label(k).toLowerCase().contains(query) &&
            (contacts ||
                !m
                    .history(k)
                    .any((e) => e.msg.preview.toLowerCase().contains(query))),
      );
    }
    return ListView(
      key: ValueKey(index),
      padding: const EdgeInsets.fromLTRB(16, 5, 16, 24),
      keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
      children: [
        status,
        gap(14),
        searchField(),
        gap(17),
        Padding(
          padding: const EdgeInsets.only(left: 6, bottom: 10),
          child: Text(
            contacts ? '在线成员  ·  ${keys.length}' : '最近聊天',
            style: bold(13, muted),
          ),
        ),
        if (keys.isNotEmpty)
          Material(
            color: white,
            borderRadius: rounded(18),
            clipBehavior: Clip.antiAlias,
            child: Column(
              children: [
                for (final k in keys) ...[
                  if (k != keys.first) const Divider(indent: 78),
                  row(k, contacts ? null : latest[k]),
                ],
              ],
            ),
          ),
        if (keys.isEmpty ||
            !contacts &&
                keys.length == 1 &&
                keys.first == lobby &&
                m.link.members.length < 2 &&
                query.isEmpty)
          Padding(
            padding: const EdgeInsets.only(top: 42),
            child: Column(
              children: [
                Icon(
                  query.isNotEmpty
                      ? Icons.search_off_rounded
                      : Icons.people_outline_rounded,
                  color: muted,
                  size: 33,
                ),
                gap(10),
                Text(
                  query.isNotEmpty
                      ? '没有找到匹配项'
                      : m.link.connected
                      ? '朋友加入后，就可以开始私聊了'
                      : '连接已断开',
                  style: type(14, color: muted),
                ),
                if (query.isEmpty && m.link.connected)
                  TextButton(
                    onPressed: () => invite(context, m),
                    child: const Text('查看邀请信息'),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  Widget profile() => ListView(
    padding: const EdgeInsets.fromLTRB(16, 6, 16, 24),
    children: [
      Container(
        decoration: panel(),
        padding: const EdgeInsets.all(21),
        child: Row(
          children: [
            avatar(m.nickname, size: 60),
            space(16),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(m.nickname, style: bold(22)),
                  gap(5),
                  Text(
                    m.link.hosting ? '房主  ·  本机身份' : '成员  ·  本机身份',
                    style: type(14, color: muted),
                  ),
                ],
              ),
            ),
          ],
        ),
      ),
      gap(16),
      Material(
        color: white,
        borderRadius: rounded(18),
        clipBehavior: Clip.antiAlias,
        child: Column(
          children: [
            if (m.link.connected)
              ListTile(
                onTap: () => invite(context, m),
                leading: const Icon(Icons.wifi_rounded, color: jade),
                title: const Text('房间与邀请'),
                trailing: const Icon(Icons.chevron_right),
              ),
            const Divider(indent: 55),
            ListTile(
              onTap: () => showArchive(context, m),
              leading: const Icon(Icons.history_rounded, color: jade),
              title: const Text('本机聊天记录'),
              trailing: const Icon(Icons.chevron_right),
            ),
            const Divider(indent: 55),
            ListTile(
              onTap: () => showLicensePage(
                context: context,
                applicationName: 'SpanSend',
                applicationVersion: '1.0.2',
                applicationIcon: mark(48),
              ),
              leading: const Icon(Icons.info_outline_rounded, color: jade),
              title: const Text('开源许可'),
              trailing: const Icon(Icons.chevron_right),
            ),
          ],
        ),
      ),
      gap(15),
      Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8),
        child: Text(
          'SpanSend 1.0.2 · LAN Room\nMessages are relayed by the host device over local Wi-Fi.',
          style: type(13, color: muted).copyWith(height: 1.7),
        ),
      ),
      gap(28),
      OutlinedButton(
        style: OutlinedButton.styleFrom(
          minimumSize: const Size(0, 50),
          side: const BorderSide(color: line),
        ),
        onPressed: exit,
        child: Text(
          m.link.hosting ? '解散房间' : '离开房间',
          style: bold(15, const Color(0xffb74540)),
        ),
      ),
    ],
  );
  @override
  Widget build(BuildContext context) {
    final n = m.count;
    Widget badge(IconData icon) =>
        Badge.count(count: n, isLabelVisible: n > 0, child: Icon(icon));
    return Scaffold(
      appBar: AppBar(
        toolbarHeight: 70,
        title: Text(['消息', '通讯录', '我'][index], style: bold(25)),
        actions: [
          if (index == 0)
            IconButton(
              tooltip: '发起私聊',
              onPressed: () => switchTo(1),
              icon: const Icon(Icons.edit_square, color: jade),
            ),
          IconButton(
            tooltip: '房间信息',
            onPressed: m.link.connected ? () => invite(context, m) : exit,
            icon: Icon(
              m.link.connected
                  ? Icons.group_add_outlined
                  : Icons.logout_rounded,
              color: jade,
            ),
          ),
          space(8),
        ],
      ),
      body: bounded(index == 2 ? profile() : list()),
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: switchTo,
        destinations: [
          NavigationDestination(
            icon: badge(Icons.chat_bubble_outline_rounded),
            selectedIcon: badge(Icons.chat_bubble_rounded),
            label: '消息',
          ),
          const NavigationDestination(
            icon: Icon(Icons.people_outline_rounded),
            selectedIcon: Icon(Icons.people_alt_rounded),
            label: '通讯录',
          ),
          const NavigationDestination(
            icon: Icon(Icons.person_outline_rounded),
            selectedIcon: Icon(Icons.person_rounded),
            label: '我',
          ),
        ],
      ),
    );
  }

  void switchTo(int i) {
    FocusManager.instance.primaryFocus?.unfocus();
    setState(() {
      index = i;
      query = '';
      search.clear();
    });
  }
}
