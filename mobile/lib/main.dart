import 'dart:async';
import 'dart:math' as math;
import 'dart:convert';
import 'dart:ui' as ui;
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_localizations/flutter_localizations.dart';
import 'lan.dart';
import 'content_policy.dart';
import 'model.dart';
import 'social.dart';
import 'alerts.dart';
import 'direct.dart';
part 'hub.dart';
part 'contact.dart';
part 'phone.dart';
part 'reminders.dart';
part 'access.dart';
part 'avatar.dart';
part 'chat.dart';
part 'recording.dart';
part 'attachments.dart';
part 'call_network.dart';
part 'room.dart';
part 'thread.dart';

const jade = Color(0xff0d9488),
    ink = Color(0xff0f172a),
    muted = Color(0xff64748b),
    canvas = Color(0xfff8fafc),
    mint = Color(0xfff0fdfa),
    line = Color(0xffe2e8f0),
    coralRose = Color(0xfff43f5e),
    indigoDark = Color(0xff115e59),
    surfaceContainer = Color(0xfff1f5f9),
    inactiveSlate = Color(0xff94a3b8),
    white = Colors.white;
final messenger = GlobalKey<ScaffoldMessengerState>();
void toast(String s) {
  messenger.currentState
    ?..hideCurrentSnackBar()
    ..showSnackBar(
      SnackBar(content: Text(s), duration: const Duration(seconds: 3)),
    );
}

