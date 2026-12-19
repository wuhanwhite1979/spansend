part of 'main.dart';

Widget contactFace(
  BuildContext c,
  Social m,
  String id, {
  double size = 48,
  bool live = false,
  String? fallback,
  String? tag,
}) {
  final avatar = face(m, id, size: size, live: live, fallback: fallback);
  if (id == m.me || !m.knownPeer(id) && !m.allowed(id)) return avatar;
  return Semantics(
    label: 'View ${m.label(id)} profile',
    button: true,
    child: GestureDetector(
      key: tag == null ? null : ValueKey(tag),
      behavior: HitTestBehavior.opaque,
      onTap: () async {
        FocusScope.of(c).unfocus();
        final message = await page<bool>(c, ContactInfo(m, id));
        if (c.mounted &&
            message == true &&
            m.active != id &&
            m.friends.containsKey(id)) {
          await openChat(c, m, id);
        }
      },
      child: avatar,
    ),
  );
}

Future<void> deleteContact(BuildContext c, Social m, String id) async {
  final ok = await confirm(
    c,
    'Remove "${m.label(id)}"?',
    'Local chat history is preserved, pending messages are cancelled. You will need to re-add to message again.',
    'Remove',
  );
  if (ok && c.mounted && m.friends.containsKey(id)) {
    m.removeFriend(id);
    messenger.currentState?.removeCurrentSnackBar();
  }
}

Widget reAddButton(Social m, String id, {VoidCallback? done}) {
  final pending = m.asked.contains(id);
  final incoming = m.requests.containsKey(id);
  return FilledButton(
    onPressed: pending
        ? null
        : () {
            if (attempt(() => m.add(id))) {
              done?.call();
              toast(
                m.friends.containsKey(id)
                    ? 'Already paired'
                    : m.pendingCuts.containsKey(id)
                    ? 'Request saved — sends automatically when online'
                    : 'Pairing request sent',
              );
            }
          },
    child: Text(
      pending
          ? 'Waiting for approval'
          : incoming
          ? 'Accept Request'
          : 'Add Contact',
    ),
  );
}

void requireFriend(BuildContext c, Social m, String id) {
  FocusScope.of(c).unfocus();
  showDialog<void>(
    context: c,
    builder: (ctx) => AlertDialog(
      icon: const Icon(Icons.person_add_alt_1_rounded, size: 32, color: jade),
      title: Text('Pairing Required', style: bold(19)),
      content: const Text(notFriends),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(ctx),
          child: const Text('Cancel'),
        ),
        reAddButton(m, id, done: () => Navigator.pop(ctx)),
      ],
    ),
  );
}

class ContactInfo extends StatelessWidget {
  final Social m;
  final String id;
  const ContactInfo(this.m, this.id, {super.key});
  Future<void> edit(BuildContext c) async {
    final note = await inputBox(
      c,
      'Edit Contact Note',
      'Visible only on this device (leave blank to clear)',
      initial: m.remarks[id] ?? '',
      ok: 'Save',
    );
    if (note != null && c.mounted) attempt(() => m.setRemark(id, note));
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (c, _) {
      final friend = m.friends.containsKey(id), name = m.publicName(id);
      final number = m.numbers[id];
      final shared = m.commonGroups(id);
      return Scaffold(
        appBar: AppBar(title: Text(friend ? 'Device / Contact Info' : 'Profile')),
        body: bounded(
          ListView(
            padding: const EdgeInsets.fromLTRB(16, 10, 16, 28),
            children: [
              Container(
                decoration: BoxDecoration(
                  color: white,
                  borderRadius: rounded(16),
                  border: Border.all(color: line),
                ),
                padding: const EdgeInsets.symmetric(
                  horizontal: 18,
                  vertical: 24,
                ),
                child: Row(
                  children: [
                    face(
                      m,
                      id,
                      size: 70,
                      live: friend && m.net.reachable(id),
                      fallback: name,
                    ),
                    space(16),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.label(id),
                            style: bold(22),
                            maxLines: 2,
                            overflow: TextOverflow.ellipsis,
                          ),
                          gap(6),
                          Text('Name: $name', style: type(14, color: muted)),
                          gap(4),
                          Text(
                            'ID: ${number ?? "Syncing…"}',
                            style: type(13, color: muted),
                          ),
                        ],
                      ),
                    ),
                    if (number != null)
                      IconButton(
                        tooltip: 'Copy SpanSend ID',
                        onPressed: () => copy(number),
                        icon: const Icon(
                          Icons.copy_rounded,
                          color: jade,
                          size: 19,
                        ),
                      ),
                  ],
                ),
              ),
              gap(16),
              section([
                if (friend) ...[
                  tile(
                    Icons.edit_note_rounded,
                    'Alias / Note',
                    () => edit(c),
                    detail: m.remarks[id] ?? 'Tap to set a local nickname',
                  ),
                  const Divider(indent: 68),
                ],
                ListTile(
                  leading: glyph(Icons.groups_rounded, iris),
                  title: Text('Shared Groups · ${shared.length}', style: bold(15)),
                  subtitle: shared.isEmpty
                      ? null
                      : Text(
                          shared.map(m.label).join(', '),
                          style: type(13, color: muted),
                        ),
                ),
              ]),
              gap(20),
              if (friend) ...[
                FilledButton.icon(
                  onPressed: () => Navigator.pop(c, true),
                  icon: const Icon(Icons.chat_bubble_rounded, size: 19),
                  label: const Text('Send Message'),
                  style: FilledButton.styleFrom(
                    minimumSize: const Size.fromHeight(50),
                  ),
                ),
                gap(12),
                TextButton.icon(
                  onPressed: () => deleteContact(c, m, id),
                  icon: const Icon(Icons.person_remove_alt_1_rounded, size: 18),
                  label: const Text('Remove Contact'),
                  style: TextButton.styleFrom(
                    foregroundColor: coralRose,
                  ),
                ),
              ] else ...[
                Text(
                  notFriends,
                  textAlign: TextAlign.center,
                  style: type(14, color: muted),
                ),
                gap(14),
                reAddButton(m, id),
              ],
            ],
          ),
        ),
      );
    },
  );
}
