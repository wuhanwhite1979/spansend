part of 'main.dart';

const faces = [
  '😊',
  '😂',
  '🥰',
  '🤝',
  '👍',
  '✌️',
  '👋',
  '🌷',
  '❤️',
  '🎉',
  '☕',
  '👌',
  '🤔',
  '😄',
  '🤣',
  '🙈',
  '😍',
  '🥳',
  '📣',
  '💪',
  '😅',
  '😴',
  '😭',
  '🌙',
  '😎',
  '🙏',
  '🌹',
  '🤗',
  '✅',
  '🥹',
  '👌🏻',
  '✨',
];
Future<String?> pickPhoto() async {
  try {
    final b = await native.invokeMethod<Uint8List>('photo');
    if (b != null) return base64Encode(b);
  } on PlatformException catch (err) {
    toast(err.message ?? 'Failed to read photo');
  } catch (_) {
    toast('Failed to read photo');
  }
  return null;
}

Widget messageBody(Social m, Obj p, {bool mine = false}) {
  if (hiddenItem(p)) {
    return Text(ContentPolicy.hidden, style: type(13, color: muted));
  }
  if (isAttachment(p)) return AttachmentCard(m, p, mine: mine);
  if (p['kind'] == 'image') return Pic(p['body']);
  if (p['kind'] == 'gone') {
    return Text('Message recalled', style: type(13, color: muted));
  }
  final playing = m.playing == p['id'];
  final sound = p['kind'] == 'audio';
  final body = Container(
    padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 11),
    decoration: BoxDecoration(
      color: mine ? mint : white,
      borderRadius: BorderRadius.only(
        topLeft: Radius.circular(mine ? 17 : 4),
        topRight: Radius.circular(mine ? 4 : 17),
        bottomLeft: const Radius.circular(17),
        bottomRight: const Radius.circular(17),
      ),
    ),
    child: sound
        ? Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              Icon(
                playing
                    ? Icons.stop_circle_outlined
                    : Icons.play_circle_outline,
                color: jade,
                size: 22,
              ),
              space(8),
              for (final h in [7, 13, 19, 11, 6, 14, 18, 8, 12, 7])
                Container(
                  margin: const EdgeInsets.only(right: 3),
                  width: 2,
                  height: h.toDouble(),
                  decoration: panel(playing ? jade : muted, 3),
                ),
              space(4),
              Text('${p['seconds']}″', style: bold(14)),
            ],
          )
        : Text(p['body'], style: type(16).copyWith(height: 1.45)),
  );
  return sound ? GestureDetector(onTap: () => m.play(p), child: body) : body;
}

class Saved extends StatelessWidget {
  final Social m;
  const Saved(this.m, {super.key});
  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (c, _) => Scaffold(
      appBar: AppBar(title: const Text('Saved Items')),
      body: bounded(
        m.favorites.isEmpty
            ? const Center(child: Text('Long-press any message to save it here'))
            : ListView.builder(
                padding: const EdgeInsets.all(16),
                itemCount: m.favorites.length,
                itemBuilder: (c, i) {
                  final p = m.favorites[i];
                  return Padding(
                    padding: const EdgeInsets.only(bottom: 14),
                    child: section([
                      ListTile(
                        title: Text(p['name']),
                        subtitle: Text(timeAt(p['at'], full: true)),
                        trailing: IconButton(
                          tooltip: 'Remove bookmark',
                          onPressed: () {
                            m.favorites.removeAt(i);
                            m.change();
                          },
                          icon: const Icon(Icons.bookmark, color: jade),
                        ),
                      ),
                      Padding(
                        padding: const EdgeInsets.all(12),
                        child: messageBody(m, p),
                      ),
                    ]),
                  );
                },
              ),
      ),
    ),
  );
}

class ChatPage extends StatefulWidget {
  final Social m;
  final String id;
  const ChatPage(this.m, this.id, {super.key});
  @override
  State<ChatPage> createState() => _ChatPageState();
}

