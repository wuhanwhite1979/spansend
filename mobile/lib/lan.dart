import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:typed_data';
import 'content_policy.dart';
import 'package:cryptography/cryptography.dart';

typedef Obj = Map<String, dynamic>;
const lotusPort = 39641, lobby = 'all';
final _rng = Random.secure();
String secret([int n = 15]) => base64Url
    .encode(List.generate(n, (_) => _rng.nextInt(256)))
    .replaceAll('=', '');
String newPin() => List.generate(8, (_) => _rng.nextInt(10)).join();
String userName(String text) {
  final clean = text
      .replaceAll(
        RegExp(r'[\u0000-\u001f\u007f-\u009f\u202a-\u202e\u2066-\u2069]'),
        '',
      )
      .trim();
  if (clean.isEmpty || clean.runes.length > 18) {
    throw const FormatException('Display name must be 1–18 characters');
  }
  ContentPolicy.check(clean);
  return clean;
}

bool localAddress(String a) {
  final ip = InternetAddress.tryParse(a);
  if (ip == null || ip.type != InternetAddressType.IPv4) return false;
  final b = ip.rawAddress;
  return b[0] == 10 ||
      b[0] == 192 && b[1] == 168 ||
      b[0] == 172 && b[1] >= 16 && b[1] < 32;
}

Future<List<String>> addresses() async {
  final out = <String>{};
  final interfaces = await NetworkInterface.list(
    type: InternetAddressType.IPv4,
  );
  interfaces.sort(
    (a, b) => (a.name.startsWith('wlan') ? 0 : 1).compareTo(
      b.name.startsWith('wlan') ? 0 : 1,
    ),
  );
  for (final i in interfaces) {
    if (RegExp('^(rmnet|ccmni|tun|pdp_ip|utun)').hasMatch(i.name)) continue;
    for (final h in i.addresses) {
      if (localAddress(h.address)) out.add(h.address);
    }
  }
  return out.toList();
}

Future<List<String>> nearby() async {
  final s = await RawDatagramSocket.bind(InternetAddress.anyIPv4, 0);
  final hosts = <String>{};
  final stamp = 'lotus:ask:1:${secret(8)}';
  try {
    s.broadcastEnabled = true;
    s.listen((e) {
      if (e == RawSocketEvent.read) {
        final d = s.receive();
        if (d != null &&
            d.port == lotusPort &&
            localAddress(d.address.address) &&
            utf8.decode(d.data, allowMalformed: true) == '$stamp:yes') {
          hosts.add(d.address.address);
        }
      }
    }, onError: (_) {});
    for (int i = 0; i < 3; i++) {
      s.send(utf8.encode(stamp), InternetAddress('255.255.255.255'), lotusPort);
      await Future<void>.delayed(const Duration(milliseconds: 460));
    }
  } finally {
    s.close();
  }
  return hosts.toList();
}

Stream<Uint8List> _frames(Socket s) async* {
  final buf = BytesBuilder(copy: false);
  await for (final chunk in s) {
    buf.add(chunk);
    while (buf.length >= 4) {
      final all = buf.takeBytes();
      final size = ByteData.sublistView(all).getUint32(0);
      if (size == 0 || size > 360000) throw const FormatException('Payload size limit exceeded');
      if (all.length < size + 4) {
        buf.add(all);
        break;
      }
      if (all.length > size + 4) buf.add(Uint8List.sublistView(all, 4 + size));
      yield Uint8List.sublistView(all, 4, 4 + size);
    }
  }
}

class _Wire {
  final Socket socket;
  late final StreamIterator<Uint8List> read;
  final _cipher = AesGcm.with256bits();
  late final SecretKey tx, rx;
  int _sent = 0, _received = 0, _pending = 0;
  bool closed = false;
  Future<void> queue = Future.value();
  _Wire(this.socket) {
    socket.setOption(SocketOption.tcpNoDelay, true);
    read = StreamIterator(_frames(socket));
    socket.done.catchError((_) {});
  }
  Future<void> _send(List<int> b) async {
    if (closed) throw const SocketException('Connection closed');
    socket.add((ByteData(4)..setUint32(0, b.length)).buffer.asUint8List());
    socket.add(b);
    await socket.flush();
  }

