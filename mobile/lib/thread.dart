part of 'main.dart';

Widget brokenImage() =>
    const Padding(padding: EdgeInsets.all(14), child: Text('图片读取失败'));

class Pic extends StatefulWidget {
  final String data;
  final bool crop;
  const Pic(this.data, {super.key, this.crop = false});
  @override
  State<Pic> createState() => _PicState();
}

class _PicState extends State<Pic> {
  late Uint8List bytes;
  @override
  void initState() {
    super.initState();
    bytes = base64Decode(widget.data);
  }

  @override
  void didUpdateWidget(Pic oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.data != widget.data) bytes = base64Decode(widget.data);
  }

  @override
  Widget build(BuildContext context) {
    final full = bytes;
    return GestureDetector(
      onTap: () => Navigator.push<void>(
        context,
        MaterialPageRoute(
          builder: (c) => Scaffold(
            backgroundColor: Colors.black,
            appBar: AppBar(
              backgroundColor: Colors.black,
              foregroundColor: white,
            ),
            body: InteractiveViewer(
              maxScale: 5,
              child: Center(
                child: Image.memory(
                  full,
                  fit: BoxFit.contain,
                  errorBuilder: (_, _, _) => brokenImage(),
                ),
              ),
            ),
          ),
        ),
      ),
      child: ClipRRect(
        borderRadius: rounded(13),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 225, maxWidth: 194),
          child: Image.memory(
            full,
            fit: widget.crop ? BoxFit.cover : BoxFit.contain,
            cacheWidth: 460,
            errorBuilder: (_, _, _) => brokenImage(),
          ),
        ),
      ),
    );
  }
}

Widget bubble(Entry e, {bool archived = false, bool stamp = false}) {
  final msg = e.msg;
  final mine = e.mine;
  final group = e.key == lobby;
  final label = archived ? '${e.label}  ·  ${mine ? '我' : msg.nick}' : msg.nick;
  final content = msg.photo
      ? Pic(msg.body)
      : GestureDetector(
          onLongPress: () => copy(msg.body),
          child: Container(
            decoration: BoxDecoration(
              color: mine ? const Color(0xffc4f3dd) : white,
              borderRadius: BorderRadius.only(
                topLeft: Radius.circular(mine ? 18 : 4),
                topRight: Radius.circular(mine ? 4 : 18),
                bottomLeft: const Radius.circular(18),
                bottomRight: const Radius.circular(18),
              ),
            ),
            padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 10),
            child: Text(msg.body, style: type(16).copyWith(height: 1.45)),
          ),
        );
  return Column(
    children: [
      if (stamp || archived)
        Padding(
          padding: const EdgeInsets.only(top: 10, bottom: 16),
          child: Text(
            timeAt(msg.ts, full: true),
            style: type(12, color: muted),
          ),
        ),
      Padding(
        padding: const EdgeInsets.only(bottom: 14),
        child: Row(
          mainAxisAlignment: MainAxisAlignment.start,
          crossAxisAlignment: CrossAxisAlignment.start,
          textDirection: mine ? TextDirection.rtl : TextDirection.ltr,
          children: [
            avatar(msg.nick, size: 37),
            space(9),
            Flexible(
              child: Padding(
                padding: const EdgeInsetsDirectional.symmetric(horizontal: 1),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 345),
                  child: Column(
                    crossAxisAlignment: mine
                        ? CrossAxisAlignment.end
                        : CrossAxisAlignment.start,
                    children: [
                      if (archived || group && !mine) ...[
                        Text(label, style: type(12, color: muted)),
                        gap(4),
                      ],
                      content,
                    ],
                  ),
                ),
              ),
            ),
            space(30),
          ],
        ),
      ),
    ],
  );
}