class _ChatPageState extends State<ChatPage> with WidgetsBindingObserver {
  Social get m => widget.m;
  String get id => widget.id;
  bool get group => m.groups.containsKey(id);
  bool get notAdded => !group && !m.friends.containsKey(id);
  void invite() => requireFriend(context, m, id);
  final text = TextEditingController(),
      focus = FocusNode(),
      scroll = ScrollController(keepScrollOffset: false);
  bool voice = false, emojis = false, capturing = false, _selecting = false;
  final _selectedIds = <String>{};
  String? draftError;
  VoiceChoice action = VoiceChoice.send;
  Timer? timer;
  int seconds = 0;
  // Track one finger for the entire recording, including when the overlay
  // appears. A platform long-press detector waits and may reject early motion.
  int? _voicePointer;
  Offset _voiceOrigin = Offset.zero;
  Duration _voiceDown = Duration.zero;
  final _voiceClock = Stopwatch();
  static const _minimumVoiceMs = 380;
  int token = 0;
  Future<void>? startJob;
  late final Social owner;
  @override
  void initState() {
    super.initState();
    owner = widget.m;
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (capturing && state != AppLifecycleState.resumed) {
      unawaited(finish(discard: true));
    }
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    timer?.cancel();
    if (capturing) {
      token++;
      owner.recording = false;
      rtc.invokeMethod('finishRecord', {'send': false});
    }
    if (owner.playing != null) rtc.invokeMethod('stop');
    text.dispose();
    focus.dispose();
    scroll.dispose();
    super.dispose();
  }

  void send(String body, [String kind = 'text', int sec = 0]) {
    if (body.trim().isEmpty) return;
    if (notAdded) {
      invite();
      return;
    }
    try {
      m.chat(id, body.trim(), kind: kind, seconds: sec);
      if (kind == 'text') {
        text.clear();
        if (draftError != null) setState(() => draftError = null);
      }
      latest();
    } on FormatException catch (e) {
      if (kind == 'text' && e.message == ContentPolicy.notice) {
        setState(() => draftError = e.message);
      } else {
        toast(e.message);
      }
    }
  }

  bool preparing = false, more = false;
  void closeTools() {
    if (more || emojis) {
      setState(() {
        more = false;
        emojis = false;
      });
    }
  }

  void toggleTools() {
    if (preparing || capturing) return;
    focus.unfocus();
    setState(() {
      voice = false;
      emojis = false;
      more = !more;
    });
  }

  Future<void> attach(String source) async {
    if (preparing || capturing || !more) return;
    closeTools();
    if (notAdded) {
      invite();
      return;
    }
    if (source == 'voice' || source == 'video') {
      if (group) return;
      if (m.caller != null) {
        toast('A call is already in progress');
        return;
      }
      await m.call(id, video: source == 'video');
      return;
    }
    if (m.caller != null && source == 'capture') {
      toast('End call before using camera');
      return;
    }
    final mid = secret();
    final key = transferKey(m.me, mid);
    final app = m;
    bool sent = false;
    setState(() => preparing = true);
    try {
      Future<Obj?> pick(String mode) => native.invokeMapMethod<String, dynamic>(
        'attachment',
        {'source': mode, 'key': key},
      );
      Obj? data = await pick(source);
      if (!mounted || data == null) return;
      if (data['chooseType'] == true) {
        final kind = await _albumType(context);
        if (!mounted || kind == null) return;
        data = await pick(kind);
        if (!mounted || data == null) return;
      }
      if (notAdded) {
        invite();
        return;
      }
      setState(() => preparing = false);
      final image = data['photo'] as Uint8List?;
      final ok = await _confirmFile(context, m.label(id), data);
      if (!mounted || !ok) return;
      if (notAdded) {
        invite();
        return;
      }
      if (image != null) {
        send(base64Encode(image), 'image');
        return;
      }
      m.transfers.send(id, mid, data);
      sent = true;
      latest();
    } on PlatformException catch (e) {
      toast(e.message ?? 'Selection failed, please retry');
    } on FormatException catch (e) {
      toast(e.message);
    } catch (_) {
      toast('Failed to prepare attachment');
    } finally {
      if (!sent) unawaited(app.transfers.discard(key));
      if (mounted) setState(() => preparing = false);
    }
  }

  void insert(String s) {
    final sel = text.selection;
    final a = sel.isValid ? sel.start : text.text.length;
    final result = text.text.replaceRange(a, sel.isValid ? sel.end : a, s);
    if (result.length <= 3000) {
      text.value = TextEditingValue(
        text: result,
        selection: TextSelection.collapsed(offset: a + s.length),
      );
    }
  }

  void _voiceMove(PointerMoveEvent e) {
    if (!capturing || e.pointer != _voicePointer) return;
    final next = voiceChoice(
      e.position,
      e.position - _voiceOrigin,
      MediaQuery.sizeOf(context).width,
    );
    if (next != action) {
      setState(() => action = next);
      unawaited(HapticFeedback.selectionClick().catchError((_) {}));
    }
  }

