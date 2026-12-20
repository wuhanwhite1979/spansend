import 'dart:async';
import 'dart:convert';
import 'package:flutter/services.dart';
import 'lan.dart';
import 'signal.dart';

const rtc = MethodChannel('lotus/rtc');
int nowMs() => DateTime.now().millisecondsSinceEpoch;

const _relayInlineMax = 16500;
const _relayPartChunk = 12000;
const _maxRelayFrame = 427000;

class _RelayPartBuf {
  final int total;
  final Map<int, Uint8List> chunks = {};
  int updated = nowMs();
  _RelayPartBuf(this.total);
}

class Direct {
  final Identity identity;
  String get me => identity.id;
  late final Mailbox box;
  final bool Function(String) allowed;
  final void Function(String, Obj) control;
  final void Function(String, Obj) data;
  final void Function(String, bool) state;
  final void Function() tick;
  final void Function(Obj) media;
  Direct(
    this.identity,
    this.allowed,
    this.control,
    this.data,
    this.state,
    this.tick,
    this.media,
  );
  final live = <String>{};
  final relayed = <String>{};
  final relayCapable = <String>{};
  final sessions = <String, String>{};
  final created = <String, int>{};
  final touched = <String, int>{};
  final seenBoot = <String, String>{};
  String boot = secret(9);
  Duration relayFallbackDelay = const Duration(seconds: 6);
  final _heard = <String, int>{};
  final _cooldown = <String, int>{};
  final _failures = <String, int>{};
  final _relayTimers = <String, Timer>{};
  final _relayParts = <String, _RelayPartBuf>{};
  Future<void> _relayTx = Future.value();

  bool isDirect(String id) => live.contains(id);
  bool isRelayed(String id) => !live.contains(id) && relayed.contains(id);
  bool reachable(String id) => live.contains(id) || relayed.contains(id);

  void _cancelRelayTimer(String id) {
    _relayTimers.remove(id)?.cancel();
  }

  void _scheduleRelayFallback(String id) {
    if ((!enabled && testSignal == null) ||
        !online ||
        !allowed(id) ||
        live.contains(id) ||
        relayed.contains(id) ||
        !relayCapable.contains(id) ||
        _relayTimers.containsKey(id)) {
      return;
    }
    _relayTimers[id] = Timer(relayFallbackDelay, () {
      _relayTimers.remove(id);
      if ((enabled || testSignal != null) &&
          online &&
          allowed(id) &&
          !live.contains(id) &&
          !relayed.contains(id) &&
          relayCapable.contains(id) &&
          heard(id)) {
        _activateRelay(id);
      }
    });
  }

  void _activateRelay(String id) {
    if ((!enabled && testSignal == null) ||
        !online ||
        !allowed(id) ||
        live.contains(id)) {
      return;
    }
    _cancelRelayTimer(id);
    final now = nowMs();
    activity[id] = touched[id] = now;
    if (relayed.add(id)) {
      state(id, true);
      tick();
    }
  }

  void _dropRelay(String id) {
    _cancelRelayTimer(id);
    if (relayed.remove(id) && !live.contains(id)) {
      state(id, false);
      tick();
    }
  }

  bool heard(String id) {
    final age = nowMs() - (_heard[id] ?? 0);
    return (online || testSignal != null) && age >= 0 && age < 35000;
  }

  int get responding => _heard.keys.where(heard).length;
  void forgetPeer(String id) {
    _heard.remove(id);
    _cooldown.remove(id);
    _failures.remove(id);
    seenBoot.remove(id);
    relayCapable.remove(id);
    _cancelRelayTimer(id);
  }

  // Resubscribe automatically after a route change. Never deliver packets
  // from the previous network into a new peer session.
  void resetAttempts() {
    _heard.clear();
    tries.clear();
    _cooldown.clear();
    _failures.clear();
    _ice.clear();
    for (final timer in _relayTimers.values) {
      timer.cancel();
    }
    _relayTimers.clear();
    _relayParts.clear();
  }