void showArchive(BuildContext context, LotusModel model) {
  Navigator.push<void>(
    context,
    MaterialPageRoute(
      builder: (c) => ListenableBuilder(
        listenable: model,
        builder: (context, _) {
          final items = model.archive.where((e) => !e.hidden).toList();
          return Scaffold(
            appBar: AppBar(
              title: const Text('本机聊天记录'),
              actions: [
                TextButton(
                  onPressed: items.isEmpty
                      ? null
                      : () async {
                          if (await confirm(
                            c,
                            '清空本机记录？',
                            '所有房间保存在本机的文字和图片都将删除，其他设备不受影响。',
                            '清空',
                          )) {
                            await model.clear();
                          }
                        },
                  child: const Text('清空'),
                ),
              ],
            ),
            body: bounded(
              SafeArea(
                child: Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.all(15),
                      child: Text(
                        '仅保存在当前设备，最多保留最近 300 条。图片较多时，较早记录会提前移除。',
                        style: type(13, color: muted),
                      ),
                    ),
                    Expanded(
                      child: items.isEmpty
                          ? Center(
                              child: Text(
                                '还没有聊天记录',
                                style: type(15, color: muted),
                              ),
                            )
                          : ListView.builder(
                              padding: const EdgeInsets.all(16),
                              reverse: true,
                              itemCount: items.length,
                              itemBuilder: (_, i) => bubble(
                                items[items.length - i - 1],
                                archived: true,
                              ),
                            ),
                    ),
                  ],
                ),
              ),
            ),
          );
        },
      ),
    ),
  );
}

class Conversation extends StatefulWidget {
  final LotusModel model;
  final String peer;
  const Conversation(this.model, this.peer, {super.key});
  @override
  State<Conversation> createState() => _ConversationState();
}

class _ConversationState extends State<Conversation> {
  final text = TextEditingController();
  final scroll = ScrollController();
  final focus = FocusNode();
  bool sending = false, emojis = false;
  LotusModel get m => widget.model;
  String get peer => widget.peer;
  bool get group => peer == lobby;
  @override
  void dispose() {
    text.dispose();
    scroll.dispose();
    focus.dispose();
    super.dispose();
  }

