part of 'main.dart';

Widget face(
  Social m,
  String id, {
  double size = 48,
  bool group = false,
  bool live = false,
  String? fallback,
}) {
  Widget placeholder() =>
      avatar(fallback ?? m.label(id), size: size, group: group, live: live);
  final data = m.portraits[id];
  if (data == null || group) return placeholder();
  return Stack(
    children: [
      ClipRRect(
        borderRadius: rounded(12),
        child: Image.memory(
          data,
          width: size,
          height: size,
          cacheWidth: 224,
          fit: BoxFit.cover,
          errorBuilder: (_, _, _) => placeholder(),
        ),
      ),
      if (live)
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: 13,
            height: 13,
            decoration: BoxDecoration(
              color: jade,
              shape: BoxShape.circle,
              border: Border.all(color: white, width: 2),
            ),
          ),
        ),
    ],
  );
}

Widget editFace(BuildContext c, Social m) => Semantics(
  button: true,
  label: 'Change Avatar',
  child: GestureDetector(
    key: const ValueKey('editFace'),
    behavior: HitTestBehavior.opaque,
    onTap: () => portraitMenu(c, m),
    child: Stack(
      children: [
        face(m, m.me, size: 54),
        Positioned(
          bottom: 0,
          right: 0,
          child: Container(
            padding: const EdgeInsets.all(3),
            decoration: BoxDecoration(
              color: jade,
              shape: BoxShape.circle,
              border: Border.all(color: white, width: 1.6),
            ),
            child: const Icon(Icons.camera_alt_rounded, color: white, size: 13),
          ),
        ),
      ],
    ),
  ),
);

Future<void> portraitMenu(BuildContext c, Social m) async {
  final action = await showModalBottomSheet<String>(
    context: c,
    showDragHandle: true,
    isScrollControlled: true,
    useSafeArea: true,
    builder: (ctx) => SafeArea(
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text('My Avatar', style: bold(19)),
            gap(22),
            face(m, m.me, size: 138),
            gap(18),
            Text('Your new avatar syncs with paired devices once connected', style: type(13, color: muted)),
            gap(16),
            tile(
              Icons.add_photo_alternate_outlined,
              'Choose from Gallery',
              () => Navigator.pop(ctx, 'choose'),
            ),
            if (m.portraits.containsKey(m.me))
              tile(
                Icons.restart_alt,
                'Reset to Default',
                () => Navigator.pop(ctx, 'reset'),
              ),
            TextButton(
              onPressed: () => Navigator.pop(ctx),
              child: const Text('Cancel'),
            ),
          ],
        ),
      ),
    ),
  );
  if (action == null || !c.mounted) return;
  if (action == 'reset') {
    m.setPortrait(null);
    toast('Avatar reset to default');
    return;
  }
  try {
    final source = await native.invokeMethod<Uint8List>('photo');
    if (source == null || !c.mounted) return;
    final codec = await ui.instantiateImageCodec(source);
    final frame = await codec.getNextFrame();
    codec.dispose();
    if (!c.mounted) {
      frame.image.dispose();
      return;
    }
    final saved = await page<Uint8List>(c, CropAvatar(source, frame.image));
    if (saved != null && c.mounted && attempt(() => m.setPortrait(saved))) {
      toast('Avatar updated');
    }
  } catch (_) {
    toast('Failed to read photo, please try again');
  }
}

class CropAvatar extends StatefulWidget {
  final Uint8List source;
  final ui.Image image;
  const CropAvatar(this.source, this.image, {super.key});
  @override
  State<CropAvatar> createState() => _CropAvatarState();
}

class _CropAvatarState extends State<CropAvatar> {
  final matrix = TransformationController();
  bool busy = false;
  double side = 0;
  double get short => widget.image.width < widget.image.height
      ? widget.image.width.toDouble()
      : widget.image.height.toDouble();
  double get width => widget.image.width / short * side;
  double get height => widget.image.height / short * side;
  void center() {
    matrix.value = Matrix4.translationValues(
      (side - width) / 2,
      (side - height) / 2,
      0,
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.sizeOf(context);
    final w = (size.width - 36).clamp(120.0, 420.0);
    final h = (size.height - 210).clamp(120.0, 420.0);
    final next = w < h ? w : h;
    if (side != next) {
      side = next;
      center();
    }
  }

  @override
  void dispose() {
    matrix.dispose();
    widget.image.dispose();
    super.dispose();
  }

  Future<void> commit() async {
    if (busy) return;
    setState(() => busy = true);
    try {
      final tl = matrix.toScene(Offset.zero);
      final br = matrix.toScene(Offset(side, side));
      final bytes = await native.invokeMethod<Uint8List>('avatarJpeg', {
        'data': widget.source,
        'x': tl.dx / side,
        'y': tl.dy / side,
        'scale': (br.dx - tl.dx) / side,
      });
      if (bytes == null) throw const FormatException();
      if (mounted) Navigator.pop(context, bytes);
    } catch (_) {
      if (mounted) {
        setState(() => busy = false);
        toast('Failed to save avatar, please retry');
      }
    }
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    backgroundColor: ink,
    appBar: AppBar(
      title: const Text('Adjust Avatar'),
      backgroundColor: ink,
      foregroundColor: white,
      titleTextStyle: bold(19, white),
      actions: [
        FilledButton(
          style: FilledButton.styleFrom(
            backgroundColor: mint,
            foregroundColor: ink,
          ),
          onPressed: busy ? null : commit,
          child: busy ? busyIcon() : const Text('Use'),
        ),
        space(12),
      ],
    ),
    body: SafeArea(
      child: Center(
        child: SingleChildScrollView(
          physics: const NeverScrollableScrollPhysics(),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox.square(
                dimension: side,
                child: ClipRect(
                  child: InteractiveViewer(
                    constrained: false,
                    transformationController: matrix,
                    minScale: 1,
                    maxScale: 5,
                    child: RawImage(
                      image: widget.image,
                      width: width,
                      height: height,
                      fit: BoxFit.fill,
                      filterQuality: FilterQuality.medium,
                    ),
                  ),
                ),
              ),
              gap(22),
              Text('Drag to position, pinch to zoom', style: type(15, color: mint)),
              gap(6),
              TextButton(
                onPressed: center,
                child: Text('Recenter', style: bold(14, white)),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