  void _lost(String id) {
    final canRelay =
        (enabled || testSignal != null) &&
        online &&
        allowed(id) &&
        relayCapable.contains(id) &&
        heard(id);
    drop(id, keepRelay: canRelay);
    if (!allowed(id)) return;
    if (canRelay) {
      _activateRelay(id);
      return;
    }
    final n = ((_failures[id] ?? 0) + 1).clamp(1, 4);
    _failures[id] = n;
    final delay = Duration(milliseconds: 1200 << (n - 1));
    _cooldown[id] = nowMs() + delay.inMilliseconds;
    if (enabled && needed(id)) {
      _recover[id] = Timer(delay, () {
        _recover.remove(id);
        if (enabled &&
            allowed(id) &&
            needed(id) &&
            !sessions.containsKey(id) &&
            !relayed.contains(id)) {
          warm(id);
        }
      });
    }
  }

  // A pool of reusable network connections, not a limit on friends or members.
  static const slots = 14;
  final activity = <String, int>{};
  final tries = <String, int>{};
  final _warmups = <String, Timer>{};
  final _recover = <String, Timer>{};
  bool Function(String) keep = (_) => false;
  bool Function(String) needed = (_) => false;
  bool roomFor(String key, bool urgent) {
    if (sessions.containsKey(key) || sessions.length < slots) return true;
    if (!urgent) return false;
    final now = nowMs();
    final spare = sessions.keys.where((s) {
      if (keep(s)) return false;
      final age = now - (activity[s] ?? created[s] ?? now);
      if (!live.contains(s)) return age > 25000;
      return age > (needed(s) ? 46000 : 7000);
    }).toList()..sort((a, b) => (activity[a] ?? 0).compareTo(activity[b] ?? 0));
    if (spare.isEmpty) return false;
    drop(spare.first);
    return true;
  }

  final _ice = <String, List<Obj>>{};
  bool online = false, enabled = false;
  String mqttUrl = '', mqttUser = '', mqttPass = '';
  Future<bool> Function(String, Obj)? testSend;
  void Function(String, Obj)? testSignal;
  Future<void> _ops = Future.value();

  void configureBroker({
    required String url,
    required String user,
    required String pass,
  }) {
    mqttUrl = url.trim();
    mqttUser = user.trim();
    mqttPass = pass;
    if (enabled) {
      box.configure(url: mqttUrl, user: mqttUser, pass: mqttPass);
    }
  }

  void start() {
    if (enabled) return;
    enabled = true;
    rtc.setMethodCallHandler((c) async {
      if (c.method == 'event') {
        try {
          nativeEvent(Obj.from(c.arguments as Map));
        } catch (_) {}
      }
    });
    box = Mailbox(
      identity,
      (id, e) {
        final epoch = box.gen;
        _ops = _ops
            .then((_) async {
              if (epoch == box.gen && enabled) await incoming(id, e);
            })
            .catchError((_) {});
      },
      (s) {
        online = s;
        if (!s) {
          resetAttempts();
          for (final id in relayed.toList()) {
            relayed.remove(id);
            if (!live.contains(id)) state(id, false);
          }
          for (final id in sessions.keys.toList()) {
            if (!live.contains(id)) drop(id);
          }
        }
        tick();
      },
      customUrl: mqttUrl,
      username: mqttUser,
      password: mqttPass,
    );
    box.start();
  }

  void resetAllSessions({Iterable<String> reconnectPeers = const []}) {
    boot = secret(9);
    final targets = <String>{
      ...sessions.keys,
      ...live,
      ...relayed,
      ...reconnectPeers,
    };
    for (final id in targets) {
      drop(id, keepRelay: false);
      forgetPeer(id);
    }
    resetAttempts();
    if (enabled && !online) {
      box.networkChanged();
    } else if (enabled) {
      box.verifyInbox();
    }
    for (final id in targets) {
      if (allowed(id) && (reconnectPeers.contains(id) || needed(id))) {
        warm(id);
      }
    }
    tick();
  }