  Future<Uint8List> _take(int sec) async {
    if (!await read.moveNext().timeout(Duration(seconds: sec))) {
      throw const SocketException('Connection closed');
    }
    return read.current;
  }

  Future<void> open(bool server, String code) async {
    final dh = X25519();
    final pair = await dh.newKeyPair();
    final self = (await pair.extractPublicKey()).bytes;
    await _send(self);
    final peer = await _take(7);
    if (peer.length != 32) throw const FormatException();
    final shared = await dh.sharedSecretKey(
      keyPair: pair,
      remotePublicKey: SimplePublicKey(peer, type: KeyPairType.x25519),
    );
    if ((await shared.extractBytes()).every((n) => n == 0)) {
      throw const FormatException();
    }
    final keys = await Hkdf(hmac: Hmac.sha256(), outputLength: 64).deriveKey(
      secretKey: shared,
      nonce: utf8.encode('lianxin/1/$code'),
      info: server ? [...self, ...peer] : [...peer, ...self],
    );
    tx = SecretKey(server ? keys.bytes.sublist(0, 32) : keys.bytes.sublist(32));
    rx = SecretKey(server ? keys.bytes.sublist(32) : keys.bytes.sublist(0, 32));
  }

  Uint8List _nonce(int n) =>
      (ByteData(12)..setUint64(4, n)).buffer.asUint8List();
  Future<void> send(Obj packet) {
    if (++_pending > 28) {
      close();
      return Future.error(const SocketException('Network busy'));
    }
    final p = queue.then((_) async {
      final box = await _cipher.encrypt(
        utf8.encode(jsonEncode(packet)),
        secretKey: tx,
        nonce: _nonce(++_sent),
      );
      await _send([
        ...box.cipherText,
        ...box.mac.bytes,
      ]).timeout(const Duration(seconds: 10));
    });
    queue = p
        .catchError((_) {
          close();
        })
        .whenComplete(() {
          _pending--;
        });
    return p;
  }

  void post(Obj o) {
    send(o).catchError((_) {
      close();
    });
  }

  Future<Obj> next([int sec = 42]) async {
    final raw = await _take(sec);
    if (raw.length <= 16) throw const FormatException();
    final end = raw.length - 16;
    final unpack = await _cipher.decrypt(
      SecretBox(
        raw.sublist(0, end),
        nonce: _nonce(++_received),
        mac: Mac(raw.sublist(end)),
      ),
      secretKey: rx,
    );
    return jsonDecode(utf8.decode(unpack)) as Obj;
  }

  void close() {
    if (closed) return;
    closed = true;
    socket.destroy();
  }
}

class Message {
  final String id, from, to, nick, body;
  final int ts;
  final bool photo;
  const Message(
    this.id,
    this.from,
    this.to,
    this.nick,
    this.body,
    this.ts,
    this.photo,
  );
  Obj toJson() => {
    'id': id,
    'from': from,
    'to': to,
    'nick': nick,
    'body': body,
    'ts': ts,
    'photo': photo,
  };
  Message.load(Obj m)
    : this(
        m['id'],
        m['from'],
        m['to'],
        m['nick'],
        m['body'],
        m['ts'],
        m['photo'] == true,
      );
  String thread(String self) =>
      to == lobby ? lobby : (from == self ? to : from);
  String get preview => photo ? '[Image]' : body;
}

Future<String> _id(String seed, String room) async => base64Url.encode(
  (await Sha256().hash(utf8.encode('$room/$seed'))).bytes.sublist(0, 15),
);