  void begin(PointerDownEvent e) {
    if (e.buttons != 1 ||
        capturing ||
        m.caller != null ||
        m.recording ||
        preparing) {
      return;
    }
    if (notAdded) {
      invite();
      return;
    }
    _voicePointer = e.pointer;
    _voiceOrigin = e.position;
    _voiceDown = e.timeStamp;
    _voiceClock
      ..reset()
      ..start();
    final n = ++token;
    m.recording = true;
    setState(() {
      capturing = true;
      action = VoiceChoice.send;
      seconds = 0;
    });
    startJob = rtc.invokeMethod<void>('startRecord').catchError((_) {
      if (n == token && mounted) {
        _voicePointer = null;
        _voiceClock.stop();
        m.recording = false;
        timer?.cancel();
        setState(() => capturing = false);
        toast('Failed to start recording — check microphone permission');
      }
    });
    timer = Timer.periodic(const Duration(seconds: 1), (t) {
      if (t.tick >= 45) {
        finish();
      } else if (mounted) {
        setState(() => seconds = t.tick);
      }
    });
  }

  Future<void> finish({bool discard = false, Duration? up}) async {
    if (!capturing) return;
    _voicePointer = null;
    _voiceClock.stop();
    final n = token;
    timer?.cancel();
    final span = up == null ? 0 : (up - _voiceDown).inMilliseconds;
    final elapsed = span > 0
        ? span
        : math.max(_voiceClock.elapsedMilliseconds, seconds * 1000);
    final decision = discard ? VoiceChoice.cancel : action;
    final keep = decision != VoiceChoice.cancel && elapsed >= _minimumVoiceMs;
    setState(() => capturing = false);
    Uint8List? raw;
    try {
      await startJob;
      raw = await rtc.invokeMethod<Uint8List>('finishRecord', {'send': keep});
    } catch (_) {
      if (mounted) toast('Recording failed');
      return;
    } finally {
      owner.recording = false;
    }
    if (!mounted || n != token || decision == VoiceChoice.cancel) return;
    if (!keep || raw == null || raw.isEmpty) {
      if (elapsed >= 180) {
        toast(elapsed < _minimumVoiceMs ? 'Recording too short' : 'Voice recording failed');
      }
      return;
    }
    final audio = raw;
    if (decision == VoiceChoice.edit) {
      final result = await showModalBottomSheet<(bool, String)>(
        context: context,
        useSafeArea: true,
        isScrollControlled: true,
        backgroundColor: white,
        showDragHandle: true,
        builder: (_) => _VoiceEditor(audio),
      );
      if (result == null || !mounted || token != n) return;
      if (!result.$1) {
        if (notAdded) {
          invite();
          return;
        }
        if (attempt(() => m.chat(id, result.$2))) latest();
        return;
      }
    }
    send(base64Encode(audio), 'audio', (elapsed / 1000).ceil().clamp(1, 45));
  }

  Future<void> toggle() async {
    if (!voice && !await m.mic()) return;
    if (!mounted) return;
    setState(() {
      voice = !voice;
      emojis = false;
      more = false;
    });
    if (voice) {
      focus.unfocus();
    } else {
      focus.requestFocus();
    }
  }