  void dispose() {
    for (final timer in _relayTimers.values) {
      timer.cancel();
    }
    _relayTimers.clear();
    _relayParts.clear();
    relayed.clear();
    relayCapable.clear();
    if (!enabled) return;
    enabled = false;
    for (final timer in _warmups.values) {
      timer.cancel();
    }
    _warmups.clear();
    for (final timer in _recover.values) {
      timer.cancel();
    }
    _recover.clear();
    box.close();
    for (final x in sessions.keys.toList()) {
      drop(x);
    }
    rtc.setMethodCallHandler(null);
  }

  void signal(String to, Obj e) {
    if (testSignal != null) {
      testSignal!(to, e);
      return;
    }
    if (enabled && online) box.send(to, e);
  }

  void warm(String id) {
    if (enabled && !online) box.start();
    check(id, urgent: true);
    if (!enabled ||
        reachable(id) ||
        sessions.containsKey(id) ||
        _warmups.containsKey(id) ||
        _warmups.length >= slots) {
      return;
    }
    // Opening a chat gives a lost introduction a second chance before the
    // general contact sweep. Stop these fast probes once SDP starts.
    _warmups[id] = Timer.periodic(const Duration(milliseconds: 1450), (timer) {
      if (enabled &&
          !reachable(id) &&
          !sessions.containsKey(id) &&
          allowed(id) &&
          needed(id)) {
        check(id, urgent: true);
      }
      if (timer.tick >= 2 ||
          !enabled ||
          reachable(id) ||
          sessions.containsKey(id) ||
          !needed(id)) {
        timer.cancel();
        _warmups.remove(id);
      }
    });
  }

  void check(String id, {bool urgent = false}) {
    if (live.contains(id)) {
      if (nowMs() - (touched[id] ?? 0) > 29500) {
        drop(id);
      } else {
        send(id, {'t': 'beat'});
        return;
      }
    }
    if (relayed.contains(id)) {
      if ((!online && testSignal == null) ||
          nowMs() - (touched[id] ?? 0) > 38000) {
        _dropRelay(id);
      } else {
        send(id, {'t': 'beat'});
        return;
      }
    }
    if (sessions.containsKey(id) &&
        nowMs() - created[id]! < (urgent ? 13500 : 26000)) {
      return;
    }
    if (sessions.containsKey(id)) drop(id, keepRelay: true);
    if (!online && testSignal == null) return;
    if (enabled && urgent && !heard(id)) box.verifyInbox();
    if ((_cooldown[id] ?? 0) > nowMs()) return;
    if (nowMs() - (tries[id] ?? 0) < (urgent ? 1200 : 3500)) return;
    tries[id] = nowMs();
    signal(id, {
      't': 'hello',
      'boot': boot,
      'need': urgent || needed(id),
      'relay': true,
    });
  }

