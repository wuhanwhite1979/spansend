import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';
import 'package:crypto/crypto.dart' as digest;
import 'package:cryptography/cryptography.dart';
import 'lan.dart';

String b64(List<int> b) => base64Url.encode(b).replaceAll('=', '');
bool validId(String id) {
  if (!RegExp(r'^[\w-]{43}$').hasMatch(id)) return false;
  try {
    final b = base64Url.decode('$id=');
    return b.last < 128 && b64(b) == id;
  } catch (_) {
    return false;
  }
}

String inbox(String id) =>
    'lotus2/v1/${digest.sha256.convert(utf8.encode('inbox/$id'))}';

class Identity {
  final SimpleKeyPair pair;
  final String id, seed;
  Identity._(this.pair, this.id, this.seed);
  static Future<Identity> create([String? seed]) async {
    final raw = seed ?? secret(32);
    final key = await X25519().newKeyPairFromSeed(base64Url.decode('$raw='));
    return Identity._(key, b64((await key.extractPublicKey()).bytes), raw);
  }

  final _keys = <String, SecretKey>{};
  final _seen = <String>{};
  final cipher = AesGcm.with256bits();
  Future<SecretKey> _key(String other) async {
    if (!validId(other) || id == other) throw const FormatException();
    if (_keys.containsKey(other)) return _keys[other]!;
    final shared = await X25519().sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(
        base64Url.decode('$other='),
        type: KeyPairType.x25519,
      ),
    );
    if ((await shared.extractBytes()).every((x) => x == 0)) {
      throw const FormatException();
    }
    final key = await Hkdf(hmac: Hmac.sha256(), outputLength: 32).deriveKey(
      secretKey: shared,
      nonce: utf8.encode('lotus-signaling-2'),
      info: utf8.encode(([id, other]..sort()).join('/')),
    );
    if (_keys.length >= 128) _keys.remove(_keys.keys.first);
    return _keys[other] = key;
  }

  Future<List<int>> seal(String dest, Obj event) async {
    final box = await cipher.encrypt(
      utf8.encode(
        jsonEncode({...event, 'at': DateTime.now().millisecondsSinceEpoch}),
      ),
      secretKey: await _key(dest),
      aad: utf8.encode('$id/$dest'),
    );
    return [...ascii.encode(id), ...box.concatenation()];
  }

  Future<(String, Obj)> open(List<int> msg) async {
    if (msg.length < 75 || msg.length > 24000) throw const FormatException();
    final other = ascii.decode(msg.sublist(0, 43));
    final box = SecretBox.fromConcatenation(
      msg.sublist(43),
      nonceLength: 12,
      macLength: 16,
    );
    final raw = await cipher.decrypt(
      box,
      secretKey: await _key(other),
      aad: utf8.encode('$other/$id'),
    );
    final event = jsonDecode(utf8.decode(raw)) as Obj;
    if ((DateTime.now().millisecondsSinceEpoch - (event['at'] as int)).abs() >
            180000 ||
        !_seen.add(b64(box.mac.bytes))) {
      throw const FormatException();
    }
    if (_seen.length > 4096) _seen.remove(_seen.first);
    return (other, event);
  }
}

// A small MQTT 3.1.1 client: clean session, encrypted single-recipient envelopes,
// QoS 0, no retain. Supports custom self-hosted / Pro Relay brokers with optional
// username & password authentication over WSS, WS, MQTTS, or MQTT.
class Mailbox {
  final Identity identity;
  final void Function(String, Obj) onSignal;
  final void Function(bool) status;
  String customUrl;
  String username;
  String password;
  Mailbox(
    this.identity,
    this.onSignal,
    this.status, {
    this.customUrl = '',
    this.username = '',
    this.password = '',
  });

  String get endpointLabel =>
      customUrl.trim().isEmpty ? 'relay.minicastai.com (Default)' : customUrl.trim();