  Widget composer() => Material(
    color: white,
    child: Padding(
      padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 8),
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (draftError != null && !voice)
            Padding(
              padding: const EdgeInsets.only(bottom: 6),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  draftError!,
                  style: type(13, color: coralRose),
                ),
              ),
            ),
          Row(
            crossAxisAlignment: CrossAxisAlignment.end,
            children: [
              IconButton(
                tooltip: voice ? 'Keyboard' : 'Voice message',
                onPressed: capturing
                    ? null
                    : notAdded
                    ? invite
                    : toggle,
                icon: Icon(
                  voice ? Icons.keyboard_outlined : Icons.mic_none_rounded,
                  color: jade,
                ),
              ),
              Expanded(
                child: voice
                    ? Listener(
                        behavior: HitTestBehavior.opaque,
                        onPointerDown: begin,
                        onPointerMove: _voiceMove,
                        onPointerUp: (e) {
                          if (e.pointer == _voicePointer) {
                            unawaited(finish(up: e.timeStamp));
                          }
                        },
                        onPointerCancel: (e) {
                          if (e.pointer == _voicePointer) {
                            unawaited(finish(discard: true));
                          }
                        },
                        child: Semantics(
                          button: true,
                          hint: 'Hold to record, release to send, slide left to cancel',
                          child: Container(
                            height: 48,
                            alignment: Alignment.center,
                            decoration: panel(capturing ? mint : canvas, 12),
                            child: Text(
                              capturing ? 'Release to Send' : 'Hold to Talk',
                              style: bold(15),
                            ),
                          ),
                        ),
                      )
                    : TextField(
                        controller: text,
                        focusNode: focus,
                        onChanged: (_) {
                          if (draftError != null) {
                            setState(() => draftError = null);
                          }
                        },
                        minLines: 1,
                        maxLines: 4,
                        inputFormatters: [
                          LengthLimitingTextInputFormatter(3000),
                        ],
                        onTap: closeTools,
                        decoration: const InputDecoration(
                          hintText: 'Message…',
                          isDense: true,
                          contentPadding: EdgeInsets.symmetric(
                            horizontal: 12,
                            vertical: 14,
                          ),
                        ),
                      ),
              ),
              IconButton(
                tooltip: 'Emoji',
                onPressed: capturing
                    ? null
                    : () {
                        if (emojis) {
                          focus.requestFocus();
                        } else {
                          focus.unfocus();
                        }
                        setState(() {
                          emojis = !emojis;
                          more = false;
                          voice = false;
                        });
                      },
                icon: Icon(
                  emojis
                      ? Icons.keyboard
                      : Icons.sentiment_satisfied_alt_rounded,
                ),
              ),
              IconButton(
                tooltip: 'Attachments',
                onPressed: capturing || preparing
                    ? null
                    : notAdded
                    ? invite
                    : toggleTools,
                icon: preparing
                    ? const SizedBox.square(
                        dimension: 20,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      )
                    : AnimatedRotation(
                        duration: const Duration(milliseconds: 180),
                        turns: more ? .125 : 0,
                        child: const Icon(
                          Icons.add_circle_outline_rounded,
                          color: jade,
                          size: 28,
                        ),
                      ),
              ),
              ValueListenableBuilder(
                valueListenable: text,
                builder: (c, v, _) => v.text.trim().isNotEmpty && !voice
                    ? Padding(
                        padding: const EdgeInsets.only(right: 4, bottom: 4),
                        child: Tooltip(
                          message: 'Send',
                          child: FilledButton(
                            onPressed: () => send(v.text),
                            style: FilledButton.styleFrom(
                              backgroundColor: jade,
                              minimumSize: const Size(58, 40),
                              padding: const EdgeInsets.symmetric(
                                horizontal: 11,
                              ),
                              shape: RoundedRectangleBorder(
                                borderRadius: rounded(12),
                              ),
                            ),
                            child: Text('Send', style: bold(15, white)),
                          ),
                        ),
                      )
                    : const SizedBox.shrink(),
              ),
            ],
          ),
          if (emojis)
            ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: MediaQuery.sizeOf(context).height * .22,
              ),
              child: SingleChildScrollView(
                child: Wrap(
                  children: [
                    for (final face in faces)
                      IconButton(
                        onPressed: () => insert(face),
                        icon: Text(face, style: const TextStyle(fontSize: 23)),
                      ),
                  ],
                ),
              ),
            ),
        ],
      ),
    ),
  );
  bool _canForwardItem(Obj p) =>
      !hiddenItem(p) &&
      p['kind'] != 'gone' &&
      (!isAttachment(p) || m.transfers.present(p));

  void _exitSelect() {
    if (!_selecting) return;
    setState(() {
      _selecting = false;
      _selectedIds.clear();
    });
  }

  Future<void> _openForwardSheet(List<Obj> msgs, {bool merged = false}) async {
    final targets = <String>[
      ...m.friends.keys,
      ...m.groups.keys,
    ];
    if (targets.isEmpty) {
      toast('No contacts or groups available');
      return;
    }
    final picked = <String>{};
    final searchCtl = TextEditingController();
    final commentCtl = TextEditingController();
    var busy = false;
    await showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: white,
      builder: (sheet) => StatefulBuilder(
        builder: (c, refresh) {
          final q = searchCtl.text.trim().toLowerCase();
          final filtered = targets.where((tid) {
            if (q.isEmpty) return true;
            return m.label(tid).toLowerCase().contains(q) ||
                (m.numbers[tid]?.toLowerCase().contains(q) ?? false);
          }).toList();
          return SafeArea(
            child: Padding(
              padding: EdgeInsets.fromLTRB(
                16,
                0,
                16,
                MediaQuery.viewInsetsOf(c).bottom + 14,
              ),
              child: ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: MediaQuery.sizeOf(c).height * .82,
                ),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Row(
                      children: [
                        Expanded(
                          child: Text(
                            merged && msgs.length > 1
                                ? 'Forward Merged (${msgs.length})'
                                : msgs.length > 1
                                ? 'Forward One-by-One (${msgs.length})'
                                : 'Forward To',
                            style: bold(18),
                          ),
                        ),
                        TextButton(
                          onPressed: busy ? null : () => Navigator.pop(sheet),
                          child: const Text('Cancel'),
                        ),
                      ],
                    ),
                    gap(8),
                    TextField(
                      controller: searchCtl,
                      onChanged: (_) => refresh(() {}),
                      decoration: const InputDecoration(
                        hintText: 'Search devices, contacts, groups…',
                        prefixIcon: Icon(Icons.search_rounded, size: 20),
                        isDense: true,
                      ),
                    ),
                    gap(8),
                    Container(
                      padding: const EdgeInsets.all(10),
                      decoration: panel(canvas, 12),
                      child: Text(
                        msgs.length == 1
                            ? summary(msgs.single)
                            : '${msgs.length} selected: ${msgs.take(3).map(summary).join(" / ")}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                        style: type(13, color: muted),
                      ),
                    ),
                    gap(8),
                    Flexible(
                      child: filtered.isEmpty
                          ? Center(
                              child: Padding(
                                padding: const EdgeInsets.all(20),
                                child: Text(
                                  'No matching contacts or groups',
                                  style: type(14, color: muted),
                                ),
                              ),
                            )
                          : ListView.builder(
                              shrinkWrap: true,
                              itemCount: filtered.length,
                              itemBuilder: (_, i) {
                                final tid = filtered[i];
                                final isGroup = m.groups.containsKey(tid);
                                final checked = picked.contains(tid);
                                final status = isGroup
                                    ? '${m.groups[tid]!['members'].length} members'
                                    : m.net.live.contains(tid)
                                    ? 'Direct P2P'
                                    : m.net.isRelayed(tid)
                                    ? 'Encrypted Relay'
                                    : 'Contact';
                                return CheckboxListTile(
                                  value: checked,
                                  dense: true,
                                  controlAffinity:
                                      ListTileControlAffinity.leading,
                                  activeColor: jade,
                                  secondary: face(
                                    m,
                                    tid,
                                    group: isGroup,
                                    size: 36,
                                    live: !isGroup && m.net.reachable(tid),
                                  ),
                                  title: Text(
                                    m.label(tid),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: bold(15),
                                  ),
                                  subtitle: Text(
                                    status,
                                    style: type(12, color: muted),
                                  ),
                                  onChanged: busy
                                      ? null
                                      : (v) => refresh(() {
                                          if (v == true) {
                                            picked.add(tid);
                                          } else {
                                            picked.remove(tid);
                                          }
                                        }),
                                );
                              },
                            ),
                    ),
                    gap(8),
                    TextField(
                      controller: commentCtl,
                      maxLength: 200,
                      decoration: const InputDecoration(
                        hintText: 'Add a note (optional)…',
                        isDense: true,
                        counterText: '',
                      ),
                    ),
                    gap(10),
                    FilledButton(
                      onPressed: busy || picked.isEmpty
                          ? null
                          : () async {
                              refresh(() => busy = true);
                              try {
                                final res = await m.forwardMessages(
                                  picked,
                                  msgs,
                                  merged: merged,
                                  comment: commentCtl.text,
                                );
                                if (sheet.mounted) Navigator.pop(sheet);
                                _exitSelect();
                                if (res.skipped.isNotEmpty) {
                                  toast(
                                    'Forwarded ${res.sent}, skipped ${res.skipped.length} (${res.skipped.first})',
                                  );
                                } else {
                                  toast('Forwarded to ${picked.length} chat(s)');
                                }
                              } on FormatException catch (e) {
                                toast(e.message);
                                if (sheet.mounted) refresh(() => busy = false);
                              } catch (_) {
                                toast('Forward failed, please retry');
                                if (sheet.mounted) refresh(() => busy = false);
                              }
                            },
                      style: FilledButton.styleFrom(
                        backgroundColor: jade,
                        minimumSize: const Size.fromHeight(44),
                        shape: RoundedRectangleBorder(
                          borderRadius: rounded(12),
                        ),
                      ),
                      child: Text(
                        busy
                            ? 'Forwarding…'
                            : picked.isEmpty
                            ? 'Send'
                            : 'Send (${picked.length})',
                        style: bold(15, white),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    );
    searchCtl.dispose();
    commentCtl.dispose();
  }

  Widget _selectBar(List<Obj> list) {
    final chosen = list
        .where((item) => _selectedIds.contains(item['id']))
        .toList();
    return Material(
      color: white,
      child: Container(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: line)),
        ),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
        child: Row(
          children: [
            Expanded(
              child: Text('${chosen.length} selected', style: bold(14)),
            ),
            TextButton(
              onPressed: _exitSelect,
              child: const Text('Cancel'),
            ),
            space(4),
            OutlinedButton(
              onPressed: chosen.isEmpty
                  ? null
                  : () => _openForwardSheet(chosen, merged: true),
              child: const Text('Merged'),
            ),
            space(6),
            FilledButton(
              onPressed: chosen.isEmpty
                  ? null
                  : () => _openForwardSheet(chosen, merged: false),
              style: FilledButton.styleFrom(backgroundColor: jade),
              child: Text('Forward', style: bold(14, white)),
            ),
          ],
        ),
      ),
    );
  }

  void actions(Obj p) => showModalBottomSheet<void>(
    context: context,
    showDragHandle: true,
    builder: (c) => SafeArea(
      child: Column(
        mainAxisSize: MainAxisSize.min,
        children: [
          if (!hiddenItem(p) && p['kind'] == 'text')
            tile(Icons.copy, 'Copy', () {
              Navigator.pop(c);
              copy(p['body']);
            }),
          if (_canForwardItem(p))
            tile(Icons.shortcut_rounded, 'Forward', () {
              Navigator.pop(c);
              unawaited(_openForwardSheet([p], merged: false));
            }),
          if (_canForwardItem(p))
            tile(Icons.checklist_rounded, 'Multi-Select', () {
              Navigator.pop(c);
              focus.unfocus();
              closeTools();
              setState(() {
                _selecting = true;
                _selectedIds
                  ..clear()
                  ..add(p['id'] as String);
              });
            }),
          if (!hiddenItem(p) && isAttachment(p) && m.transfers.present(p))
            tile(Icons.save_alt_rounded, 'Save to Device', () {
              Navigator.pop(c);
              _openAttachment(m, p, false);
            }),
          if (!hiddenItem(p) && !isAttachment(p))
            tile(Icons.bookmark_outline_rounded, 'Save', () {
              Navigator.pop(c);
              m.favorites.removeWhere((x) => x['id'] == p['id']);
              m.favorites.insert(0, Obj.of(p));
              if (m.favorites.length > 30) m.favorites.removeLast();
              m.change();
              toast('Saved');
            }),
          if (p['from'] == m.me && nowMs() - p['at'] < 120000)
            tile(Icons.undo_rounded, 'Recall', () {
              Navigator.pop(c);
              attempt(() => m.revoke(p));
            }),
          tile(Icons.delete_outline, 'Delete Locally', () {
            Navigator.pop(c);
            m.transfers.remove(p);
            m.items.remove(p);
            m.change();
          }, color: Colors.red),
          gap(12),
        ],
      ),
    ),
  );
  void info() {
    final g = m.groups[id]!;
    final admin = g['owner'] == m.me;
    final memberIds = m.members(id).toList();
    showModalBottomSheet<void>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (c) => SafeArea(
        child: ConstrainedBox(
          constraints: BoxConstraints(
            maxHeight: MediaQuery.sizeOf(c).height * .76,
          ),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Text('${g['name']} · ${memberIds.length} members', style: bold(19)),
              gap(10),
              if (admin)
                tile(Icons.group_add_outlined, 'Invite to Group', () {
                  Navigator.pop(c);
                  chooseGroup(context, m, id);
                }),
              Flexible(
                child: ListView.builder(
                  shrinkWrap: true,
                  itemCount: memberIds.length,
                  itemBuilder: (_, i) {
                    final s = memberIds[i];
                    return ListTile(
                      leading: face(
                        m,
                        s,
                        size: 36,
                        live: m.net.reachable(s),
                      ),
                      title: Text(m.label(s)),
                      trailing: s == g['owner']
                          ? const Text('Owner')
                          : s == m.me
                          ? const Text('Me')
                          : m.friends.containsKey(s)
                          ? null
                          : TextButton(
                              onPressed: () {
                                if (attempt(() => m.add(s))) {
                                  Navigator.pop(c);
                                  toast('Request sent');
                                }
                              },
                              child: const Text('Add'),
                            ),
                    );
                  },
                ),
              ),
              const Divider(),
              tile(Icons.exit_to_app, admin ? 'Disband Group' : 'Leave Group', () async {
                Navigator.pop(c);
                if (await confirm(
                      context,
                      admin ? 'Disband group?' : 'Leave group?',
                      'Local group history will be removed and members notified when online.',
                      'Confirm',
                    ) &&
                    mounted) {
                  if (attempt(() => m.leave(id))) Navigator.pop(context);
                }
              }, color: Colors.red),
            ],
          ),
        ),
      ),
    );
  }

  bool _follow = true, _scheduled = false, _dragging = false;
  void latest() {
    if (!_follow) setState(() => _follow = true);
    _dragging = false;
    _scrollToEnd();
  }

  void _scrollToEnd() {
    if (_scheduled || !_follow || _dragging) return;
    _scheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _scheduled = false;
      if (!mounted || !scroll.hasClients || !_follow || _dragging) return;
      final metrics = scroll.position;
      if (metrics.hasContentDimensions && metrics.extentAfter > .5) {
        scroll.jumpTo(metrics.maxScrollExtent);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  Widget messages(List<Obj> list) {
    _scrollToEnd();
    return Stack(
      fit: StackFit.expand,
      children: [
        NotificationListener<ScrollMetricsNotification>(
          onNotification: (n) {
            // Delayed image decoding, resizing the keyboard and long, lazily
            // built histories can all change the final extent after layout.
            if (n.depth == 0 && n.metrics.extentAfter > .5) _scrollToEnd();
            return false;
          },
          child: NotificationListener<ScrollNotification>(
            onNotification: (n) {
              if (n.depth != 0) return false;
              if (n is ScrollStartNotification && n.dragDetails != null) {
                _dragging = true;
              }
              if (n is ScrollUpdateNotification && n.dragDetails != null) {
                _dragging = true;
              }
              if (n is ScrollEndNotification && _dragging) {
                _dragging = false;
                final follow = n.metrics.extentAfter < 28;
                if (_follow != follow) setState(() => _follow = follow);
              }
              return false;
            },
            child: ListView.builder(
              key: const ValueKey('timeline'),
              controller: scroll,
              padding: const EdgeInsets.fromLTRB(14, 14, 14, 3),
              keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
              itemCount: list.length,
              itemBuilder: (c, i) => lineItem(
                list[i],
                i == 0 || list[i]['at'] - list[i - 1]['at'] > 180000,
              ),
            ),
          ),
        ),
        if (!_follow)
          Positioned(
            bottom: 12,
            right: 14,
            child: Material(
              color: white,
              elevation: 2,
              shape: const CircleBorder(),
              child: IconButton(
                tooltip: 'Jump to latest',
                icon: const Icon(Icons.arrow_downward_rounded, color: jade),
                onPressed: latest,
              ),
            ),
          ),
      ],
    );
  }

  Widget lineItem(Obj p, bool stamp) {
    final mine = p['from'] == m.me;
    final name = m.allowed(p['from']) || mine
        ? m.label(p['from'])
        : p['name'] as String;
    final n = mine ? m.pending(p['id']) : 0;
    final canSelect = _canForwardItem(p);
    final selected = _selectedIds.contains(p['id']);
    final rowWidget = Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      textDirection: mine ? TextDirection.rtl : TextDirection.ltr,
      children: [
        contactFace(
          context,
          m,
          p['from'],
          size: 38,
          fallback: name,
          tag: 'messageAvatar:${p['id']}',
        ),
        space(9),
        Flexible(
          child: Column(
            crossAxisAlignment: mine
                ? CrossAxisAlignment.end
                : CrossAxisAlignment.start,
            children: [
              if (group && !mine) ...[
                Text(name, style: type(12, color: muted)),
                gap(4),
              ],
              GestureDetector(
                onTap: _selecting && canSelect
                    ? () => setState(() {
                        final mid = p['id'] as String;
                        if (selected) {
                          _selectedIds.remove(mid);
                        } else {
                          _selectedIds.add(mid);
                        }
                      })
                    : null,
                onLongPress: _selecting || p['kind'] == 'gone'
                    ? null
                    : () => actions(p),
                child: AbsorbPointer(
                  absorbing: _selecting,
                  child: messageBody(m, p, mine: mine),
                ),
              ),
              if (mine && p['failed'] == true)
                Text(
                  'Failed',
                  style: type(12, color: coralRose),
                ),
              if (n > 0)
                Text(
                  group
                      ? '$n pending'
                      : m.net.reachable(id)
                      ? 'Sending…'
                      : !m.net.online
                      ? 'Offline'
                      : 'Queued',
                  style: type(11, color: muted),
                ),
            ],
          ),
        ),
        space(28),
      ],
    );
    return Column(
      children: [
        if (stamp)
          Padding(
            padding: const EdgeInsets.only(top: 10, bottom: 18),
            child: Text(
              timeAt(p['at'], full: true),
              style: type(12, color: muted),
            ),
          ),
        Padding(
          padding: const EdgeInsets.only(bottom: 15),
          child: _selecting
              ? Row(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Checkbox(
                      value: selected,
                      activeColor: jade,
                      onChanged: canSelect
                          ? (v) => setState(() {
                              final mid = p['id'] as String;
                              if (v == true) {
                                _selectedIds.add(mid);
                              } else {
                                _selectedIds.remove(mid);
                              }
                            })
                          : null,
                    ),
                    Expanded(child: rowWidget),
                  ],
                )
              : rowWidget,
        ),
      ],
    );
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: m,
    builder: (c, _) {
      if (!group && !m.knownPeer(id)) {
        return Scaffold(
          appBar: AppBar(),
          body: const Center(child: Text('Conversation ended')),
        );
      }
      final list = m.history(id);
      final live = m.net.live.contains(id);
      final relayed = m.net.isRelayed(id);
      final title = group
          ? '${m.groups[id]!['members'].length} members'
          : notAdded
          ? 'Not connected'
          : live
          ? 'Direct P2P'
          : relayed
          ? 'Encrypted Relay'
          : !m.net.online
          ? 'Connecting…'
          : 'Auto-connecting…';
      return PopScope(
        canPop:
            !_selecting &&
            !capturing &&
            !more &&
            !emojis &&
            (m.caller == null || m.minimized),
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop && _selecting) {
            _exitSelect();
            return;
          }
          if (!didPop && capturing) {
            finish(discard: true);
            return;
          }
          if (!didPop && m.canMinimize) {
            m.showCall(false);
            return;
          }
          if (!didPop) closeTools();
        },
        child: Stack(
          fit: StackFit.expand,
          children: [
            Scaffold(
              appBar: AppBar(
                leadingWidth: m.count == 0 ? 48 : 85,
                leading: m.count == 0
                    ? const BackButton()
                    : InkWell(
                        onTap: () => Navigator.maybePop(c),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            const SizedBox(width: 37, child: BackButton()),
                            Flexible(
                              child: Container(
                                key: const ValueKey('chatUnread'),
                                padding: const EdgeInsets.symmetric(
                                  horizontal: 9,
                                  vertical: 3,
                                ),
                                decoration: panel(surfaceContainer, 14),
                                child: Text(
                                  m.count > 99 ? '99+' : '${m.count}',
                                  style: bold(13, ink),
                                ),
                              ),
                            ),
                            space(6),
                          ],
                        ),
                      ),
                titleSpacing: 0,
                title: Row(
                  children: [
                    if (!group) ...[
                      contactFace(c, m, id, size: 36, tag: 'chatAvatar'),
                      space(10),
                    ],
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            m.label(id),
                            style: bold(17),
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                          ),
                          Text(
                            title,
                            style: type(
                              12,
                              color: live || relayed || group ? jade : muted,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                actions: [
                  if (group) ...[
                    IconButton(
                      tooltip: 'Group Members',
                      onPressed: info,
                      icon: const Icon(Icons.group_outlined, color: jade),
                    ),
                    space(8),
                  ],
                ],
              ),
              body: SafeArea(
                top: false,
                child: bounded(
                  Column(
                    children: [
                      Expanded(
                        child: GestureDetector(
                          behavior: HitTestBehavior.opaque,
                          onTap: () {
                            focus.unfocus();
                            closeTools();
                          },
                          child: list.isEmpty
                              ? Center(
                                  child: Text(
                                    group ? 'Say hi to the group' : 'Send a message or file',
                                    style: type(14, color: muted),
                                  ),
                                )
                              : messages(list),
                        ),
                      ),
                      if (notAdded)
                        Container(
                          color: white,
                          padding: const EdgeInsets.symmetric(
                            horizontal: 14,
                            vertical: 6,
                          ),
                          child: Row(
                            children: [
                              Expanded(
                                child: Text(
                                  notFriends,
                                  style: type(13, color: muted),
                                ),
                              ),
                              space(8),
                              reAddButton(m, id),
                            ],
                          ),
                        ),
                      if (_selecting)
                        _selectBar(list)
                      else
                        composer(),
                      AnimatedSize(
                        duration: const Duration(milliseconds: 185),
                        reverseDuration: const Duration(milliseconds: 130),
                        curve: Curves.easeOutCubic,
                        alignment: Alignment.topCenter,
                        child:
                            !_selecting &&
                                more &&
                                !notAdded &&
                                MediaQuery.viewInsetsOf(context).bottom == 0
                            ? _ChatTools(direct: !group, onPick: attach)
                            : const SizedBox(width: double.infinity),
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (capturing)
              AbsorbPointer(child: RecordingOverlay(action, seconds)),
          ],
        ),
      );
    },
  );
}