  Future<void> incoming(String id, Obj e) async {
    if (!enabled && testSignal == null) return;
    final t = e['t'];
    if (t == 'request' ||
        t == 'approved' ||
        t == 'rejected' ||
        t == 'unlink' ||
        t == 'unlinkOk') {
      control(id, e);
      return;
    }
    if (t == 'hello') control(id, e);
    if (!allowed(id)) return;
    // Deliberately do not dispatch arbitrary events received via this mailbox.
    if (t == 'phone') {
      data(id, {...e, 'viaBox': true});
      return;
    }
    if (t == 'relay') {
      relayCapable.add(id);
      _heard[id] = nowMs();
      if (!live.contains(id)) _activateRelay(id);
      final p = e['p'];
      if (p is Map) _handleDataPacket(id, Obj.from(p));
      return;
    }
    if (t == 'relayPart') {
      relayCapable.add(id);
      _heard[id] = nowMs();
      if (!live.contains(id)) _activateRelay(id);
      _handleRelayPart(id, e);
      return;
    }
    if (t == 'hello' || t == 'ready') {
      final otherBoot = e['boot'];
      if (otherBoot is! String || otherBoot.isEmpty || otherBoot.length > 64) {
        return;
      }
      final previous = seenBoot[id];
      if (previous != null && previous != otherBoot) {
        drop(id);
        _cooldown.remove(id);
        _failures.remove(id);
      }
      // A peer requesting a fresh negotiation may have lost its half while
      // our old channel still claims to be open (for example a Wi-Fi switch).
      if (t == 'hello' &&
          e['need'] == true &&
          live.contains(id) &&
          nowMs() - (touched[id] ?? 0) > 5500) {
        drop(id);
      }
      seenBoot[id] = otherBoot;
      _heard[id] = nowMs();
      if (e['relay'] == true) relayCapable.add(id);
      final urgent = e['need'] == true || needed(id);
      if (t == 'hello') {
        signal(id, {
          't': 'ready',
          'boot': boot,
          'need': urgent,
          'relay': true,
        });
      }
      if (relayCapable.contains(id) &&
          !live.contains(id) &&
          !relayed.contains(id)) {
        _scheduleRelayFallback(id);
      }
      // As in 0.7, the lower identity always initiates when both are online.
      // Reserve capacity for active chats and limit simultaneous idle starts.
      final canStart =
          urgent ||
          (sessions.length < slots - 2 && sessions.length - live.length < 3);
      if (me.compareTo(id) < 0 &&
          canStart &&
          !sessions.containsKey(id) &&
          !relayed.contains(id) &&
          (_cooldown[id] ?? 0) <= nowMs() &&
          roomFor(id, urgent)) {
        await open(id, secret(), true);
      }
    } else if (t == 'sdp') {
      final sid = e['sid'] as String;
      if (sid.length != 20 || !RegExp(r'^[\w-]+$').hasMatch(sid)) return;
      if (e['kind'] == 'offer') {
        if (me.compareTo(id) < 0 ||
            sessions[id] == sid ||
            (_cooldown[id] ?? 0) > nowMs()) {
          return;
        }
        drop(id, keepRelay: true);
        if (!roomFor(id, true)) return;
        await open(id, sid, false);
      }
      if (sessions[id] != sid) {
        if (e['kind'] == 'ice' && _ice.length < 50) {
          final list = _ice.putIfAbsent('$id:$sid', () => []);
          if (list.length < 32) list.add(e);
        }
        return;
      }
      await rtc.invokeMethod('signal', {...e, 'id': sid});
      for (final p in _ice.remove('$id:$sid') ?? <Obj>[]) {
        await rtc.invokeMethod('signal', {...p, 'id': sid});
      }
    }
  }

  Future<void> open(String id, String sid, bool offer) async {
    _warmups.remove(id)?.cancel();
    sessions[id] = sid;
    activity[id] = created[id] = nowMs();
    if (relayCapable.contains(id) &&
        !live.contains(id) &&
        !relayed.contains(id)) {
      _scheduleRelayFallback(id);
    }
    try {
      await rtc
          .invokeMethod('open', {'id': sid, 'offer': offer})
          .timeout(const Duration(seconds: 5));
    } catch (_) {
      if (sessions[id] == sid) _lost(id);
    }
  }

  void drop(String id, {bool keepRelay = false}) {
    _warmups.remove(id)?.cancel();
    _recover.remove(id)?.cancel();
    final sid = sessions.remove(id);
    created.remove(id);
    tries.remove(id);
    if (sid != null) {
      _ice.remove('$id:$sid');
      rtc.invokeMethod('drop', {'id': sid}).catchError((_) {});
    }
    final wasLive = live.remove(id);
    var wasRelayed = false;
    if (!keepRelay) {
      _cancelRelayTimer(id);
      wasRelayed = relayed.remove(id);
      activity.remove(id);
      touched.remove(id);
    } else if (!relayed.contains(id)) {
      activity.remove(id);
      touched.remove(id);
    }
    if ((wasLive || wasRelayed) && !reachable(id)) state(id, false);
  }