  Future<void> send({bool picture = false}) async {
    if (sending || !m.available(peer)) return;
    final draft = text.text;
    if (!picture && draft.trim().isEmpty) return;
    setState(() {
      sending = true;
      emojis = false;
    });
    try {
      String body = draft.trim();
      if (picture) {
        focus.unfocus();
        final bytes = await native.invokeMethod<Uint8List>('photo');
        if (!mounted || bytes == null) return;
        final yes = await showDialog<bool>(
          context: context,
          builder: (c) => AlertDialog(
            title: Text('发送给「${m.label(peer)}」', style: bold(18)),
            scrollable: true,
            content: ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 280),
              child: Image.memory(bytes, fit: BoxFit.contain),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(c, false),
                child: const Text('取消'),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(c, true),
                child: const Text('发送图片'),
              ),
            ],
          ),
        );
        if (!mounted || yes != true) return;
        body = base64Encode(bytes);
      }
      await m.link.send(peer, body, photo: picture);
      if (!mounted) return;
      if (!picture && text.text == draft) text.clear();
      if (scroll.hasClients) {
        scroll.animateTo(
          0,
          duration: const Duration(milliseconds: 200),
          curve: Curves.easeOut,
        );
      }
    } on FormatException catch (e) {
      toast(e.message);
    } on PlatformException {
      toast('读取图片失败，请选择其他照片');
    } catch (_) {
      toast('发送未确认，请检查连接');
    } finally {
      if (mounted) setState(() => sending = false);
    }
  }

  void insert(String value) {
    final sel = text.selection;
    final a = sel.isValid ? sel.start : text.text.length;
    final b = sel.isValid ? sel.end : a;
    final result = text.text.replaceRange(a, b, value);
    if (result.length > 3000) return;
    text.value = TextEditingValue(
      text: result,
      selection: TextSelection.collapsed(offset: a + value.length),
    );
  }

  Widget composer() {
    final live = m.available(peer);
    if (!live) {
      return Padding(
        padding: const EdgeInsets.all(20),
        child: Text(
          m.link.connected ? '对方已离线，等对方重新加入后再发送。' : '房间已断开，请返回首页重新加入。',
          style: type(14, color: muted),
        ),
      );
    }
    return Material(
      color: white,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(5, 9, 9, 9),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              crossAxisAlignment: CrossAxisAlignment.end,
              children: [
                IconButton(
                  tooltip: '发送图片',
                  icon: const Icon(Icons.photo_outlined, color: jade),
                  onPressed: sending ? null : () => send(picture: true),
                ),
                Expanded(
                  child: TextField(
                    controller: text,
                    focusNode: focus,
                    minLines: 1,
                    maxLines: 4,
                    textInputAction: TextInputAction.newline,
                    keyboardType: TextInputType.multiline,
                    inputFormatters: [LengthLimitingTextInputFormatter(3000)],
                    onTap: () {
                      if (emojis) setState(() => emojis = false);
                    },
                    decoration: const InputDecoration(
                      hintText: '发消息…',
                      isDense: true,
                      contentPadding: EdgeInsets.symmetric(
                        horizontal: 13,
                        vertical: 14,
                      ),
                    ),
                  ),
                ),
                IconButton(
                  tooltip: '表情',
                  icon: Icon(
                    emojis
                        ? Icons.keyboard_rounded
                        : Icons.sentiment_satisfied_alt_rounded,
                    color: ink,
                  ),
                  onPressed: () {
                    if (emojis) {
                      focus.requestFocus();
                    } else {
                      focus.unfocus();
                    }
                    setState(() => emojis = !emojis);
                  },
                ),
                ValueListenableBuilder<TextEditingValue>(
                  valueListenable: text,
                  builder: (_, v, _) => IconButton.filled(
                    tooltip: '发送',
                    onPressed: sending || v.text.trim().isEmpty
                        ? null
                        : () => send(),
                    icon: sending
                        ? busyIcon()
                        : const Icon(Icons.arrow_upward_rounded),
                  ),
                ),
              ],
            ),
            if (emojis)
              ConstrainedBox(
                constraints: const BoxConstraints(maxHeight: 152),
                child: SingleChildScrollView(
                  child: Wrap(
                    children: [
                      for (final s in const [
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
                      ])
                        IconButton(
                          onPressed: () => insert(s),
                          icon: Text(s, style: const TextStyle(fontSize: 23)),
                        ),
                    ],
                  ),
                ),
              ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
    listenable: m,
    builder: (context, _) {
      if (!m.joined) return const SizedBox.shrink();
      final list = m.history(peer);
      final live = m.available(peer);
      return Scaffold(
        appBar: AppBar(
          titleSpacing: 0,
          title: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                m.label(peer),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: bold(17),
              ),
              Text(
                !live
                    ? '已离线'
                    : group
                    ? '${m.link.members.length} 人在线'
                    : '在线  ·  由房主中转',
                style: type(12, color: live ? jade : muted),
              ),
            ],
          ),
          actions: [
            if (group && live)
              IconButton(
                onPressed: () => invite(context, m),
                tooltip: '房间信息',
                icon: const Icon(Icons.group_add_outlined),
              ),
          ],
        ),
        body: SafeArea(
          top: false,
          child: bounded(
            Column(
              children: [
                Expanded(
                  child: list.isEmpty
                      ? Center(
                          child: SingleChildScrollView(
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                avatar(m.label(peer), group: group, size: 60),
                                gap(16),
                                Text(
                                  group ? '欢迎来到房间' : '和${m.label(peer)}打个招呼吧',
                                  style: bold(17),
                                ),
                                gap(8),
                                Padding(
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                  ),
                                  child: Text(
                                    group
                                        ? '仅当前在线的成员会收到新消息'
                                        : '私聊经过房主设备，非端到端加密',
                                    textAlign: TextAlign.center,
                                    style: type(13, color: muted),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        )
                      : ListView.builder(
                          controller: scroll,
                          padding: const EdgeInsets.fromLTRB(15, 8, 15, 4),
                          reverse: true,
                          keyboardDismissBehavior:
                              ScrollViewKeyboardDismissBehavior.onDrag,
                          itemCount: list.length,
                          itemBuilder: (_, i) {
                            final j = list.length - 1 - i;
                            return bubble(
                              list[j],
                              stamp:
                                  j == 0 ||
                                  list[j].msg.ts - list[j - 1].msg.ts > 180000,
                            );
                          },
                        ),
                ),
                composer(),
              ],
            ),
          ),
        ),
      );
    },
  );
}