class ChatLink {
  final bool hosting;
  final String name, code, addr;
  late final String id, room;
  int port;
  final void Function() changed;
  final void Function(Message) incoming;
  final void Function(String) notice;
  ServerSocket? _server;
  RawDatagramSocket? _discovery;
  final _connections = <String, _Wire>{};
  final _sockets = <_Wire>{};
  final _attempts = <String, List<int>>{};
  _Wire? _upstream;
  Timer? _timer;
  bool stopped = false, connected = false;
  final members = <String, String>{};
  final _waiting = <String, Completer<void>>{};
  ChatLink({
    required this.hosting,
    required this.name,
    required this.code,
    required this.changed,
    required this.incoming,
    required this.notice,
    this.addr = '',
    this.port = lotusPort,
  });
  Future<void> start(String seed, {bool loopback = false}) async {
    try {
      userName(name);
      if (!RegExp(r'^\d{8}$').hasMatch(code)) {
        throw const FormatException('Enter the 8-character invite code shown by host');
      }
      if (hosting) {
        room = secret();
        id = await _id(seed, room);
        _server = await ServerSocket.bind(
          loopback ? InternetAddress.loopbackIPv4 : InternetAddress.anyIPv4,
          port,
        );
        port = _server!.port;
        members[id] = name;
        _server!.listen(
          (s) => _accept(s, loopback),
          onError: (_) {
            notice('Room connection error');
          },
        );
        if (!loopback) await _advertise();
      } else {
        if (!localAddress(addr) && !(loopback && addr == '127.0.0.1')) {
          throw const FormatException('Enter host LAN IPv4 address');
        }
        final s = await Socket.connect(
          addr,
          port,
          timeout: const Duration(seconds: 5),
        );
        final w = _upstream = _Wire(s);
        _sockets.add(w);
        await w.open(false, code);
        final ready = await w.next(8);
        room = ready['room'] as String;
        if (room.length != 20) throw const FormatException();
        final proof = await _id(seed, 'ticket:$room');
        id = await _id(proof, room);
        await w.send({'ticket': proof, 'name': name});
        final welcome = await w.next(8);
        if (welcome['err'] != null) {
          ContentPolicy.check(welcome['err']);
          throw FormatException(welcome['err']);
        }
        _list(welcome);
        if (!members.containsKey(id)) throw const FormatException('Failed to confirm room join');
        unawaited(_run(w));
      }
      connected = true;
      _timer = Timer.periodic(const Duration(seconds: 12), (_) {
        if (hosting) {
          for (final w in _connections.values.toList()) {
            w.post({'t': 'ping'});
          }
        } else {
          _upstream?.post({'t': 'ping'});
        }
      });
    } catch (_) {
      close();
      rethrow;
    }
  }

  Future<void> _advertise() async {
    try {
      final d = await RawDatagramSocket.bind(InternetAddress.anyIPv4, port);
      _discovery = d;
      d.listen((ev) {
        if (ev != RawSocketEvent.read) return;
        final pkt = d.receive();
        if (pkt == null ||
            !localAddress(pkt.address.address) ||
            pkt.data.length > 48) {
          return;
        }
        final msg = utf8.decode(pkt.data, allowMalformed: true);
        if (RegExp(r'^lotus:ask:1:[\w-]{11}$').hasMatch(msg)) {
          try {
            d.send(utf8.encode('$msg:yes'), pkt.address, pkt.port);
          } catch (_) {}
        }
      }, onError: (_) {});
    } catch (_) {
      /* manual join still available */
    }
  }

