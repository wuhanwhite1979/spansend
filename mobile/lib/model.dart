import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'lan.dart';
import 'content_policy.dart';

const native = MethodChannel('lotus/native');

class Entry {
  final Message msg;
  final String self, room, label;
  Entry(this.msg, this.self, this.room, this.label);
  bool get mine => self == msg.from;
  late final bool hidden =
      ContentPolicy.blocked(label) ||
      ContentPolicy.blocked(msg.nick) ||
      (!msg.photo && ContentPolicy.blocked(msg.body));
  String get key => msg.thread(self);
  Obj toJson() => {
    'm': msg.toJson(),
    'self': self,
    'room': room,
    'label': label,
  };
  Entry.load(Obj o)
    : this(Message.load(o['m']), o['self'], o['room'], o['label']);
}

class LotusModel extends ChangeNotifier {
  final void Function(String) notify;
  LotusModel(this.notify);
  String seed = secret(24), nickname = '', lastHost = '';
  File? data;
  final archive = <Entry>[];
  int _chars = 0;
  Future<void> _saving = Future.value();
  int _version = 0;
  ChatLink? session;
  ChatLink get link => session!;
  List<String> ips = [];
  bool get joined => session != null;
  final names = <String, String>{};
  final unread = <String, int>{};
  String? active;
  String label(String key) => key == lobby ? 'LAN Room' : names[key] ?? 'Room Member';
  bool available(String key) =>
      link.connected && (key == lobby || link.members.containsKey(key));
  Iterable<Entry> get current => archive.where(
    (e) => e.room == link.room && e.self == link.id && !e.hidden,
  );
  List<Entry> history(String key) =>
      current.where((e) => e.key == key).toList();
  Map<String, Entry> get latest => {for (final e in current) e.key: e};
  int get count => unread.values.fold(0, (a, b) => a + b);
  Future<void> init({String? dir}) async {
    try {
      dir ??= await native.invokeMethod<String>('folder');
      if (dir == null) throw StateError('folder');
      data = File('$dir/lotus.json');
      if (!await data!.exists()) return;
      final o = jsonDecode(await data!.readAsString()) as Obj;
      seed = o['seed'];
      nickname = o['nick'];
      if (ContentPolicy.blocked(nickname)) nickname = 'SpanSend User';
      lastHost = o['host'];
      for (final e in o['items']) {
        _store(Entry.load(e));
      }
    } catch (_) {
      notify('Failed to read local history');
    }
  }

  void _store(Entry e) {
    _chars += e.msg.body.length;
    archive.add(e);
    while (archive.length > 300 || _chars > 6000000) {
      _chars -= archive.removeAt(0).msg.body.length;
    }
  }

  Future<void> save() {
    final file = data;
    if (file == null) return Future.value();
    final v = ++_version;
    return _saving = _saving
        .then((_) async {
          if (v != _version) return;
          final tmp = File('${file.path}.new');
          await tmp.writeAsString(
            jsonEncode({
              'seed': seed,
              'nick': nickname,
              'host': lastHost,
              'items': archive,
            }),
            flush: true,
          );
          await tmp.rename(file.path);
        })
        .catchError((_) {
          notify('Failed to save locally — check free storage');
        });
  }

  Future<void> clear() async {
    archive.clear();
    _chars = 0;
    unread.clear();
    notifyListeners();
    await save();
  }

  Future<void> enter({
    required bool host,
    required String nick,
    String addr = '',
    String pin = '',
    bool loopback = false,
    int port = lotusPort,
  }) async {
    final clean = userName(nick);
    late final ChatLink conn;
    conn = ChatLink(
      hosting: host,
      name: clean,
      addr: addr.trim(),
      code: host ? newPin() : pin.trim(),
      port: port,
      changed: () {
        if (session != conn) return;
        names.addAll(conn.members);
        notifyListeners();
      },
      incoming: (m) {
        if (session != conn) return;
        final key = m.thread(conn.id);
        if (m.from != conn.id && active != key) {
          unread[key] = (unread[key] ?? 0) + 1;
        }
        _store(Entry(m, conn.id, conn.room, label(key)));
        unawaited(save());
        notifyListeners();
      },
      notice: (s) {
        if (session == conn) notify(s);
      },
    );
    if (host && !loopback) {
      try {
        ips = await addresses();
      } catch (_) {
        ips = [];
      }
    }
    await conn.start(seed, loopback: loopback);
    session = conn;
    nickname = clean;
    if (!host) lastHost = conn.addr;
    for (final e in current) {
      if (e.key != lobby) names[e.key] = e.label;
    }
    names.addAll(conn.members);
    unawaited(save());
    notifyListeners();
  }

  Future<void> refresh() async {
    try {
      ips = await addresses();
    } catch (_) {
      ips = [];
    }
    notifyListeners();
  }

  void open(String key) {
    active = key;
    unread.remove(key);
    notifyListeners();
  }

  void leave() {
    final old = session;
    session = null;
    active = null;
    old?.close();
    names.clear();
    unread.clear();
    ips = [];
    notifyListeners();
  }

  @override
  void dispose() {
    session?.close();
    super.dispose();
  }
}
