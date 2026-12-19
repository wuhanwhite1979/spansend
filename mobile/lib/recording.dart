part of 'main.dart';

enum VoiceChoice { send, cancel, edit }

VoiceChoice voiceChoice(Offset point, Offset movement, double width) {
  final high = movement.dy <= -43;
  if (high || movement.dx <= -76) return VoiceChoice.cancel;
  return VoiceChoice.send;
}

class RecordingOverlay extends StatefulWidget {
  final VoiceChoice choice;
  final int seconds;
  const RecordingOverlay(this.choice, this.seconds, {super.key});
  @override
  State<RecordingOverlay> createState() => _RecordingOverlayState();
}

class _RecordingOverlayState extends State<RecordingOverlay> {
  final levels = List<double>.filled(27, 0, growable: true);
  Timer? pulse;
  bool polling = false;
  @override
  void initState() {
    super.initState();
    pulse = Timer.periodic(const Duration(milliseconds: 88), (_) async {
      if (polling) return;
      polling = true;
      try {
        final raw = await rtc.invokeMethod<int>('voiceLevel') ?? 0;
        if (!mounted) return;
        final amplitude = (math.log(1 + raw / 260) / math.log(100)).clamp(
          0.0,
          1.0,
        );
        setState(() {
          levels.removeAt(0);
          levels.add(amplitude);
        });
      } catch (_) {
      } finally {
        polling = false;
      }
    });
  }

  @override
  void dispose() {
    pulse?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) {
    final choice = widget.choice;
    final edit = choice == VoiceChoice.edit,
        cancel = choice == VoiceChoice.cancel;
    final color = cancel ? coralRose : const Color(0xff818cf8);
    final direction = cancel
        ? -1.0
        : edit
        ? 1.0
        : 0.0;
    final label = cancel
        ? 'Release to Cancel'
        : 'Release to Send';
    final n = cancel
        ? 11
        : edit
        ? 12
        : 27;
    Widget wave() => Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (int i = 0; i < n; i++)
          Container(
            key: ValueKey('soundBar:$i'),
            width: 3,
            height: 5 + levels[levels.length - n + i] * 22,
            margin: const EdgeInsets.symmetric(horizontal: 1),
            decoration: panel(const Color(0x9309241b), 3),
          ),
      ],
    );
    return Material(
      color: const Color(0xbe071011),
      child: LayoutBuilder(
        builder: (context, box) {
          final w = box.maxWidth, h = box.maxHeight;
          final insets = MediaQuery.viewPaddingOf(context);
          final compact = h < 520;
          final base = math.min(compact ? 54.0 : 88.0, h * .16) + insets.bottom;
          final pickH = compact ? 52.0 : 70.0;
          final bubbleW = cancel
              ? 88.0
              : edit
              ? (w - 36).clamp(120.0, 490.0)
              : math.min(w - 24, 193.0);
          final bubbleH = compact
              ? 58.0
              : edit
              ? 99.0
              : 82.0;
          final targetY = (h * .55).clamp(
            insets.top + 54,
            math.max(insets.top + 54, h - base - pickH - bubbleH - 86),
          );
          Widget action(bool left) {
            final hot = left ? cancel : edit;
            return Transform.rotate(
              angle: left ? -.135 : .135,
              child: AnimatedContainer(
                duration: const Duration(milliseconds: 100),
                alignment: Alignment.center,
                height: pickH,
                decoration: panel(hot ? white : const Color(0x36ffffff), pickH),
                child: Text(
                  left ? 'Slide to Cancel' : 'Hold to Record',
                  style: bold(hot ? 16 : 15, hot ? ink : white),
                  maxLines: 1,
                ),
              ),
            );
          }

          return Stack(
            clipBehavior: Clip.hardEdge,
            children: [
              Positioned(
                top: insets.top + 10,
                left: 0,
                right: 0,
                child: Center(
                  child: Container(
                    padding: const EdgeInsets.symmetric(
                      vertical: 8,
                      horizontal: 17,
                    ),
                    decoration: panel(const Color(0xdd111816), 28),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: panel(coralRose, 6),
                        ),
                        space(14),
                        Text(
                          '00:${two(widget.seconds)}',
                          style: bold(16, white).copyWith(
                            fontFeatures: const [
                              ui.FontFeature.tabularFigures(),
                            ],
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 135),
                curve: Curves.easeOutCubic,
                top: targetY.toDouble(),
                left: cancel ? w * .095 : (w - bubbleW) / 2,
                width: bubbleW,
                height: bubbleH + 9,
                child: CustomPaint(
                  painter: _VoiceBubble(color, direction),
                  child: Padding(
                    padding: const EdgeInsets.fromLTRB(16, 10, 16, 19),
                    child: edit
                        ? Row(
                            children: [
                              Container(width: 2, height: 28, color: jade),
                              Expanded(
                                child: Align(
                                  alignment: Alignment.centerRight,
                                  child: FittedBox(
                                    fit: BoxFit.scaleDown,
                                    child: wave(),
                                  ),
                                ),
                              ),
                            ],
                          )
                        : Center(
                            child: FittedBox(
                              fit: BoxFit.scaleDown,
                              child: wave(),
                            ),
                          ),
                  ),
                ),
              ),
              AnimatedPositioned(
                duration: const Duration(milliseconds: 135),
                curve: Curves.easeOutCubic,
                top: targetY.toDouble() + bubbleH + 20,
                left: cancel
                    ? 0
                    : edit
                    ? w * .51
                    : 0,
                width: (cancel || edit) ? w * .49 : w,
                child: Text(
                  label,
                  textAlign: TextAlign.center,
                  style: bold(16, white),
                ),
              ),
              if (widget.seconds >= 35)
                Positioned(
                  left: 0,
                  right: 0,
                  top: insets.top + 58,
                  child: Text(
                    '${45 - widget.seconds}s remaining',
                    textAlign: TextAlign.center,
                    style: bold(14, white),
                  ),
                ),
              Positioned(
                left: -22,
                right: -22,
                bottom: base + 19,
                child: Row(
                  children: [
                    Expanded(child: action(true)),
                    space(23),
                    Expanded(child: action(false)),
                  ],
                ),
              ),
              Positioned(
                left: -w * .16,
                right: -w * .16,
                bottom: -base * 1.08,
                height: base * 2.08,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      begin: Alignment.topCenter,
                      end: Alignment.bottomCenter,
                      colors: [Color(0xffc8cecb), Color(0xff7e8988)],
                    ),
                    borderRadius: BorderRadius.all(
                      Radius.elliptical(w * .66, base * 1.04),
                    ),
                  ),
                ),
              ),
              Positioned(
                left: 0,
                right: 0,
                bottom: insets.bottom + (compact ? 10 : 19),
                child: Center(
                  child: Icon(
                    Icons.mic_rounded,
                    color: const Color(0xff435450),
                    size: compact ? 25 : 33,
                  ),
                ),
              ),
            ],
          );
        },
      ),
    );
  }
}

