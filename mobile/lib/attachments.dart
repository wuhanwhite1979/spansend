part of 'main.dart';

// A part of the composer, not a route: opening this shelf resizes the
// timeline and leaves the draft, send button and unread count accessible.
class _ChatTools extends StatelessWidget {
  final bool direct;
  final ValueChanged<String> onPick;
  const _ChatTools({required this.direct, required this.onPick});

  @override
  Widget build(BuildContext context) {
    final items = [
      ('album', 'Photos', Icons.photo_library_rounded, jade),
      ('capture', 'Camera', Icons.camera_alt_rounded, ocean),
      ('document', 'Send File', Icons.folder_rounded, const Color(0xffc6862a)),
      if (direct) ...[
        ('voice', 'Voice Call', Icons.call_rounded, jade),
        ('video', 'Video Call', Icons.videocam_rounded, iris),
      ],
    ];
    final screen = MediaQuery.sizeOf(context);
    final font = MediaQuery.textScalerOf(context).scale(12);
    return Material(
      key: const ValueKey('chatTools'),
      color: surfaceContainer,
      child: DecoratedBox(
        decoration: const BoxDecoration(
          border: Border(top: BorderSide(color: line)),
        ),
        child: LayoutBuilder(
          builder: (ctx, box) {
            final w = math.min(490.0, box.maxWidth - 16);
            final cols = w >= math.max(61.0, font * 4 + 10) * items.length
                ? items.length
                : w >= math.max(61.0, font * 4 + 10) * 3
                ? 3
                : 2;
            final tileWidth = math.min(95.0, (w / cols).floorToDouble());
            return ConstrainedBox(
              constraints: BoxConstraints(
                maxHeight: math.min(206.0, screen.height * .32),
              ),
              child: SingleChildScrollView(
                primary: false,
                padding: const EdgeInsets.fromLTRB(8, 10, 8, 12),
                child: Center(
                  child: SizedBox(
                    width: w,
                    child: Wrap(
                      alignment: WrapAlignment.center,
                      runSpacing: 4,
                      children: [
                        for (final (kind, label, icon, color) in items)
                          SizedBox(
                            width: tileWidth,
                            child: Semantics(
                              button: true,
                              child: InkWell(
                                borderRadius: rounded(14),
                                onTap: () => onPick(kind),
                                child: Padding(
                                  padding: const EdgeInsets.symmetric(
                                    vertical: 5,
                                  ),
                                  child: Column(
                                    mainAxisSize: MainAxisSize.min,
                                    children: [
                                      Ink(
                                        height: 46,
                                        width: 46,
                                        decoration: BoxDecoration(
                                          color: white,
                                          borderRadius: rounded(14),
                                          border: Border.all(
                                            color: line,
                                          ),
                                        ),
                                        child: Icon(
                                          icon,
                                          color: color,
                                          size: 23,
                                        ),
                                      ),
                                      gap(6),
                                      Text(
                                        label,
                                        style: type(12, color: ink),
                                        textAlign: TextAlign.center,
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
            );
          },
        ),
      ),
    );
  }
}

Future<String?> _albumType(
  BuildContext context,
) => showModalBottomSheet<String>(
  context: context,
  showDragHandle: true,
  builder: (c) => SafeArea(
    child: Column(
      mainAxisSize: MainAxisSize.min,
      children: [
        tile(Icons.image_outlined, 'Choose Photo', () => Navigator.pop(c, 'images')),
        tile(Icons.movie_outlined, 'Choose Video', () => Navigator.pop(c, 'videos')),
        gap(12),
      ],
    ),
  ),
);

Future<bool> _confirmFile(
  BuildContext context,
  String recipient,
  Obj info,
) async {
  final photo = info['photo'] as Uint8List?;
  final video = info['kind'] == 'video';
  return await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          scrollable: true,
          backgroundColor: white,
          title: Text('Send to $recipient', style: bold(18)),
          content: photo != null
              ? ConstrainedBox(
                  constraints: const BoxConstraints(maxHeight: 280),
                  child: ClipRRect(
                    borderRadius: rounded(14),
                    child: Image.memory(photo, fit: BoxFit.contain),
                  ),
                )
              : Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(
                      video
                          ? Icons.video_file_outlined
                          : Icons.insert_drive_file_outlined,
                      color: jade,
                      size: 48,
                    ),
                    gap(12),
                    Text(
                      info['name'],
                      style: bold(15),
                      maxLines: 4,
                      overflow: TextOverflow.ellipsis,
                    ),
                    gap(5),
                    Text(fileSize(info['size']), style: type(13, color: muted)),
                    gap(14),
                    Text('Transfer starts when the recipient taps Receive. Keep both devices online.', style: type(13, color: muted)),
                  ],
                ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Send'),
            ),
          ],
        ),
      ) ??
      false;
}

Future<void> _openAttachment(Social m, Obj p, bool watch) async {
  if (watch && m.caller != null) {
    toast('End call before playing video');
    return;
  }
  try {
    final ok = await native.invokeMethod<bool>(
      watch ? 'watchAttachment' : 'exportAttachment',
      {'key': m.transfers.key(p), 'name': p['body']},
    );
    if (ok == true && !watch) toast('File saved');
  } on PlatformException catch (e) {
    toast(e.message ?? 'Failed to open, please retry');
  } catch (_) {
    toast('Failed to open, please retry');
  }
}

class AttachmentCard extends StatelessWidget {
  final Social m;
  final Obj p;
  final bool mine;
  const AttachmentCard(this.m, this.p, {super.key, required this.mine});
  @override
  Widget build(BuildContext context) => ValueListenableBuilder<int>(
    valueListenable: m.transfers.progress,
    builder: (context, _, child) => _card(context),
  );

  Widget _card(BuildContext context) {
    final f = m.transfers;
    final speed = f.speed(p);
    final detail = f.detail(p);
    final video = p['kind'] == 'video';
    final loaded = f.present(p);
    final sending = mine ? f.sending(p) : null;
    final running = f.running(p);
    final checking = f.checking(p);
    final size = p['size'] as int;
    final bytes = f.partial[f.key(p)] ?? 0;
    final pct = size == 0 ? 0.0 : (bytes / size).clamp(0.0, 1.0);
    final online = m.net.reachable(p['from']);
    final status = loaded
        ? (video ? 'Tap to Play' : 'Save to Device')
        : mine
        ? 'Local file unavailable'
        : checking
        ? 'Verifying SHA-256…'
        : running
        ? (online ? '${(pct * 100).floor()}% · Pause' : 'Waiting for peer')
        : bytes > 0
        ? 'Resume Transfer'
        : 'Tap to Receive';
    final icon = loaded
        ? (video ? Icons.play_circle_fill_rounded : Icons.save_alt_rounded)
        : running
        ? Icons.pause_circle_outline_rounded
        : Icons.arrow_circle_down_rounded;
    final color = video ? jade : iris;
    return Material(
      color: mine ? mint : white,
      borderRadius: rounded(16),
      child: InkWell(
        borderRadius: rounded(16),
        onTap: checking || mine && !loaded
            ? null
            : () {
                if (loaded) {
                  _openAttachment(m, p, video);
                } else {
                  f.toggle(p);
                }
              },
        child: Container(
          width: 245,
          padding: const EdgeInsets.all(13),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Row(
                children: [
                  Container(
                    width: 42,
                    height: 48,
                    decoration: panel(color.withValues(alpha: .11), 12),
                    child: Icon(
                      video
                          ? Icons.movie_creation_outlined
                          : Icons.description_outlined,
                      size: 25,
                      color: color,
                    ),
                  ),
                  space(10),
                  Expanded(
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        Text(
                          p['body'],
                          style: bold(14),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                        ),
                        gap(3),
                        Text(
                          p['received'] == true
                              ? '${fileSize(size)} · Received'
                              : detail ?? fileSize(size),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                          style: type(12, color: muted),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
              if (sending != null) ...[
                gap(10),
                LinearProgressIndicator(
                  key: ValueKey('sending:${p["id"]}'),
                  value: f.fraction(p),
                  minHeight: 4,
                  borderRadius: rounded(4),
                ),
                gap(5),
                Text(sending, style: type(12, color: muted)),
              ],
              if (running || bytes > 0) ...[
                gap(11),
                LinearProgressIndicator(
                  value: checking ? null : pct,
                  minHeight: 3,
                  borderRadius: rounded(4),
                ),
              ],
              if (speed != null) ...[
                gap(5),
                Text(speed, style: type(12, color: jade), maxLines: 2),
              ],
              gap(9),
              Row(
                children: [
                  Icon(icon, color: jade, size: 17),
                  space(5),
                  Expanded(child: Text(status, style: bold(12, jade))),
                  if (loaded && video)
                    GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTap: () => _openAttachment(m, p, false),
                      child: Padding(
                        padding: const EdgeInsets.all(5),
                        child: Text('Save', style: bold(12, jade)),
                      ),
                    ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