  void _handleDataPacket(String id, Obj p) {
    touched[id] = nowMs();
    if (p['t'] == 'beat') {
      send(id, {'t': 'pong'});
    } else if (p['t'] != 'pong') {
      activity[id] = nowMs();
      data(id, p);
    }
  }

  void _handleRelayPart(String id, Obj e) {
    final rid = e['rid'], i = e['i'], n = e['n'], d = e['d'];
    if (rid is! String || rid.isEmpty || rid.length > 32) return;
    if (i is! int || n is! int || n < 1 || n > 32 || i < 0 || i >= n) return;
    if (d is! String || d.length > 20000) return;

    final now = nowMs();
    _relayParts.removeWhere((_, v) => now - v.updated > 25000);
    final key = '$id:$rid';
    var entry = _relayParts[key];
    if (entry == null) {
      if (_relayParts.length >= 16) {
        _relayParts.remove(_relayParts.keys.first);
      }
      entry = _relayParts[key] = _RelayPartBuf(n);
    }
    if (entry.total != n) return;
    entry.updated = now;
    try {
      entry.chunks[i] = base64Decode(d);
    } catch (_) {
      return;
    }
    if (entry.chunks.length == n) {
      _relayParts.remove(key);
      var totalLen = 0;
      for (var idx = 0; idx < n; idx++) {
        final part = entry.chunks[idx];
        if (part == null) return;
        totalLen += part.length;
      }
      if (totalLen > _maxRelayFrame) return;
      final out = Uint8List(totalLen);
      var off = 0;
      for (var idx = 0; idx < n; idx++) {
        final part = entry.chunks[idx]!;
        out.setRange(off, off + part.length, part);
        off += part.length;
      }
      try {
        final parsed = jsonDecode(utf8.decode(out)) as Obj;
        _handleDataPacket(id, parsed);
      } catch (_) {}
    }
  }

  void nativeEvent(Obj e) {
    final sid = (e['id'] ?? '') as String;
    if (sid.isEmpty || sid.startsWith('voice/') || sid.startsWith('video/')) {
      media(e);
      return;
    }
    final id = sessions.entries.where((kv) => kv.value == sid).firstOrNull?.key;
    if (id == null || !allowed(id)) return;
    switch (e['event']) {
      case 'signal':
        signal(id, {...e, 't': 'sdp', 'sid': sid});
      case 'up':
        _failures.remove(id);
        _cooldown.remove(id);
        _cancelRelayTimer(id);
        _recover.remove(id)?.cancel();
        activity[id] = touched[id] = nowMs();
        final wasRelayed = relayed.remove(id);
        if (live.add(id)) {
          if (!wasRelayed) {
            state(id, true);
          } else {
            tick();
          }
        }
      case 'unstable':
        if (!live.contains(id) || _recover.containsKey(id)) return;
        final last = touched[id];
        send(id, {'t': 'beat'});
        _recover[id] = Timer(const Duration(seconds: 4), () {
          _recover.remove(id);
          if (!enabled ||
              sessions[id] != sid ||
              !allowed(id) ||
              touched[id] != last) {
            return;
          }
          drop(id);
          warm(id);
        });
      case 'reopen':
        drop(id);
        if (enabled && allowed(id)) warm(id);
      case 'down':
        _lost(id);
      case 'data':
        _recover.remove(id)?.cancel();
        final raw = e['data'] as Uint8List;
        final p = raw.isNotEmpty && raw[0] == 0xf1
            ? readBlock(raw)
            : jsonDecode(utf8.decode(raw)) as Obj;
        _handleDataPacket(id, p);
    }
  }

  // File blocks bypass UTF-8 and base64. Keep the header fixed-width so
  // even multi-gigabyte resume offsets stay exact on the wire.
  static Uint8List encodeBlock(String mid, int offset, Uint8List bytes) {
    final raw = Uint8List(29 + bytes.length);
    raw[0] = 0xf1;
    raw.setRange(1, 21, ascii.encode(mid));
    ByteData.sublistView(raw).setInt64(21, offset);
    raw.setRange(29, raw.length, bytes);
    return raw;
  }