  Future<void> _accept(Socket s, bool loopback) async {
    final remote = s.remoteAddress.address;
    if (stopped ||
        (!loopback && !localAddress(remote)) ||
        _sockets.length >= 20) {
      s.destroy();
      return;
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    _attempts.removeWhere((_, a) => a.isEmpty || now - a.last > 60000);
    final attempts = _attempts.putIfAbsent(remote, () => []);
    attempts.removeWhere((n) => now - n > 60000);
    if (attempts.length >= 8) {
      s.destroy();
      return;
    }
    attempts.add(now);
    final w = _Wire(s);
    _sockets.add(w);
    String? key;
    try {
      await w.open(true, code);
      await w.send({'room': room});
      final hello = await w.next(9);
      final nick = userName(hello['name']);
      final ticket = hello['ticket'] as String;
      if (ticket.length != 20) return;
      key = await _id(ticket, room);
      if (stopped) return;
      if (members.containsKey(key) || members.values.contains(nick)) {
        await w.send({'err': 'Display name or device already in room'});
        return;
      }
      if (_connections.length >= 11) {
        await w.send({'err': 'Room is full'});
        return;
      }
      attempts.remove(now);
      members[key] = nick;
      _connections[key] = w;
      _announce();
      while (!stopped) {
        final p = await w.next();
        if (p['t'] == 'ping') continue;
        if (p['t'] == 'send') {
          try {
            _route(key, p);
          } on FormatException catch (e) {
            w.post({'t': 'error', 'id': p['id'], 'msg': e.message});
          }
        }
      }
    } catch (_) {
      /* disconnect */
    } finally {
      w.close();
      _sockets.remove(w);
      if (key != null && _connections[key] == w) {
        _connections.remove(key);
        members.remove(key);
        if (!stopped) _announce();
      }
    }
  }

  void _announce() {
    for (final w in _connections.values.toList()) {
      w.post({'t': 'peers', 'members': Map.of(members)});
    }
    changed();
  }

  void _list(Obj p) {
    final names = Map<String, String>.from(p['members']);
    if (names.length > 12 || !names.containsKey(id)) {
      throw const FormatException();
    }
    for (final entry in names.entries) {
      if (entry.key.length != 20 || userName(entry.value) != entry.value) {
        throw const FormatException();
      }
    }
    members
      ..clear()
      ..addAll(names);
  }

  void _route(String sender, Obj data) {
    final target = data['to'] as String;
    final body = data['body'] as String;
    final pic = data['photo'] == true;
    if (target != lobby && (!members.containsKey(target) || sender == target)) {
      throw const FormatException('Peer is offline');
    }
    if (body.trim().isEmpty || body.length > (pic ? 262144 : 3000)) {
      throw const FormatException('Message is empty or too long');
    }
    if (pic &&
        (!body.startsWith('/9j/') || base64Decode(body).length > 196608)) {
      throw const FormatException('Unsupported image format');
    }
    if (!pic) ContentPolicy.check(body);
    final m = Message(
      data['id'],
      sender,
      target,
      members[sender]!,
      body,
      DateTime.now().millisecondsSinceEpoch,
      pic,
    );
    if (m.id.length != 20) throw const FormatException('Invalid message ID');
    for (final entry in _connections.entries.toList()) {
      if (target == lobby || entry.key == target || entry.key == sender) {
        entry.value.post({'t': 'msg', 'data': m.toJson()});
      }
    }
    if (target == lobby || target == id || sender == id) incoming(m);
  }

  Future<void> _run(_Wire w) async {
    try {
      while (!stopped) {
        final p = await w.next();
        if (p['t'] == 'peers') {
          _list(p);
          changed();
        }
        if (p['t'] == 'msg') {
          final m = Message.load(p['data']);
          if (m.id.length != 20 ||
              members[m.from] != m.nick ||
              m.body.length > (m.photo ? 262144 : 3000) ||
              (m.to != lobby && m.to != id && m.from != id) ||
              m.ts < 0 ||
              m.ts > 253402300799999) {
            throw const FormatException();
          }
          if (m.photo &&
              (!m.body.startsWith('/9j/') ||
                  base64Decode(m.body).length > 196608)) {
            throw const FormatException();
          }
          if (m.photo || !ContentPolicy.blocked(m.body)) incoming(m);
          _waiting.remove(m.id)?.complete();
        }
        if (p['t'] == 'error') {
          final reason = p['msg'] as String;
          _waiting
              .remove(p['id'])
              ?.completeError(
                FormatException(
                  ContentPolicy.blocked(reason) ? 'Send failed' : reason,
                ),
              );
        }
      }
    } catch (_) {
      /* reset below */
    } finally {
      _timer?.cancel();
      w.close();
      connected = false;
      for (final c in _waiting.values) {
        c.completeError(const SocketException('Send confirmation timed out'));
      }
      _waiting.clear();
      if (!stopped) {
        members.clear();
        changed();
        notice('Disconnected from host — please rejoin');
      }
    }
  }

  Future<void> send(String target, String body, {bool photo = false}) async {
    if (!connected) throw const SocketException('Connection closed');
    if (!photo) {
      if (body.length > 3000) throw const FormatException('Message is empty or too long');
      ContentPolicy.check(body);
    }
    final mid = secret();
    final packet = {
      't': 'send',
      'id': mid,
      'to': target,
      'body': body,
      'photo': photo,
    };
    if (hosting) {
      _route(id, packet);
      return;
    }
    final done = _waiting[mid] = Completer<void>();
    _upstream!.post(packet);
    try {
      await done.future.timeout(const Duration(seconds: 15));
    } finally {
      _waiting.remove(mid);
    }
  }

  void close() {
    stopped = true;
    connected = false;
    _timer?.cancel();
    _discovery?.close();
    _server?.close();
    for (final w in _sockets.toList()) {
      w.close();
    }
  }
}