  void configure({String url = '', String user = '', String pass = ''}) {
    final nextUrl = url.trim();
    final nextUser = user.trim();
    if (customUrl == nextUrl && username == nextUser && password == pass) {
      return;
    }
    customUrl = nextUrl;
    username = nextUser;
    password = pass;
    if (!closed) networkChanged();
  }

  // Public discovery uses a hashed short name. A fresh challenge is answered
  // only through the requester's existing encrypted public-key inbox.
  String alias = '';
  String _candidate = '';
  String? get _watch => alias.isNotEmpty
      ? alias
      : _candidate.isEmpty
      ? null
      : _candidate;
  String _topic(String name) =>
      'lotus3/find/${digest.sha256.convert(utf8.encode('莲信号/${name.toLowerCase()}'))}';
  final _queries = <String, Set<String>>{};
  final _checks = <String>{};
  final _rate = <String, int>{};
  int _number = 16;
  int _ticket() => _number = (_number + 1) % 62000 + 1;
  void _sub(String name, bool enable) {
    if (!online || name.isEmpty) return;
    final n = _ticket();
    _write(enable ? 130 : 162, [
      n >> 8,
      n & 255,
      ...string(_topic(name)),
      if (enable) 0,
    ]);
  }

  void bind(String name) {
    final old = _watch;
    alias = name;
    _candidate = '';
    if (old != name) {
      if (old != null) _sub(old, false);
      _sub(name, true);
    }
  }

  void _answer(List<int> packet) {
    if (packet.length > 180 || _watch == null) return;
    try {
      final q = jsonDecode(utf8.decode(packet)) as Obj;
      final id = q['from'] as String, stamp = q['stamp'] as String;
      if (stamp.length != 20 || !validId(id)) return;
      if (id == identity.id) {
        if (_queries.containsKey(stamp)) _checks.add(stamp);
        return;
      }
      if (alias.isEmpty && q['claim'] != true) return;
      if (alias.isEmpty && id.compareTo(identity.id) < 0) return;
      final now = DateTime.now().millisecondsSinceEpoch;
      _rate.removeWhere((_, t) => now - t > 5000);
      if (_rate.length >= 30 || _rate.containsKey('$id:$stamp')) return;
      _rate['$id:$stamp'] = now;
      send(id, {'t': 'found', 'stamp': stamp});
    } catch (_) {}
  }

  Future<Set<String>> lookup(String name, {bool claim = false}) async {
    if (!online || closed) {
      throw const FormatException('Connecting to signaling server, please retry');
    }
    if (claim && (alias.isNotEmpty || _candidate.isNotEmpty)) {
      throw const FormatException('Already registered or registering');
    }
    final epoch = gen;
    final token = secret(), found = <String>{};
    _queries[token] = found;
    if (claim) {
      _candidate = name;
      _sub(name, true);
    }
    try {
      final packet = [
        ...string(_topic(name)),
        ...utf8.encode(
          jsonEncode({'from': identity.id, 'stamp': token, 'claim': claim}),
        ),
      ];
      _write(48, packet);
      await Future<void>.delayed(const Duration(milliseconds: 850));
      if (found.isEmpty && online) _write(48, packet);
      await Future<void>.delayed(const Duration(milliseconds: 1350));
      if (!online || gen != epoch || claim && !_checks.contains(token)) {
        throw const FormatException('Signaling connection unstable, please retry');
      }
      return found;
    } finally {
      _checks.remove(token);
      _queries.remove(token);
      if (claim) {
        _sub(name, false);
        _candidate = '';
      }
    }
  }

  Socket? _socket;
  WebSocket? _ws;
  Timer? timer, retry;
  bool closed = false, online = false, connecting = false;
  int gen = 0, attempts = 0;
  List<int> buffer = [];
  DateTime _last = DateTime.now();
  Future<void> _rx = Future.value(), _tx = Future.value();
  int queued = 0;
  Timer? _probe;
  String? _challenge;
  bool _preferSocket = true;
  DateTime _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
  // A TCP connection and a SUBACK are not proof that the inbox can receive.
  // Reflect a random, non-retained marker; it contains no message or profile.
  void verifyInbox() {
    if (closed || !online || _probe != null) return;
    final now = DateTime.now();
    if (now.difference(_lastCheck).inSeconds.abs() < 25) return;
    _lastCheck = now;
    final epoch = gen;
    final challenge = _challenge = 'LX?${secret()}';
    _probe = Timer(const Duration(seconds: 7), () {
      if (gen != epoch || closed || _challenge != challenge) return;
      networkChanged();
    });
    _write(48, [...string(inbox(identity.id)), ...ascii.encode(challenge)]);
  }

