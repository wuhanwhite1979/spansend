part of 'main.dart';

class PhoneLayer extends StatefulWidget {
  final Social m;
  final Widget child;
  const PhoneLayer(this.m, this.child, {super.key});
  @override
  State<PhoneLayer> createState() => _PhoneLayerState();
}

class _PhoneLayerState extends State<PhoneLayer> {
  Social get m => widget.m;
  Offset? position;
  Widget floating(BuildContext c) {
    final media = MediaQuery.of(c);
    final video = m.videoCall;
    final width = video ? 114.0 : 126.0;
    final height = video ? 157.0 : 48.0;
    final left = media.padding.left + 8;
    final top = media.padding.top + 8;
    final right = (media.size.width - width - media.padding.right - 8).clamp(
      left,
      double.infinity,
    );
    final bottom =
        (media.size.height -
                height -
                media.padding.bottom -
                media.viewInsets.bottom -
                8)
            .clamp(top, double.infinity);
    Offset clamp(Offset v) =>
        Offset(v.dx.clamp(left, right), v.dy.clamp(top, bottom));
    final point = clamp(position ?? Offset(right - 5, top + 62));
    final icon = m.muted
        ? Icons.mic_off_rounded
        : video
        ? Icons.videocam_rounded
        : Icons.phone_in_talk_rounded;
    final caption = Row(
      mainAxisAlignment: MainAxisAlignment.center,
      children: [
        Icon(icon, color: white, size: video ? 16 : 19),
        space(6),
        Flexible(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Text(
              m.reconnecting ? 'Reconnecting' : 'Return to Call',
              style: bold(video ? 12 : 14, white),
            ),
          ),
        ),
      ],
    );
    return Positioned(
      left: point.dx,
      top: point.dy,
      width: width,
      height: height,
      child: GestureDetector(
        key: const ValueKey('Return to Call'),
        behavior: HitTestBehavior.opaque,
        onTap: () => m.showCall(true),
        onPanUpdate: (d) => setState(
          () => position = clamp(clamp(position ?? point) + d.delta),
        ),
        child: Material(
          color: jade,
          shadowColor: const Color(0x45002f30),
          elevation: 4,
          clipBehavior: Clip.antiAlias,
          borderRadius: rounded(video ? 18 : 26),
          child: video
              ? Stack(
                  fit: StackFit.expand,
                  children: [
                    _miniFeed(m),
                    Align(
                      alignment: Alignment.bottomCenter,
                      child: Container(
                        height: 36,
                        color: const Color(0xcf1e1b4b),
                        child: caption,
                      ),
                    ),
                  ],
                )
              : caption,
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext c) => ListenableBuilder(
    listenable: m,
    builder: (c, _) => Stack(
      fit: StackFit.expand,
      children: [
        ExcludeSemantics(
          excluding: m.caller != null && !m.minimized || m.systemPip,
          child: widget.child,
        ),
        if (m.systemPip)
          ColoredBox(
            color: ink,
            child: m.caller != null && m.videoCall
                ? _miniFeed(m)
                : const SizedBox.shrink(),
          )
        else if (m.caller != null && !m.minimized)
          _VoiceScreen(m, key: ValueKey(m.callId))
        else if (m.minimized && m.canMinimize)
          floating(c),
      ],
    ),
  );
}

Widget _miniFeed(Social m) {
  final tex = m.remoteTexture;
  if (tex == null || !m.peerCameraOn) {
    return ColoredBox(
      color: const Color(0xff1e293b),
      child: Center(child: ClipOval(child: face(m, m.caller!, size: 52))),
    );
  }
  return ClipRect(
    child: FittedBox(
      fit: BoxFit.cover,
      child: SizedBox(
        width: m.remoteRatio * 600,
        height: 600,
        child: Texture(textureId: tex),
      ),
    ),
  );
}

class _VoiceScreen extends StatefulWidget {
  const _VoiceScreen(this.m, {super.key});
  final Social m;
  @override
  State<_VoiceScreen> createState() => _VoiceScreenState();
}

class _VoiceScreenState extends State<_VoiceScreen> {
  Social get m => widget.m;
  static const sea = Color(0xff818cf8);
  static const fog = Color(0xffe0e7ff);
  static const coral = Color(0xfff43f5e);
  static const leaf = Color(0xff4f46e5);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) FocusManager.instance.primaryFocus?.unfocus();
    });
  }

  Widget button(
    String label,
    IconData icon,
    Color fill,
    VoidCallback press, {
    String? action,
    bool selected = false,
    double size = 68,
  }) {
    final strong = fill == coral || fill == leaf;
    return Semantics(
      button: true,
      child: InkWell(
        key: ValueKey(action ?? label),
        onTap: press,
        borderRadius: rounded(42),
        child: SizedBox(
          width: size + 18,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              Container(
                height: size,
                width: size,
                alignment: Alignment.center,
                decoration: BoxDecoration(
                  shape: BoxShape.circle,
                  color: selected ? white : fill,
                  border: Border.all(color: const Color(0x31ffffff)),
                  boxShadow: strong
                      ? [
                          BoxShadow(
                            color: fill.withValues(alpha: .27),
                            blurRadius: 24,
                            offset: const Offset(0, 7),
                          ),
                        ]
                      : null,
                ),
                child: Icon(
                  icon,
                  color: selected ? ink : white,
                  size: size * .46,
                ),
              ),
              gap(13),
              Text(
                label,
                style: type(15, color: white, w: FontWeight.w600),
                maxLines: 1,
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget portrait(String peer, double d) => TweenAnimationBuilder<double>(
    duration: const Duration(milliseconds: 1050),
    tween: Tween(begin: 0, end: 1),
    curve: Curves.easeOutCubic,
    builder: (c, value, child) => SizedBox.square(
      dimension: d,
      child: Stack(
        alignment: Alignment.center,
        children: [
          for (final x in [1.0, .84, .69])
            Container(
              width: d * x * (.84 + .16 * value),
              height: d * x * (.84 + .16 * value),
              decoration: BoxDecoration(
                shape: BoxShape.circle,
                color: sea.withValues(alpha: (1.05 - x) * .13),
                border: Border.all(
                  color: sea.withValues(alpha: (1.16 - x) * .52),
                ),
              ),
            ),
          child!,
        ],
      ),
    ),
    child: Container(
      padding: const EdgeInsets.all(4),
      decoration: const BoxDecoration(
        shape: BoxShape.circle,
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xe0eefff9), Color(0x448ee7d3)],
        ),
        boxShadow: [
          BoxShadow(
            color: Color(0x38002530),
            blurRadius: 24,
            offset: Offset(0, 8),
          ),
        ],
      ),
      child: ClipOval(child: face(m, peer, size: d * .54)),
    ),
  );

  Widget elapsed() => StreamBuilder<int>(
    stream: Stream.periodic(const Duration(seconds: 1), (i) => i),
    builder: (c, _) {
      if (m.reconnecting) return Text('Reconnecting…', style: bold(16, sea));
      final seconds = ((nowMs() - m.started) ~/ 1000).clamp(0, 999999);
      final prefix = seconds >= 3600 ? '${two(seconds ~/ 3600)}:' : '';
      return Text(
        '$prefix${two(seconds ~/ 60 % 60)}:${two(seconds % 60)}',
        style: type(24, color: sea, w: FontWeight.w600).copyWith(
          letterSpacing: 1.4,
          fontFeatures: const [ui.FontFeature.tabularFigures()],
        ),
      );
    },
  );

  Widget wave() => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      for (final h in [5, 10, 18, 9, 15, 7, 4])
        Container(
          height: h.toDouble(),
          width: 2.7,
          margin: const EdgeInsets.symmetric(horizontal: 1.4),
          decoration: panel(sea, 3),
        ),
    ],
  );

  Widget controls(bool incoming, bool talking) {
    final hang = button(
      incoming ? 'Decline' : 'Hang Up',
      Icons.call_end_rounded,
      coral,
      () => m.endCall(),
      action: 'Hang Up',
    );
    return Row(
      mainAxisAlignment: MainAxisAlignment.spaceEvenly,
      children: [
        if (talking)
          button(
            m.muted ? 'Unmute' : 'Mute',
            m.muted ? Icons.mic_off_rounded : Icons.mic_rounded,
            const Color(0x23ffffff),
            () {
              m.muted = !m.muted;
              rtc.invokeMethod<void>('mute', {'id': m.callId, 'on': m.muted});
              m.change(false);
            },
            selected: m.muted,
            size: 57,
          ),
        hang,
        if (incoming)
          button(
            'Accept',
            m.videoCall ? Icons.videocam_rounded : Icons.call_rounded,
            leaf,
            m.answer,
          )
        else if (talking)
          button(
            m.speaker ? 'Earpiece' : 'Speaker',
            m.speaker ? Icons.hearing_rounded : Icons.volume_up_rounded,
            const Color(0x23ffffff),
            () {
              m.speaker = !m.speaker;
              rtc.invokeMethod<void>('speaker', {
                'id': m.callId,
                'on': m.speaker,
              });
              m.change(false);
            },
            selected: m.speaker,
            size: 57,
          ),
      ],
    );
  }

  bool localBig = false;

  Widget frame(bool local, bool small) {
    final tex = local ? m.localTexture : m.remoteTexture;
    final ratio = local ? m.localRatio : m.remoteRatio;
    final open = local ? m.cameraOn : m.peerCameraOn;
    if (!open || tex == null) {
      final who = local ? m.me : m.caller!;
      final status = open
          ? 'Connecting video…'
          : local
          ? 'Camera off'
          : 'Peer camera off';
      return DecoratedBox(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            colors: [Color(0xff1e1b4b), Color(0xff0f172a)],
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
          ),
        ),
        child: Center(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ClipOval(child: face(m, who, size: small ? 38 : 94)),
              gap(small ? 7 : 16),
              if (small)
                Icon(
                  open ? Icons.videocam_outlined : Icons.videocam_off_rounded,
                  color: fog,
                  size: 16,
                )
              else
                Text(status, style: type(15, color: fog)),
            ],
          ),
        ),
      );
    }
    return ClipRect(
      child: FittedBox(
        fit: BoxFit.cover,
        child: SizedBox(
          width: ratio * 600,
          height: 600,
          child: Texture(textureId: tex),
        ),
      ),
    );
  }

  Widget videoScreen(BuildContext context, String peer) {
    Widget option(IconData icon, String title, VoidCallback? action) =>
        TextButton.icon(
          style: TextButton.styleFrom(
            foregroundColor: white,
            disabledForegroundColor: Colors.white38,
            backgroundColor: const Color(0x49233c45),
            padding: const EdgeInsets.symmetric(horizontal: 14),
          ),
          onPressed: action,
          icon: Icon(icon, size: 20),
          label: Text(title, style: const TextStyle(fontSize: 13)),
        );
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light,
      child: Material(
        color: ink,
        child: Stack(
          fit: StackFit.expand,
          children: [
            frame(localBig, false),
            const IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  gradient: LinearGradient(
                    begin: Alignment.topCenter,
                    end: Alignment.bottomCenter,
                    colors: [
                      Color(0xab001a22),
                      Colors.transparent,
                      Colors.transparent,
                      Color(0xd4041c28),
                    ],
                    stops: [0, .23, .54, 1],
                  ),
                ),
              ),
            ),
            SafeArea(
              child: LayoutBuilder(
                builder: (ctx, b) {
                  final compact = b.maxHeight < 520;
                  final w = compact ? 72.0 : 105.0;
                  return Stack(
                    children: [
                      Positioned(
                        top: 16,
                        left: 22,
                        right: w + 34,
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            Row(
                              children: [
                                IconButton(
                                  key: const ValueKey('Minimize Call'),
                                  style: IconButton.styleFrom(
                                    backgroundColor: Colors.white12,
                                  ),
                                  onPressed: () => m.showCall(false),
                                  icon: const Icon(
                                    Icons.close_fullscreen_rounded,
                                    semanticLabel: 'Minimize Call',
                                    color: white,
                                    size: 21,
                                  ),
                                ),
                                space(7),
                                Expanded(
                                  child: Text(
                                    m.label(peer),
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: bold(20, white),
                                  ),
                                ),
                              ],
                            ),
                            gap(4),
                            elapsed(),
                          ],
                        ),
                      ),
                      Positioned(
                        top: 18,
                        right: 16,
                        child: GestureDetector(
                          onTap: () => setState(() => localBig = !localBig),
                          child: Semantics(
                            button: true,
                            label: 'Swap View',
                            child: Container(
                              width: w,
                              height: w * 1.43,
                              decoration: BoxDecoration(
                                borderRadius: rounded(18),
                                border: Border.all(
                                  color: const Color(0x88ffffff),
                                  width: 1.4,
                                ),
                                boxShadow: const [
                                  BoxShadow(
                                    blurRadius: 12,
                                    color: Colors.black26,
                                  ),
                                ],
                              ),
                              clipBehavior: Clip.antiAlias,
                              child: Stack(
                                fit: StackFit.expand,
                                children: [
                                  frame(!localBig, true),
                                  const Positioned(
                                    bottom: 6,
                                    right: 6,
                                    child: Icon(
                                      Icons.swap_horiz_rounded,
                                      color: Colors.white70,
                                      size: 19,
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ),
                      Positioned(
                        bottom: compact ? 6 : 32,
                        left: 0,
                        right: 0,
                        child: Center(
                          child: ConstrainedBox(
                            constraints: const BoxConstraints(maxWidth: 430),
                            child: Column(
                              mainAxisSize: MainAxisSize.min,
                              children: [
                                Wrap(
                                  alignment: WrapAlignment.center,
                                  spacing: 10,
                                  children: [
                                    option(
                                      m.cameraOn
                                          ? Icons.videocam_off_outlined
                                          : Icons.videocam_rounded,
                                      m.cameraOn ? 'Turn Camera Off' : 'Turn Camera On',
                                      m.toggleCamera,
                                    ),
                                    option(
                                      Icons.flip_camera_android_outlined,
                                      'Flip Camera',
                                      m.cameraOn ? m.flipCamera : null,
                                    ),
                                  ],
                                ),
                                gap(compact ? 4 : 20),
                                controls(false, true),
                              ],
                            ),
                          ),
                        ),
                      ),
                    ],
                  );
                },
              ),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final incoming = m.phase == '来电', talking = m.phase == '通话中';
    final peer = m.caller!;
    final status = switch (m.phase) {
      '拨号中' => 'Calling…',
      '来电' => 'Incoming ${m.callType} call',
      '对方已响铃' => 'Ringing…',
      '连接中' => m.reconnecting ? 'Reconnecting…' : 'Connecting ${m.callType} call…',
      _ => m.phase,
    };
    if (m.videoCall && talking) return videoScreen(context, peer);
    return AnnotatedRegion<SystemUiOverlayStyle>(
      value: SystemUiOverlayStyle.light.copyWith(
        systemNavigationBarColor: const Color(0xff0f172a),
      ),
      child: Material(
        color: const Color(0xff0f172a),
        child: DecoratedBox(
          decoration: BoxDecoration(
            gradient: RadialGradient(
              center: const Alignment(-.24, -.46),
              radius: 1.12,
              colors: incoming
                  ? const [
                      Color(0xff4f46e5),
                      Color(0xff1e1b4b),
                      Color(0xff0f172a),
                    ]
                  : const [
                      Color(0xff312e81),
                      Color(0xff1e293b),
                      Color(0xff0f172a),
                    ],
              stops: const [0, .56, 1],
            ),
          ),
          child: CustomPaint(
            painter: const _TidePainter(),
            child: SafeArea(
              child: LayoutBuilder(
                builder: (c, b) {
                  final compact = b.maxHeight < 610;
                  return SingleChildScrollView(
                    child: ConstrainedBox(
                      constraints: BoxConstraints(minHeight: b.maxHeight),
                      child: IntrinsicHeight(
                        child: Column(
                          children: [
                            gap(compact ? 12 : 34),
                            Row(
                              mainAxisAlignment: MainAxisAlignment.center,
                              children: [
                                if (m.canMinimize)
                                  IconButton(
                                    key: const ValueKey('Minimize Call'),
                                    onPressed: () => m.showCall(false),
                                    icon: const Icon(
                                      Icons.keyboard_arrow_down_rounded,
                                      semanticLabel: 'Minimize Call',
                                      size: 32,
                                      color: white,
                                    ),
                                  )
                                else
                                  const Icon(
                                    Icons.spa_rounded,
                                    color: sea,
                                    size: 19,
                                  ),
                                space(8),
                                Text(
                                  'SpanSend ${m.callType}',
                                  style: type(
                                    14,
                                    color: fog,
                                    w: FontWeight.w600,
                                  ).copyWith(letterSpacing: 2.2),
                                ),
                              ],
                            ),
                            const Spacer(flex: 3),
                            gap(18),
                            portrait(peer, compact ? 156 : 210),
                            gap(compact ? 10 : 24),
                            Padding(
                              padding: const EdgeInsets.symmetric(
                                horizontal: 30,
                              ),
                              child: Text(
                                m.label(peer),
                                maxLines: 1,
                                overflow: TextOverflow.ellipsis,
                                style: bold(30, white),
                              ),
                            ),
                            gap(12),
                            if (talking)
                              elapsed()
                            else
                              Text(status, style: type(16, color: fog)),
                            gap(compact ? 14 : 28),
                            if (m.canMinimize)
                              TextButton.icon(
                                onPressed: () => m.showCall(false),
                                icon: const Icon(
                                  Icons.picture_in_picture_alt_rounded,
                                  color: sea,
                                  size: 18,
                                ),
                                label: Text(
                                  'Minimize call and keep chatting',
                                  style: type(14, color: fog),
                                ),
                              )
                            else
                              wave(),
                            const Spacer(flex: 5),
                            gap(32),
                            ConstrainedBox(
                              constraints: const BoxConstraints(maxWidth: 420),
                              child: controls(incoming, talking),
                            ),
                            gap(compact ? 24 : 62),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
          ),
        ),
      ),
    );
  }
}

class _TidePainter extends CustomPainter {
  const _TidePainter();
  @override
  void paint(Canvas canvas, Size size) {
    final w = size.width, h = size.height;
    final p = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (int i = 0; i < 16; i++) {
      final v = i / 15;
      p.color = Color.lerp(
        const Color(0x3000d6b3),
        const Color(0x0363dfd4),
        v,
      )!;
      final path = Path()
        ..moveTo(0, h * (.655 + .12 * v))
        ..cubicTo(
          .32 * w,
          h * (.60 + .17 * v),
          .62 * w,
          h * (.82 - .22 * v),
          w,
          h * (.62 + .015 * v),
        );
      canvas.drawPath(path, p);
    }
  }

  @override
  bool shouldRepaint(_TidePainter oldDelegate) => false;
}