  static Obj readBlock(Uint8List raw) {
    if (raw.length <= 29 || raw[0] != 0xf1) throw const FormatException();
    return {
      't': 'fileBlock',
      'id': ascii.decode(Uint8List.sublistView(raw, 1, 21)),
      'offset': ByteData.sublistView(raw).getInt64(21),
      'data': Uint8List.sublistView(raw, 29),
    };
  }

  Future<bool> block(
    String id,
    String mid,
    int offset,
    Uint8List bytes, {
    required bool binary,
    int? blockSize,
  }) {
    if (!binary || testSend != null || isRelayed(id)) {
      return send(id, {
        't': 'fileBlock',
        'id': mid,
        'offset': offset,
        'data': base64Encode(bytes),
        if (binary || isRelayed(id)) 'v': 2,
        'bs': ?blockSize,
      });
    }
    if (!live.contains(id)) return Future.value(false);
    activity[id] = nowMs();
    return _write(id, encodeBlock(mid, offset, bytes));
  }

  Future<bool> fastBlock(
    String id,
    String mid,
    int pos,
    Uint8List raw, {
    required int budget,
    required bool inCall,
  }) {
    if (!live.contains(id)) return Future.value(false);
    raw[0] = 0xf1;
    raw.setRange(1, 21, ascii.encode(mid));
    ByteData.sublistView(raw).setInt64(21, pos);
    activity[id] = nowMs();
    return _write(id, raw, budget: budget, inCall: inCall);
  }

  Future<bool> _sendRelay(String id, Obj packet) async {
    if ((!enabled && testSignal == null) ||
        (!online && testSignal == null) ||
        !relayed.contains(id)) {
      return false;
    }
    if (packet['t'] != 'beat' && packet['t'] != 'pong') activity[id] = nowMs();
    final raw = utf8.encode(jsonEncode(packet));
    if (raw.length <= _relayInlineMax) {
      signal(id, {'t': 'relay', 'p': packet});
      return true;
    }
    if (raw.length > _maxRelayFrame) return false;
    final total = (raw.length + _relayPartChunk - 1) ~/ _relayPartChunk;
    if (total > 32) return false;
    final rid = secret(9);
    final pace = testSignal == null;
    _relayTx = _relayTx.then((_) async {
      for (var idx = 0; idx < total; idx++) {
        if ((!enabled && testSignal == null) ||
            (!online && testSignal == null) ||
            !relayed.contains(id)) {
          return;
        }
        final start = idx * _relayPartChunk;
        final end = (start + _relayPartChunk).clamp(0, raw.length);
        signal(id, {
          't': 'relayPart',
          'rid': rid,
          'i': idx,
          'n': total,
          'd': base64Encode(raw.sublist(start, end)),
        });
        if (pace && idx + 1 < total) {
          await Future<void>.delayed(const Duration(milliseconds: 45));
        }
      }
    }).catchError((_) {});
    return true;
  }

  Future<bool> send(String id, Obj packet) async {
    if (live.contains(id)) {
      if (packet['t'] != 'beat' && packet['t'] != 'pong') {
        activity[id] = nowMs();
      }
      if (testSend != null) return testSend!(id, packet);
      return _write(id, utf8.encode(jsonEncode(packet)));
    }
    if (relayed.contains(id)) {
      return _sendRelay(id, packet);
    }
    return false;
  }

  Future<bool> _write(
    String id,
    Uint8List bytes, {
    int? budget,
    bool inCall = false,
  }) async {
    try {
      return await rtc.invokeMethod<bool>('send', {
            'id': sessions[id],
            'data': bytes,
            'fileBudget': ?budget,
            if (inCall) 'inCall': true,
          }) ??
          false;
    } catch (_) {
      return false;
    }
  }
}
