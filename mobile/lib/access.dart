part of 'main.dart';

class Enroll extends StatefulWidget {
  final Social m;
  const Enroll(this.m, {super.key});
  @override
  State<Enroll> createState() => _EnrollState();
}

class _EnrollState extends State<Enroll> {
  String number = '', name = '', region = '', sex = '', error = '';
  bool busy = false;
  @override
  void initState() {
    super.initState();
    name = widget.m.nick;
  }

  Future<void> submit() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      error = '';
      busy = true;
    });
    try {
      await widget.m.register(
        number,
        name.trim().isEmpty ? number : name,
        region.isEmpty ? 'Global' : region,
        sex.isEmpty ? 'Prefer not to say' : sex,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          error = e is FormatException ? e.message : 'Check network and retry';
          busy = false;
        });
      }
    }
  }

  @override
  Widget build(BuildContext c) => Scaffold(
    body: Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xfff0fdfa), Color(0xfff8fafc), Color(0xffe0f2fe)],
        ),
      ),
      child: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            padding: const EdgeInsets.all(20),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 430),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  Row(
                    children: [
                      mark(54),
                      space(14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            FittedBox(
                              fit: BoxFit.scaleDown,
                              alignment: Alignment.centerLeft,
                              child: Text('SpanSend', style: bold(25)),
                            ),
                            Text(
                              'Zero-Cloud P2P File & Message Bridge',
                              style: type(13, color: muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  gap(22),
                  Container(
                    decoration: panel(white, 26),
                    padding: const EdgeInsets.all(20),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        Text('Create Device ID', style: bold(17)),
                        gap(10),
                        TextFormField(
                          key: const ValueKey('account'),
                          enabled: !busy,
                          autocorrect: false,
                          enableSuggestions: false,
                          keyboardType: TextInputType.visiblePassword,
                          textInputAction: TextInputAction.next,
                          maxLength: 11,
                          maxLengthEnforcement: MaxLengthEnforcement.none,
                          decoration: const InputDecoration(
                            hintText: 'e.g. Pixel9 or AlexPhone (1–11 chars)',
                            prefixIcon: Icon(Icons.person_pin_outlined),
                            helperText: 'Letters & digits only. Fixed on this device.',
                            helperMaxLines: 2,
                          ),
                          onChanged: (s) => number = s,
                        ),
                        gap(12),
                        TextFormField(
                          key: const ValueKey('nickname'),
                          enabled: !busy,
                          initialValue: name,
                          inputFormatters: [
                            LengthLimitingTextInputFormatter(18),
                          ],
                          textInputAction: TextInputAction.done,
                          onFieldSubmitted: (_) => submit(),
                          decoration: const InputDecoration(
                            hintText: 'Display Name (optional)',
                            prefixIcon: Icon(Icons.person_outline_rounded),
                          ),
                          onChanged: (s) => name = s,
                        ),
                        if (error.isNotEmpty) ...[
                          gap(10),
                          Text(
                            error,
                            style: type(14, color: coralRose),
                          ),
                        ],
                        gap(20),
                        SizedBox(
                          height: 50,
                          child: FilledButton(
                            onPressed: busy ? null : submit,
                            child: busy
                                ? const Text('Checking ID…')
                                : const Text('Get Started'),
                          ),
                        ),
                        gap(10),
                        OutlinedButton.icon(
                          onPressed: busy
                              ? null
                              : () => page<void>(
                                  context,
                                  CallNetwork(social: widget.m),
                                ),
                          icon: const Icon(Icons.dns_outlined, size: 18),
                          label: const Text('Custom Server / Pro Relay'),
                        ),
                      ],
                    ),
                  ),
                  gap(14),
                  Text(
                    'No phone number or cloud account required. Keys stay on this device — end-to-end encrypted via X25519 + AES-256-GCM.',
                    style: type(12, color: muted).copyWith(height: 1.6),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> showAdd(BuildContext c, Social m) async {
  String raw = '', error = '';
  final input = await showDialog<String>(
    context: c,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, set) {
        void send() {
          if (!validNumber(raw)) {
            set(() => error = 'Enter 1–11 letters or digits (A-Z, 0-9)');
            return;
          }
          if (raw.toLowerCase() == m.account.toLowerCase()) {
            set(() => error = 'That is your own SpanSend ID');
            return;
          }
          Navigator.pop(ctx, raw);
        }

        return AlertDialog(
          scrollable: true,
          title: Text('Add Device / Contact', style: bold(20)),
          content: TextField(
            key: const ValueKey('numberSearch'),
            autofocus: true,
            autocorrect: false,
            enableSuggestions: false,
            keyboardType: TextInputType.visiblePassword,
            textInputAction: TextInputAction.send,
            onSubmitted: (_) => send(),
            onChanged: (s) {
              raw = s.trim();
              if (error.isNotEmpty) set(() => error = '');
            },
            decoration: InputDecoration(
              hintText: 'Enter SpanSend ID',
              errorText: error.isEmpty ? null : error,
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
            FilledButton(onPressed: send, child: const Text('Send Request')),
          ],
        );
      },
    ),
  );
  if (input == null) return;
  try {
    toast('Searching online peers…');
    toast(await m.addNumber(input));
  } on FormatException catch (e) {
    toast(e.message);
  }
}

Future<void> scanFriend(BuildContext c, Social m) async {
  try {
    final code = await native.invokeMethod<String>('scan');
    if (code == null || !c.mounted) return;
    if (code.trim().startsWith('MC-CFG:')) {
      await page<void>(c, CallNetwork(social: m));
      return;
    }
    final result = decodeCard(code);
    if (result.$2 == m.me) {
      toast('That is your own QR code');
      return;
    }
    if (m.friends.containsKey(result.$2)) {
      await openChat(c, m, result.$2);
      return;
    }
    final yes = await showDialog<bool>(
      context: c,
      builder: (context) => AlertDialog(
        title: Text('Add Device / Contact', style: bold(20)),
        content: Text('SpanSend ID: ${result.$1}'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Send Request'),
          ),
        ],
      ),
    );
    if (yes == true) {
      m.addScan(code);
      toast('Connection request sent');
    }
  } on FormatException catch (e) {
    toast(e.message);
  } catch (_) {
    toast('Failed to open QR scanner');
  }
}

class MyQr extends StatefulWidget {
  final Social m;
  const MyQr(this.m, {super.key});
  @override
  State<MyQr> createState() => _MyQrState();
}

class _MyQrState extends State<MyQr> {
  late final code = native.invokeMethod<Uint8List>('qr', {
    'text': widget.m.qrText,
  });
  @override
  Widget build(BuildContext c) {
    final m = widget.m;
    return Scaffold(
      backgroundColor: mint,
      appBar: AppBar(backgroundColor: mint, title: const Text('My QR Code')),
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(26),
            child: Container(
              constraints: const BoxConstraints(maxWidth: 370),
              decoration: panel(white, 24),
              padding: const EdgeInsets.all(22),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Row(
                    children: [
                      face(m, m.me, size: 52),
                      space(14),
                      Expanded(
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Text(
                              m.nick,
                              style: bold(19),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            gap(4),
                            Text(
                              'ID: ${m.account}',
                              style: type(14, color: muted),
                            ),
                          ],
                        ),
                      ),
                    ],
                  ),
                  gap(20),
                  FutureBuilder<Uint8List?>(
                    future: code,
                    builder: (c, s) {
                      if (s.hasError) return const Text('Failed to generate QR code');
                      final data = s.data;
                      if (data == null) return busyIcon();
                      return Column(
                        children: [
                          Image.memory(
                            data,
                            filterQuality: FilterQuality.none,
                            semanticLabel: 'SpanSend QR Code',
                          ),
                          gap(9),
                          Text('Scan with SpanSend Mobile or Web', style: type(13.5, color: muted)),
                          gap(16),
                          Wrap(
                            spacing: 8,
                            runSpacing: 8,
                            alignment: WrapAlignment.center,
                            children: [
                              OutlinedButton.icon(
                                onPressed: () => copy(m.qrText),
                                icon: const Icon(Icons.copy_rounded, size: 18),
                                label: const Text('Copy Card'),
                              ),
                              OutlinedButton.icon(
                                onPressed: () async {
                                  try {
                                    if (await native.invokeMethod<bool>('saveQr', {
                                          'data': data,
                                        }) ==
                                        true) {
                                      toast('QR code saved');
                                    }
                                  } catch (_) {
                                    toast('Failed to save QR code');
                                  }
                                },
                                icon: const Icon(Icons.download_rounded, size: 18),
                                label: const Text('Save PNG'),
                              ),
                            ],
                          ),
                        ],
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class NewFriends extends StatelessWidget {
  final Social m;
  const NewFriends(this.m, {super.key});
  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: m,
    builder: (c, _) => Scaffold(
      appBar: AppBar(title: const Text('Connection Requests')),
      body: bounded(
        ListView(
          padding: const EdgeInsets.fromLTRB(16, 12, 16, 30),
          children: [
            if (m.requests.isEmpty)
              Padding(
                padding: const EdgeInsets.symmetric(vertical: 40),
                child: Center(
                  child: Text('No pending requests', style: type(15, color: muted)),
                ),
              ),
            section([
              for (final entry in m.requests.entries.toList())
                ListTile(
                  leading: avatar(entry.value, size: 40),
                  title: Text(
                    entry.value,
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    m.numbers.containsKey(entry.key)
                        ? 'ID: ${m.numbers[entry.key]}'
                        : 'Connection request',
                    style: type(12, color: muted),
                  ),
                  trailing: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      IconButton(
                        tooltip: 'Decline',
                        onPressed: () => m.reject(entry.key),
                        icon: const Icon(Icons.close_rounded),
                      ),
                      FilledButton(
                        onPressed: () {
                          m.approve(entry.key);
                          toast('Connected!');
                        },
                        child: const Text('Accept'),
                      ),
                    ],
                  ),
                ),
            ]),
            if (m.looking.isNotEmpty || m.asked.isNotEmpty) ...[
              caption('SENT REQUESTS'),
              section([
                for (final s in m.looking)
                  ListTile(
                    title: Text(s),
                    subtitle: const Text('Waiting for peer to come online'),
                    trailing: TextButton(
                      onPressed: () {
                        m.looking.remove(s);
                        m.change();
                      },
                      child: const Text('Cancel'),
                    ),
                  ),
                for (final id in m.asked)
                  ListTile(
                    title: Text(m.numbers[id] ?? 'Pending request'),
                    subtitle: const Text('Waiting for approval'),
                    trailing: TextButton(
                      onPressed: () {
                        m.asked.remove(id);
                        m.change();
                      },
                      child: const Text('Cancel'),
                    ),
                  ),
              ]),
            ],
          ],
        ),
      ),
    ),
  );
}

Future<String?> chooseGroup(
  BuildContext context,
  Social m, [
  String? key,
]) async {
  final selected = <String>{};
  final old = key == null ? <String>{} : m.members(key);
  final usable = m.friends.keys.where((s) => !old.contains(s)).toList()
    ..sort((a, b) => m.label(a).compareTo(m.label(b)));
  String title = key == null ? '' : m.label(key), filter = '';
  return Navigator.push<String>(
    context,
    MaterialPageRoute(
      builder: (c) => StatefulBuilder(
        builder: (c, set) {
          final matches = usable
              .where(
                (s) =>
                    m.label(s).toLowerCase().contains(filter) ||
                    m.publicName(s).toLowerCase().contains(filter) ||
                    (m.numbers[s] ?? '').toLowerCase().contains(filter),
              )
              .toList();
          return Scaffold(
            appBar: AppBar(
              title: Text(key == null ? 'New Group' : 'Invite to Group'),
              actions: [
                FilledButton(
                  onPressed: selected.isEmpty
                      ? null
                      : () {
                          final auto = ([
                            m.nick,
                            ...selected.map(m.label),
                          ].take(3)).join('、').runes.take(14);
                          attempt(() {
                            final id = m.group(
                              title.trim().isEmpty
                                  ? String.fromCharCodes(auto)
                                  : title,
                              selected,
                              existing: key,
                            );
                            Navigator.pop(c, id);
                          });
                        },
                  child: Text('Done (${selected.length})'),
                ),
                space(12),
              ],
            ),
            body: bounded(
              CustomScrollView(
                keyboardDismissBehavior:
                    ScrollViewKeyboardDismissBehavior.onDrag,
                slivers: [
                  SliverToBoxAdapter(
                    child: Padding(
                      padding: const EdgeInsets.fromLTRB(16, 10, 16, 4),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          TextField(
                            key: const ValueKey('groupFilter'),
                            decoration: const InputDecoration(
                              fillColor: white,
                              prefixIcon: Icon(Icons.search_rounded),
                              hintText: 'Search contacts or SpanSend ID',
                            ),
                            onChanged: (s) =>
                                set(() => filter = s.trim().toLowerCase()),
                          ),
                          gap(12),
                          TextFormField(
                            initialValue: title,
                            inputFormatters: [
                              LengthLimitingTextInputFormatter(18),
                            ],
                            decoration: const InputDecoration(
                              fillColor: white,
                              prefixIcon: Icon(Icons.tag_rounded),
                              hintText: 'Group name (optional)',
                            ),
                            onChanged: (s) => title = s,
                          ),
                          if (selected.isNotEmpty) ...[
                            gap(10),
                            SizedBox(
                              height: 46,
                              child: Builder(
                                builder: (c) {
                                  final picked = selected.toList(
                                    growable: false,
                                  );
                                  return ListView.separated(
                                    scrollDirection: Axis.horizontal,
                                    itemCount: picked.length,
                                    separatorBuilder: (_, _) => space(6),
                                    itemBuilder: (c, i) {
                                      final id = picked[i];
                                      return InputChip(
                                        label: Text(m.label(id)),
                                        backgroundColor: mint,
                                        side: BorderSide.none,
                                        onDeleted: () =>
                                            set(() => selected.remove(id)),
                                      );
                                    },
                                  );
                                },
                              ),
                            ),
                          ],
                          Row(
                            children: [
                              Expanded(
                                child: Text(
                                  filter.isEmpty
                                      ? 'Contacts  ·  ${usable.length}'
                                      : 'Results  ·  ${matches.length}',
                                  style: bold(13, muted),
                                ),
                              ),
                              if (matches.isNotEmpty)
                                Builder(
                                  builder: (_) {
                                    final all = matches.every(
                                      selected.contains,
                                    );
                                    return TextButton(
                                      onPressed: () => set(() {
                                        if (all) {
                                          selected.removeAll(matches);
                                        } else {
                                          selected.addAll(matches);
                                        }
                                      }),
                                      child: Text(
                                        all
                                            ? 'Deselect All'
                                            : filter.isEmpty
                                            ? 'Select All'
                                            : 'Select Results',
                                      ),
                                    );
                                  },
                                ),
                            ],
                          ),
                          if (matches.isEmpty)
                            Text(
                              usable.isEmpty ? 'No contacts to invite' : 'No matching contacts',
                              style: type(14, color: muted),
                            ),
                        ],
                      ),
                    ),
                  ),
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 36),
                    sliver: SliverList.builder(
                      itemCount: matches.length,
                      itemBuilder: (c, i) {
                        final id = matches[i];
                        return Material(
                          color: white,
                          borderRadius: BorderRadius.vertical(
                            top: i == 0
                                ? const Radius.circular(18)
                                : Radius.zero,
                            bottom: i == matches.length - 1
                                ? const Radius.circular(18)
                                : Radius.zero,
                          ),
                          child: CheckboxListTile(
                            key: ValueKey(id),
                            activeColor: jade,
                            checkboxShape: const CircleBorder(),
                            secondary: face(m, id, size: 42),
                            title: Text(m.label(id)),
                            value: selected.contains(id),
                            subtitle: m.numbers[id] == null
                                ? null
                                : Text(
                                    'SpanSend ID: ${m.numbers[id]}',
                                    style: type(12, color: muted),
                                  ),
                            onChanged: (checked) => set(() {
                              if (checked == true) {
                                selected.add(id);
                              } else {
                                selected.remove(id);
                              }
                            }),
                          ),
                        );
                      },
                    ),
                  ),
                ],
              ),
            ),
          );
        },
      ),
    ),
  );
}