  void _verified() {
    _challenge = null;
    _probe?.cancel();
    _probe = null;
    _lastCheck = DateTime.now();
  }

  static List<int> string(String s) {
    final b = utf8.encode(s);
    return [b.length >> 8, b.length & 255, ...b];
  }

  static List<int> frame(int type, List<int> bytes) {
    int n = bytes.length;
    final prefix = [type];
    do {
      int part = n % 128;
      n ~/= 128;
      prefix.add(n > 0 ? part | 128 : part);
    } while (n != 0);
    return Uint8List.fromList([...prefix, ...bytes]);
  }

  void _write(int header, List<int> packet) {
    final msg = frame(header, packet);
    try {
      _socket?.add(msg);
      _ws?.add(msg);
    } catch (_) {
      _fail(gen);
    }
  }

  void close() {
    closed = true;
    _fail(gen);
  }

  void _fail(int token) {
    if (gen != token) return;
    gen++;
    _verified();
    _lastCheck = DateTime.fromMillisecondsSinceEpoch(0);
    timer?.cancel();
    retry?.cancel();
    connecting = false;
    buffer = [];
    final s = _socket;
    _socket = null;
    s?.destroy();
    final w = _ws;
    _ws = null;
    w?.close();
    final wasOnline = online;
    online = false;
    if (wasOnline && !closed) status(false);
    if (!closed) retry = Timer(Duration(seconds: attempts > 3 ? 16 : 4), start);
  }

  void maintain() {
    if (closed || connecting) return;
    if (!online) {
      start();
    } else if (DateTime.now().difference(_last).inSeconds > 45) {
      networkChanged();
    }
  }

  void networkChanged() {
    if (closed) return;
    _fail(gen);
    start();
  }

  Future<void> start() async {
    if (closed || online || connecting) return;
    retry?.cancel();
    connecting = true;
    final token = ++gen;
    attempts++;
    timer = Timer(const Duration(seconds: 14), () => _fail(token));
    try {
      Stream<dynamic> stream;
      final endpoint = customUrl.trim();
      if (endpoint.isEmpty) {
        final useSocket = _preferSocket;
        _preferSocket = !useSocket;
        if (useSocket) {
          final s = await SecureSocket.connect(
            'relay.minicastai.com',
            8883,
            timeout: const Duration(seconds: 8),
          );
          s.done.catchError((_) {});
          if (token != gen) {
            s.destroy();
            return;
          }
          stream = _socket = s;
        } else {
          final w = await WebSocket.connect(
            'wss://relay.minicastai.com/mqtt',
            protocols: ['mqtt'],
          ).timeout(const Duration(seconds: 10));
          if (token != gen) {
            w.close();
            return;
          }
          stream = _ws = w;
        }
      } else {
        final uri = Uri.parse(endpoint);
        final scheme = uri.scheme.toLowerCase();
        if (scheme == 'wss' || scheme == 'ws') {
          final w = await WebSocket.connect(
            endpoint,
            protocols: ['mqtt'],
          ).timeout(const Duration(seconds: 10));
          if (token != gen) {
            w.close();
            return;
          }
          stream = _ws = w;
        } else if (scheme == 'mqtts' || scheme == 'ssl' || scheme == 'tls') {
          final s = await SecureSocket.connect(
            uri.host,
            uri.hasPort ? uri.port : 8883,
            timeout: const Duration(seconds: 8),
          );
          s.done.catchError((_) {});
          if (token != gen) {
            s.destroy();
            return;
          }
          stream = _socket = s;
        } else if (scheme == 'mqtt' || scheme == 'tcp') {
          final s = await Socket.connect(
            uri.host,
            uri.hasPort ? uri.port : 1883,
            timeout: const Duration(seconds: 8),
          );
          s.done.catchError((_) {});
          if (token != gen) {
            s.destroy();
            return;
          }
          stream = _socket = s;
        } else {
          throw const FormatException('Unsupported MQTT scheme');
        }
      }
      stream.listen(
        (msg) {
          if (token != gen) return;
          try {
            _parse(msg as List<int>, token);
          } catch (_) {
            _fail(token);
          }
        },
        onDone: () => _fail(token),
        onError: (_) => _fail(token),
      );
      final hasUser = username.isNotEmpty;
      final hasPass = hasUser && password.isNotEmpty;
      final flags = 2 | (hasUser ? 0x80 : 0) | (hasPass ? 0x40 : 0);
      _write(16, [
        ...string('MQTT'),
        4,
        flags,
        0,
        45,
        ...string('mc${secret(12)}'),
        if (hasUser) ...string(username),
        if (hasPass) ...string(password),
      ]);
    } catch (_) {
      _fail(token);
    }
  }