Future<void> main(List<String> args) async {
  WidgetsFlutterBinding.ensureInitialized();
  final restoreInbox = args.contains('restore-inbox');
  String? warning;
  final model = LotusModel((s) {
    if (messenger.currentState == null) {
      warning = s;
    } else {
      toast(s);
    }
  });
  await model.init();
  final social = Social(toast);
  try {
    if (model.data == null) throw StateError('storage');
    await social.init(
      dir: model.data!.parent.path,
      initial: model.nickname,
      restoreInbox: restoreInbox,
    );
    runApp(Lotus(model, social: social));
  } catch (_) {
    if (restoreInbox) {
      await social.alerts.invoke<void>('restoreFailed');
    }
    runApp(
      const MaterialApp(
        debugShowCheckedModeBanner: false,
        home: Scaffold(
          body: SafeArea(
            child: Center(
              child: Padding(
                padding: EdgeInsets.all(26),
                child: Text(
                  'Failed to load local identity. Check device storage and reopen SpanSend without clearing app data.',
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }
  WidgetsBinding.instance.addPostFrameCallback((_) {
    if (warning != null) toast(warning!);
  });
}

TextStyle type(
  double size, {
  Color color = ink,
  FontWeight w = FontWeight.w400,
}) => TextStyle(
  fontFamily: 'Roboto',
  fontSize: size,
  color: color,
  fontWeight: w,
);
TextStyle bold(double size, [Color c = ink]) =>
    type(size, color: c, w: FontWeight.w700);
Widget gap(double h) => SizedBox(height: h);
Widget space(double w) => SizedBox(width: w);
BorderRadius rounded(double r) => BorderRadius.circular(r);
BoxDecoration panel([Color c = white, double r = 20]) =>
    BoxDecoration(color: c, borderRadius: rounded(r));
Widget bounded(Widget child) => Align(
  alignment: Alignment.topCenter,
  child: ConstrainedBox(
    constraints: const BoxConstraints(maxWidth: 650),
    child: child,
  ),
);
Widget busyIcon([Color c = jade]) => SizedBox.square(
  dimension: 18,
  child: CircularProgressIndicator(strokeWidth: 2, color: c),
);
String two(int n) => n.toString().padLeft(2, '0');
String timeAt(int timestamp, {bool full = false}) {
  final d = DateTime.fromMillisecondsSinceEpoch(timestamp);
  final day = DateUtils.isSameDay(d, DateTime.now())
      ? ''
      : '${d.month}/${d.day}';
  final t = '${two(d.hour)}:${two(d.minute)}';
  return day.isEmpty
      ? t
      : full
      ? '$day  $t'
      : day;
}

Future<bool> confirm(
  BuildContext c,
  String title,
  String body,
  String action,
) async =>
    await showDialog<bool>(
      context: c,
      builder: (c) => AlertDialog(
        title: Text(title, style: bold(20)),
        content: Text(body),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(c, true),
            child: Text(action, style: bold(15, coralRose)),
          ),
        ],
      ),
    ) ??
    false;
Future<void> copy(String text) async {
  await Clipboard.setData(ClipboardData(text: text));
  toast('Copied');
}

class Lotus extends StatelessWidget {
  final LotusModel model;
  final Social? social;
  const Lotus(this.model, {super.key, this.social});
  @override
  Widget build(BuildContext context) {
    const noEdge = OutlineInputBorder(
      borderRadius: BorderRadius.all(Radius.circular(15)),
      borderSide: BorderSide.none,
    );
    return MaterialApp(
      locale: const Locale('en', 'US'),
      supportedLocales: const [Locale('en', 'US'), Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      scaffoldMessengerKey: messenger,
      title: 'SpanSend',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        useMaterial3: true,
        scaffoldBackgroundColor: canvas,
        colorScheme: ColorScheme.fromSeed(
          seedColor: jade,
          surface: white,
          primary: jade,
          secondary: const Color(0xff0284c7),
          error: coralRose,
          onSurface: ink,
        ),
        dividerColor: line,
        dividerTheme: const DividerThemeData(
          color: line,
          thickness: 1,
          space: 1,
        ),
        appBarTheme: AppBarTheme(
          backgroundColor: canvas,
          foregroundColor: ink,
          centerTitle: false,
          titleTextStyle: bold(20),
          scrolledUnderElevation: 0,
        ),
        snackBarTheme: SnackBarThemeData(
          behavior: SnackBarBehavior.floating,
          backgroundColor: ink,
          shape: RoundedRectangleBorder(borderRadius: rounded(14)),
        ),
        inputDecorationTheme: InputDecorationTheme(
          filled: true,
          fillColor: surfaceContainer,
          hintStyle: type(14, color: muted),
          border: noEdge,
          focusedBorder: noEdge.copyWith(
            borderSide: const BorderSide(color: jade, width: 1.5),
          ),
          prefixIconColor: muted,
          contentPadding: const EdgeInsets.symmetric(
            horizontal: 15,
            vertical: 14,
          ),
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            backgroundColor: jade,
            foregroundColor: white,
            shape: RoundedRectangleBorder(borderRadius: rounded(12)),
            textStyle: bold(15, white),
          ),
        ),
        navigationBarTheme: NavigationBarThemeData(
          height: 68,
          backgroundColor: white,
          surfaceTintColor: Colors.transparent,
          indicatorColor: mint,
          labelTextStyle: WidgetStateProperty.resolveWith(
            (s) => s.contains(WidgetState.selected)
                ? bold(12, jade)
                : type(12, color: muted),
          ),
        ),
      ),
      builder: (c, child) =>
          social == null ? child! : PhoneLayer(social!, child!),
      home: social != null
          ? Hub(social!, model)
          : ListenableBuilder(
              listenable: model,
              builder: (_, _) => model.joined ? Room(model) : Welcome(model),
            ),
    );
  }
}

class _Petals extends CustomPainter {
  const _Petals();
  @override
  void paint(Canvas c, Size s) {
    c.scale(s.width / 96, s.height / 96);
    final stroke = Paint()
      ..color = white
      ..style = PaintingStyle.stroke
      ..strokeWidth = 6.4
      ..strokeCap = StrokeCap.round
      ..strokeJoin = StrokeJoin.round;
    final fill = Paint()
      ..color = white
      ..style = PaintingStyle.fill;

    // Upper 'S' transfer arc + right-pointing arrowhead
    final topArc = Path()
      ..addArc(
        Rect.fromCircle(center: const Offset(42.2, 37.1), radius: 13.4),
        52 * math.pi / 180,
        218 * math.pi / 180,
      )
      ..lineTo(62.5, 23.7);
    c.drawPath(topArc, stroke);
    final topHead = Path()
      ..moveTo(74.8, 23.7)
      ..lineTo(60.0, 14.8)
      ..lineTo(60.0, 32.6)
      ..close();
    c.drawPath(topHead, fill);

    // Lower mirrored 'S' transfer arc + left-pointing arrowhead
    final botArc = Path()
      ..addArc(
        Rect.fromCircle(center: const Offset(53.8, 58.9), radius: 13.4),
        232 * math.pi / 180,
        218 * math.pi / 180,
      )
      ..lineTo(33.5, 72.3);
    c.drawPath(botArc, stroke);
    final botHead = Path()
      ..moveTo(21.2, 72.3)
      ..lineTo(36.0, 63.4)
      ..lineTo(36.0, 81.2)
      ..close();
    c.drawPath(botHead, fill);

    // Connected twin network nodes inside the 'S' curves
    c.drawLine(
      const Offset(41.6, 37.1),
      const Offset(54.4, 58.9),
      Paint()
        ..color = white
        ..style = PaintingStyle.stroke
        ..strokeWidth = 4.6
        ..strokeCap = StrokeCap.round,
    );
    c.drawCircle(const Offset(41.6, 37.1), 5.3, fill);
    c.drawCircle(const Offset(54.4, 58.9), 5.3, fill);
  }

  @override
  bool shouldRepaint(_Petals oldDelegate) => false;
}

Widget mark(double size) => Container(
  width: size,
  height: size,
  decoration: BoxDecoration(
    borderRadius: rounded(size * .26),
    gradient: const LinearGradient(
      begin: Alignment.topLeft,
      end: Alignment.bottomRight,
      colors: [Color(0xff0d9488), Color(0xff0284c7)],
    ),
    boxShadow: const [
      BoxShadow(color: Color(0x280d9488), blurRadius: 16, offset: Offset(0, 6)),
    ],
  ),
  child: const CustomPaint(painter: _Petals()),
);
Widget avatar(
  String name, {
  double size = 48,
  bool group = false,
  bool live = false,
}) {
  if (group) return mark(size);
  const colors = [
    jade,
    Color(0xff0284c7),
    Color(0xff0891b2),
    Color(0xff059669),
    Color(0xfff43f5e),
  ];
  final color = colors[name.hashCode % colors.length];
  return Stack(
    children: [
      Container(
        width: size,
        height: size,
        alignment: Alignment.center,
        decoration: panel(Color.lerp(color, white, .88)!, 12),
        child: Text(
          name.characters.take(1).toString(),
          style: bold(size * .42, color),
        ),
      ),
      if (live)
        Positioned(
          right: 0,
          bottom: 0,
          child: Container(
            width: 12,
            height: 12,
            decoration: BoxDecoration(
              color: jade,
              shape: BoxShape.circle,
              border: Border.all(width: 2, color: white),
            ),
          ),
        ),
    ],
  );
}

class Welcome extends StatefulWidget {
  final LotusModel model;
  const Welcome(this.model, {super.key});
  @override
  State<Welcome> createState() => _WelcomeState();
}

class _WelcomeState extends State<Welcome> {
  late final nick = TextEditingController(text: widget.model.nickname),
      addr = TextEditingController(text: widget.model.lastHost);
  final pin = TextEditingController();
  bool host = true, busy = false, looking = false;
  String error = '';
  List<String> results = [];
  @override
  void dispose() {
    nick.dispose();
    addr.dispose();
    pin.dispose();
    super.dispose();
  }

  Future<void> search() async {
    setState(() {
      looking = true;
      error = '';
      results = [];
    });
    List<String> found = [];
    try {
      found = await nearby();
    } catch (_) {}
    if (!mounted) return;
    setState(() {
      results = found;
      looking = false;
      if (found.length == 1) addr.text = found.first;
      if (found.isEmpty) error = 'No LAN room found — enter the host IP manually.';
    });
  }

  Future<void> submit() async {
    if (busy) return;
    FocusScope.of(context).unfocus();
    setState(() {
      busy = true;
      error = '';
    });
    try {
      await widget.model.enter(
        host: host,
        nick: nick.text,
        addr: addr.text,
        pin: pin.text,
      );
    } catch (e) {
      if (mounted) {
        setState(() {
          busy = false;
          error = e is FormatException && e.message.isNotEmpty
              ? e.message
              : host
              ? 'Failed to create room — check Wi-Fi and retry.'
              : 'Failed to join. Check host IP and invite code.';
        });
      }
    }
  }

  Widget tab(bool create) => Expanded(
    child: Material(
      color: host == create ? white : Colors.transparent,
      borderRadius: rounded(12),
      child: InkWell(
        borderRadius: rounded(12),
        onTap: busy || looking
            ? null
            : () => setState(() {
                host = create;
                error = '';
              }),
        child: Padding(
          padding: const EdgeInsets.symmetric(vertical: 11),
          child: Center(
            child: Text(
              create ? 'Create Room' : 'Join Room',
              style: bold(15, host == create ? jade : muted),
            ),
          ),
        ),
      ),
    ),
  );
  @override
  Widget build(BuildContext context) => Scaffold(
    body: DecoratedBox(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
          colors: [Color(0xffeef2ff), Color(0xfff8fafc), Color(0xffe2dfff)],
        ),
      ),
      child: SafeArea(
        child: LayoutBuilder(
          builder: (context, box) => SingleChildScrollView(
            keyboardDismissBehavior: ScrollViewKeyboardDismissBehavior.onDrag,
            child: ConstrainedBox(
              constraints: BoxConstraints(minHeight: box.maxHeight),
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(
                    horizontal: 22,
                    vertical: 30,
                  ),
                  constraints: const BoxConstraints(maxWidth: 474),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Row(
                        children: [
                          space(4),
                          mark(58),
                          space(16),
                          Expanded(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                FittedBox(
                                  fit: BoxFit.scaleDown,
                                  alignment: Alignment.centerLeft,
                                  child: Text('SpanSend', style: bold(28)),
                                ),
                                Text(
                                  'SPANSEND  /  LOCAL',
                                  maxLines: 1,
                                  overflow: TextOverflow.ellipsis,
                                  style: bold(
                                    10,
                                    jade,
                                  ).copyWith(letterSpacing: 1.5),
                                ),
                              ],
                            ),
                          ),
                        ],
                      ),
                      gap(28),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text('Instant LAN Room', style: bold(23)),
                        ),
                      ),
                      gap(8),
                      Align(
                        alignment: Alignment.centerLeft,
                        child: Padding(
                          padding: const EdgeInsets.only(left: 4),
                          child: Text(
                            'Chat over the same Wi-Fi or hotspot with no internet.',
                            style: type(14, color: muted),
                          ),
                        ),
                      ),
                      gap(24),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: white,
                          borderRadius: rounded(26),
                          boxShadow: const [
                            BoxShadow(
                              color: Color(0x0e004c43),
                              blurRadius: 26,
                              offset: Offset(0, 12),
                            ),
                          ],
                        ),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.stretch,
                          children: [
                            Container(
                              decoration: panel(canvas, 15),
                              padding: const EdgeInsets.all(4),
                              child: Row(children: [tab(true), tab(false)]),
                            ),
                            gap(22),
                            Text('Display Name', style: bold(14)),
                            gap(8),
                            TextField(
                              controller: nick,
                              enabled: !busy,
                              inputFormatters: [
                                LengthLimitingTextInputFormatter(18),
                              ],
                              textInputAction: host
                                  ? TextInputAction.done
                                  : TextInputAction.next,
                              decoration: const InputDecoration(
                                prefixIcon: Icon(Icons.person_outline_rounded),
                                hintText: 'How should others see you?',
                              ),
                            ),
                            if (!host) ...[
                              gap(16),
                              Text('Host Address', style: bold(14)),
                              gap(8),
                              TextField(
                                controller: addr,
                                enabled: !busy && !looking,
                                keyboardType: TextInputType.url,
                                autocorrect: false,
                                textInputAction: TextInputAction.next,
                                inputFormatters: [
                                  FilteringTextInputFormatter.allow(
                                    RegExp(r'[0-9.]'),
                                  ),
                                  LengthLimitingTextInputFormatter(15),
                                ],
                                decoration: InputDecoration(
                                  hintText: 'Enter host IP',
                                  suffixIcon: TextButton(
                                    onPressed: busy || looking ? null : search,
                                    child: looking
                                        ? busyIcon()
                                        : const Text('Scan LAN'),
                                  ),
                                ),
                              ),
                              if (results.isNotEmpty)
                                Wrap(
                                  spacing: 8,
                                  children: [
                                    for (final ip in results)
                                      ActionChip(
                                        label: Text(ip),
                                        onPressed: () => addr.text = ip,
                                      ),
                                  ],
                                ),
                              gap(16),
                              Text('8-char Invite Code', style: bold(14)),
                              gap(8),
                              TextField(
                                controller: pin,
                                enabled: !busy,
                                keyboardType: TextInputType.number,
                                inputFormatters: [
                                  FilteringTextInputFormatter.digitsOnly,
                                  LengthLimitingTextInputFormatter(8),
                                ],
                                decoration: const InputDecoration(
                                  hintText: 'Provided by host',
                                  prefixIcon: Icon(Icons.key_rounded),
                                ),
                              ),
                            ] else ...[
                              gap(13),
                              Text(
                                'One device hosts; others join with the invite code.',
                                style: type(13, color: muted),
                              ),
                            ],
                            if (error.isNotEmpty) ...[
                              gap(12),
                              Text(
                                error,
                                style: type(14, color: coralRose),
                              ),
                            ],
                            gap(21),
                            SizedBox(
                              height: 54,
                              child: FilledButton(
                                onPressed: busy || looking ? null : submit,
                                child: busy
                                    ? busyIcon()
                                    : Row(
                                        mainAxisAlignment:
                                            MainAxisAlignment.center,
                                        children: [
                                          Text(host ? 'Create & Invite' : 'Join Room'),
                                          space(10),
                                          const Icon(
                                            Icons.arrow_forward_rounded,
                                            size: 20,
                                          ),
                                        ],
                                      ),
                              ),
                            ),
                          ],
                        ),
                      ),
                      gap(18),
                      TextButton.icon(
                        onPressed: busy
                            ? null
                            : () => showArchive(context, widget.model),
                        icon: const Icon(Icons.history_rounded, size: 19),
                        label: const Text('Local History'),
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