class _VoiceBubble extends CustomPainter {
  final Color color;
  final double direction;
  const _VoiceBubble(this.color, this.direction);
  @override
  void paint(Canvas c, Size size) {
    final h = size.height - 9;
    final x = size.width * (direction > 0 ? .81 : .5);
    final shape = Path()
      ..addRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(0, 0, size.width, h),
          const Radius.circular(19),
        ),
      );
    final tail = Path()
      ..moveTo(x - 14, h - 2)
      ..lineTo(x - 3, h + 7)
      ..quadraticBezierTo(x, h + 10, x + 3, h + 7)
      ..lineTo(x + 14, h - 2)
      ..close();
    final p = Paint()..color = color;
    c.drawPath(shape, p);
    c.drawPath(tail, p);
  }

  @override
  bool shouldRepaint(_VoiceBubble old) =>
      old.direction != direction || old.color != color;
}

// Never turn a slide-to-edit into an automatic send. The original note lives
// only in this sheet's memory, so even a failed recognition is recoverable.
class _VoiceEditor extends StatefulWidget {
  final Uint8List audio;
  const _VoiceEditor(this.audio);
  @override
  State<_VoiceEditor> createState() => _VoiceEditorState();
}

class _VoiceEditorState extends State<_VoiceEditor> {
  final controller = TextEditingController();
  final id = secret();
  bool busy = true;
  String? error;
  @override
  void initState() {
    super.initState();
    decode();
  }

  Future<void> decode() async {
    String? result;
    try {
      result = await rtc.invokeMethod<String>('transcribe', {
        'id': id,
        'data': widget.audio,
      });
    } on PlatformException catch (e) {
      error = e.message;
    } catch (_) {
      error = 'Speech-to-text unavailable';
    }
    if (!mounted) return;
    final line = result?.trim() ?? '';
    if (line.isEmpty) error ??= 'Edit text manually or send voice note';
    controller.value = TextEditingValue(
      text: line,
      selection: TextSelection.collapsed(offset: line.length),
    );
    setState(() => busy = false);
  }

  @override
  void dispose() {
    if (busy) {
      rtc.invokeMethod('cancelTranscript', {'id': id}).catchError((_) {});
    }
    controller.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext c) => SafeArea(
    top: false,
    child: Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.fromLTRB(18, 6, 18, 16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            Row(
              children: [
                Text('Voice Note', style: bold(18)),
                const Spacer(),
                TextButton(
                  onPressed: () => Navigator.pop(c),
                  child: const Text('Cancel'),
                ),
              ],
            ),
            gap(8),
            if (busy)
              Container(
                padding: const EdgeInsets.all(20),
                decoration: panel(canvas, 18),
                child: Row(
                  children: [
                    busyIcon(),
                    space(14),
                    Expanded(
                      child: Text('Processing audio…', style: type(14, color: muted)),
                    ),
                  ],
                ),
              )
            else ...[
              TextField(
                controller: controller,
                minLines: 3,
                maxLines: 6,
                maxLength: 3000,
                onChanged: (_) => setState(() {
                  if (error == ContentPolicy.notice) error = null;
                }),
                decoration: const InputDecoration(
                  hintText: 'Edit message…',
                  filled: true,
                  fillColor: canvas,
                ),
              ),
              Align(
                alignment: Alignment.centerLeft,
                child: Text(
                  error ?? 'Edit before sending',
                  style: type(
                    13,
                    color: error == ContentPolicy.notice ? Colors.red : muted,
                  ),
                ),
              ),
            ],
            gap(16),
            Row(
              children: [
                OutlinedButton.icon(
                  onPressed: () => Navigator.pop(c, (true, '')),
                  icon: const Icon(Icons.mic_none_rounded, size: 18),
                  label: const Text('Send Voice'),
                ),
                const Spacer(),
                FilledButton(
                  onPressed: busy || controller.text.trim().isEmpty
                      ? null
                      : () {
                          final value = controller.text.trim();
                          if (ContentPolicy.blocked(value)) {
                            setState(() => error = ContentPolicy.notice);
                            return;
                          }
                          Navigator.pop(c, (false, value));
                        },
                  child: const Text('Send Text'),
                ),
              ],
            ),
          ],
        ),
      ),
    ),
  );
}