  void _parse(List<int> data, int token) {
    buffer.addAll(data);
    while (buffer.length > 1 && token == gen) {
      int n = 0, pos = 1, shift = 0;
      while (true) {
        if (pos >= buffer.length) return;
        final v = buffer[pos++];
        n |= (v & 127) << shift;
        if (n > 30000 || pos > 4) throw const FormatException();
        if (v < 128) break;
        shift += 7;
      }
      if (pos + n > buffer.length) return;
      final type = buffer[0] >> 4, b = buffer.sublist(pos, pos + n);
      buffer = buffer.sublist(pos + n);
      _last = DateTime.now();
      if (type == 2) {
        if (b[1] != 0) throw const FormatException();
        _write(130, [0, 1, ...string(inbox(identity.id)), 0]);
      } else if (type == 9) {
        if (b[2] != 0) throw const FormatException();
        if (b[0] != 0 || b[1] != 1) continue;
        connecting = false;
        online = true;
        attempts = 0;
        timer?.cancel();
        timer = Timer.periodic(const Duration(seconds: 21), (_) {
          if (DateTime.now().difference(_last).inSeconds > 53) {
            _fail(token);
          } else {
            _write(192, []);
          }
        });
        if (_watch != null) _sub(_watch!, true);
        status(true);
      } else if (type == 3 && queued < 100) {
        final offset = 2 + (b[0] << 8) + b[1];
        if (offset >= b.length) continue;
        final path = utf8.decode(b.sublist(2, offset), allowMalformed: true);
        if (_watch != null && path == _topic(_watch!)) {
          _answer(b.sublist(offset));
          continue;
        }
        if (path != inbox(identity.id)) continue;
        if (b.length - offset < 75) {
          if (_challenge != null &&
              b.length - offset == _challenge!.length &&
              ascii.decode(b.sublist(offset), allowInvalid: true) ==
                  _challenge) {
            _verified();
          }
          continue;
        }
        queued++;
        _rx = _rx.then((_) async {
          try {
            final result = await identity.open(b.sublist(offset));
            if (!closed && gen == token) {
              _verified();
              if (result.$2['t'] == 'found') {
                _queries[result.$2['stamp']]?.add(result.$1);
              } else {
                onSignal(result.$1, result.$2);
              }
            }
          } catch (_) {
          } finally {
            queued--;
          }
        });
      }
    }
  }

  Future<void> send(String to, Obj msg) {
    if (!online) return Future.value();
    final epoch = gen;
    return _tx = _tx.then((_) async {
      try {
        if (epoch != gen || closed) return;
        final payload = await identity.seal(to, msg);
        if (online && !closed && epoch == gen && payload.length <= 24000) {
          _write(48, [...string(inbox(to)), ...payload]);
        }
      } catch (_) {}
    });
  }
}
