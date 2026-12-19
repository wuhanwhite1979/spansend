part of 'social.dart';

const _block = 96 * 1024,
    _relayBlock = 12 * 1024,
    _relayWindow = 3,
    _window = 24,
    _maxWindow = 96;

class TransferMeter {
  int last = -1, at = 0;
  double rate = 0;
  void record(int bytes, int now) {
    final dt = now - at;
    if (last < 0 || dt < 0 || dt > 4500 || bytes < last) {
      rate = 0;
    } else if (dt < 180 || bytes == last) {
      return;
    } else {
      final sample = (bytes - last) * 1000 / dt;
      rate = rate == 0 ? sample : rate * .68 + sample * .32;
    }
    at = now;
    last = bytes;
  }

  String? text(int size, int now) {
    if (rate < 1 || last <= 0 || last >= size || now - at > 4500) return null;
    final sec = ((size - last) / rate).ceil().clamp(1, 99999999);
    final eta = sec >= 3600
        ? '${(sec / 3600).toStringAsFixed(1)}h'
        : sec >= 60
        ? '${(sec / 60).ceil()}m'
        : '${sec}s';
    final speed = rate >= 1048576
        ? '${(rate / 1048576).toStringAsFixed(1)} MB/s'
        : rate >= 1024
        ? '${(rate / 1024).toStringAsFixed(1)} KB/s'
        : '${rate.round()} B/s';
    return '$speed · ~$eta left';
  }
}

bool isAttachment(Obj p) => p['kind'] == 'file' || p['kind'] == 'video';
String transferKey(String author, String id) =>
    digest.sha256.convert(utf8.encode('$author:$id')).toString();
String fileSize(int size) {
  if (size < 1024) return '$size B';
  if (size < 1024 * 1024) return '${(size / 1024).toStringAsFixed(1)} KB';
  if (size >= 1 << 40) return '${(size / (1 << 40)).toStringAsFixed(2)} TB';
  if (size >= 1 << 30) return '${(size / (1 << 30)).toStringAsFixed(2)} GB';
  return '${(size / 1048576).toStringAsFixed(1)} MB';
}

bool validAttachment(Obj p) {
  final name = p['body'], len = p['size'], sha = p['sha'];
  return isAttachment(p) &&
      validPid(p['id']) &&
      name is String &&
      name.trim().isNotEmpty &&
      name.length <= 240 &&
      name != '.' &&
      name != '..' &&
      !RegExp(
        r'[/\\\x00-\x1F\x7F-\x9F\u202a-\u202e\u2066-\u2069]',
      ).hasMatch(name) &&
      len is int &&
      len >= (p['kind'] == 'video' ? 1 : 0) &&
      sha is String &&
      RegExp(r'^[0-9a-f]{64}$').hasMatch(sha);
}

Future<String> _hashFile(String path) async =>
    (await digest.sha256.bind(File(path).openRead()).first).toString();

class Transfers {
  Transfers(this.m);
  final Social m;
  final ready = <String>{};
  final partial = <String, int>{};
  final _uploads = <String, _Upload>{};
  final sent = <String, Map<String, ({int bytes, String state})>>{};
  final _rates = <String, TransferMeter>{};
  final progress = ValueNotifier<int>(0);
  void paint() {
    if (!m.dead) progress.value++;
  }

  String? speed(Obj p) {
    if (p['from'] != m.me) {
      final d = _active[key(p)];
      return d == null || d.checking || !m.net.reachable(d.author)
          ? null
          : d.meter.text(d.size, nowMs());
    }
    final peers = sent[p['id']];
    if (peers == null || peers.isEmpty) return null;
    final active = peers.entries.where((e) => e.value.state == '接收中');
    if (active.length != 1) return null;
    final entry = active.first;
    return _rates['${p["id"]}:${entry.key}']?.text(p['size'], nowMs());
  }

  String? detail(Obj p) {
    final total = p['size'] as int;
    if (p['from'] != m.me) {
      final d = _active[key(p)];
      if (d == null || d.checking) return null;
      return '${fileSize(d.offset)} / ${fileSize(total)}';
    }
    final peers = sent[p['id']];
    if (peers == null ||
        peers.length != 1 ||
        peers.values.first.state != '接收中') {
      return null;
    }
    return '${fileSize(peers.values.first.bytes)} / ${fileSize(total)}';
  }

  void offline(String peer) {
    _rates.removeWhere((k, _) => k.endsWith(':$peer'));
    for (final d in _active.values.where((v) => v.author == peer)) {
      d.resetSpeed();
    }
    for (final peers in sent.values) {
      final u = peers[peer];
      if (u != null && u.state != '已接收') {
        peers[peer] = (bytes: u.bytes, state: '等待重连');
      }
    }
    _uploads.removeWhere((_, u) => u.peer == peer);
  }

  void updateSent(String peer, Obj data) {
    final mid = data['id'], bytes = data['bytes'], state = data['state'];
    if (!validPid(mid) ||
        bytes is! int ||
        bytes < 0 ||
        !['接收中', '已暂停', '校验中', '校验失败'].contains(state)) {
      return;
    }
    final p = m.items
        .where((e) => e['id'] == mid && e['from'] == m.me && _allowed(e, peer))
        .firstOrNull;
    if (p == null || bytes > p['size']) return;
    if (state == '已暂停' || state == '校验失败') _uploads.remove('$mid:$peer');
    final k = '$mid:$peer';
    if (state == '接收中') {
      (_rates[k] ??= TransferMeter()).record(bytes, nowMs());
    } else {
      _rates.remove(k);
    }
    (sent[mid] ??= {})[peer] = (bytes: bytes, state: state as String);
    paint();
  }

  String? sending(Obj p) {
    final peers = sent[p['id']];
    if (peers == null || peers.isEmpty) return null;
    final done = peers.values.where((s) => s.state == '已接收').length;
    if (p['gid'] != '') return 'Receiving (${peers.length}) · Done ($done)';
    final s = peers.values.first;
    if (s.state == '已接收') return 'Received';
    const map = {'接收中': 'Receiving', '已暂停': 'Paused', '校验中': 'Verifying', '校验失败': 'Verify failed', '等待重连': 'Reconnecting'};
    return 'Peer ${map[s.state] ?? s.state} · ${(fraction(p) * 100).floor()}%';
  }

  double fraction(Obj p) {
    final peers = sent[p['id']];
    if (peers == null || peers.isEmpty || p['size'] == 0) return 0;
    return peers.values.fold<double>(0, (n, v) => n + v.bytes / p['size']) /
        peers.length;
  }

  final _active = <String, _Download>{};
  final _closing = <String, Future<void>>{};
  String key(Obj p) => transferKey(p['from'], p['id']);
  String get directory => '${m.file!.parent.path}/transfers';
  File local(String token, {bool part = false}) =>
      File('$directory/$token.${part ? "part" : "bin"}');
  bool busy(String id) =>
      _uploads.values.any((u) => u.peer == id) ||
      _active.values.any((d) => d.author == id);
  bool running(Obj p) => _active.containsKey(key(p));
  bool checking(Obj p) => _active[key(p)]?.checking == true;
  bool present(Obj p) => ready.contains(key(p));

  Future<void> load() async {
    if (m.file == null) return;
    final folder = await Directory(directory).create(recursive: true);
    final known = {for (final p in m.items.where(validAttachment)) key(p): p};
    await for (final entity in folder.list(followLinks: false)) {
      if (entity is! File) continue;
      final name = entity.uri.pathSegments.last;
      if (!RegExp(r'^[0-9a-f]{64}\.(bin(\.import)?|part)$').hasMatch(name)) {
        continue;
      }
      final token = name.split('.').first;
      final p = known[token];
      try {
        final len = await entity.length();
        if (p != null && name.endsWith('.bin') && p['size'] == len) {
          ready.add(token);
        } else if (p != null && name.endsWith('.part') && len <= p['size']) {
          partial[token] = len;
        } else {
          await entity.delete();
        }
      } on FileSystemException {
        continue;
      }
    }
  }

  void send(String chat, String id, Obj info) {
    final group = m.groups.containsKey(chat);
    if (!group && !m.friends.containsKey(chat)) {
      throw const FormatException(notFriends);
    }
    final p = <String, dynamic>{
      'id': id,
      'k': 'chat',
      'gid': group ? chat : '',
      'revision': group ? m.groups[chat]!['rev'] : 0,
      'kind': info['kind'],
      'body': info['name'],
      'sha': info['sha'],
      'size': info['size'],
      'at': nowMs(),
    };
    if (!validAttachment(p)) {
      throw const FormatException('Invalid file name, size, or integrity');
    }
    final recipients = group ? m.members(chat) : {chat};
    m.enqueue(recipients, p);
    ready.add(transferKey(m.me, id));
    m.storeItem({
      ...p,
      'from': m.me,
      'chat': chat,
      'name': m.nick,
      if (group) 'audience': recipients.toList(),
    });
    m.change();
  }

  Future<void> forward(String chat, Obj original) async {
    if (!isAttachment(original) || !present(original) || m.file == null) {
      throw const FormatException('Receive this file first before forwarding');
    }
    final src = local(key(original));
    if (!await src.exists()) {
      throw const FormatException('Local file is no longer available to forward');
    }
    final mid = secret();
    final dstToken = transferKey(m.me, mid);
    final dst = local(dstToken);
    await dst.parent.create(recursive: true);
    await src.copy(dst.path);
    try {
      send(chat, mid, {
        'kind': original['kind'],
        'name': original['body'],
        'size': original['size'],
        'sha': original['sha'],
      });
    } catch (_) {
      try {
        await dst.delete();
      } catch (_) {}
      rethrow;
    }
  }

  // Do not trust the peer's chat, filename, or path. Authorize each request
  // against our own message and its recipients, including current membership.
  bool _allowed(Obj p, String other) {
    if (m.dead ||
        !m.items.contains(p) ||
        !isAttachment(p) ||
        hiddenItem(p) ||
        p['failed'] == true) {
      return false;
    }
    if (p['gid'] == '') {
      return p['chat'] == other && m.friends.containsKey(other);
    }
    return m.groups[p['gid']]?['members'][other] != null &&
        (p['from'] != m.me ||
            (p['audience'] as List?)?.contains(other) == true);
  }

  Future<void> serve(String peer, Obj request) async {
    final mid = request['id'], start = request['offset'];
    if (!validPid(mid) || start is! int || start < 0 || m.file == null) return;
    final p = m.items
        .where((e) => e['from'] == m.me && e['id'] == mid && _allowed(e, peer))
        .firstOrNull;
    if (p == null || !present(p)) {
      await m.net.send(peer, {'t': 'fileMissing', 'id': mid});
      return;
    }
    final size = p['size'] as int;
    if (start >= size) return;
    final relayed = m.net.isRelayed(peer);
    final reqBlockSize =
        request['blockSize'] is int &&
            (request['blockSize'] as int) >= 4096 &&
            (request['blockSize'] as int) <= _block
        ? request['blockSize'] as int
        : _block;
    final blockSize = relayed
        ? reqBlockSize.clamp(4096, _relayBlock)
        : reqBlockSize;
    final binary = !relayed && request['v'] == 2 && blockSize == _block;
    final fast = binary && request['burst'] == 3 && m.net.testSend == null;
    final maxCount = relayed ? 4 : (fast ? _maxWindow : _window);
    final count = (request['v'] == 2 || relayed) && request['blocks'] is int
        ? (request['blocks'] as int).clamp(1, maxCount)
        : (relayed ? _relayWindow : 4);
    final limit = start + (size - start).clamp(0, count * blockSize);
    final id = '$mid:$peer';
    final existing = _uploads[id];
    final batch = fast && request['batch'] is int
        ? (request['batch'] as int).clamp(1, 3)
        : 1;
    final budget = fast && request['budget'] is int
        ? (request['budget'] as int).clamp(196608, 3145728)
        : 524288;
    if (existing != null &&
        start == existing.limit &&
        existing.fast == fast &&
        existing.blockSize == blockSize &&
        existing.relayed == relayed &&
        limit - existing.pos <= maxCount * blockSize) {
      existing
        ..limit = limit
        ..batch = batch
        ..budget = budget;
      return;
    }
    if (existing == null && _uploads.length >= 5) return;
    final job = _Upload(
      peer,
      start,
      limit,
      fast,
      batch,
      budget,
      blockSize,
      relayed,
    );
    _uploads[id] = job;
    RandomAccessFile? handle;
    bool live() =>
        _uploads[id] == job && _allowed(p, peer) && m.net.reachable(peer);
    // Read a single frame ahead. Reserve the header to avoid a second copy.
    Future<Uint8List> read(int pos) async {
      final n = (job.limit - pos).clamp(
        1,
        job.blockSize * (m.quiet || !fast ? 1 : job.batch),
      );
      final prefix = fast ? 29 : 0;
      final raw = Uint8List(prefix + n);
      var head = prefix;
      while (head < raw.length) {
        final got = await handle!.readInto(raw, head);
        if (got == 0) throw const FileSystemException('File changed during transfer');
        head += got;
      }
      return raw;
    }

    Future<Uint8List>? pending;
    try {
      handle = await local(key(p)).open();
      await handle.setPosition(start);
      while (live() && job.pos < job.limit) {
        final bytes = await (pending ?? read(job.pos));
        pending = null;
        if (!live()) return;
        final next = job.pos + bytes.length - (fast ? 29 : 0);
        if (next < job.limit) {
          pending = read(next);
          pending.ignore();
        }
        var retries = 0;
        while (live()) {
          final ok = fast
              ? await m.net.fastBlock(
                  peer,
                  mid,
                  job.pos,
                  bytes,
                  budget: job.budget,
                  inCall: m.quiet,
                )
              : await m.net.block(
                  peer,
                  mid,
                  job.pos,
                  bytes,
                  binary: binary,
                  blockSize: job.blockSize != _block ? job.blockSize : null,
                );
          if (ok) break;
          if (++retries > 160 || !live()) return;
          await Future<void>.delayed(
            Duration(milliseconds: retries.clamp(2, 24)),
          );
        }
        job.pos = next;
        if ((job.relayed || m.net.isRelayed(peer)) && m.net.testSignal == null) {
          await Future<void>.delayed(const Duration(milliseconds: 85));
        }
      }
    } catch (_) {
      if (live()) unawaited(m.net.send(peer, {'t': 'fileMissing', 'id': mid}));
    } finally {
      if (_uploads[id] == job) _uploads.remove(id);
      try {
        await pending;
      } catch (_) {}
      try {
        await handle?.close();
      } catch (_) {}
    }
  }

  void toggle(Obj p) {
    final token = key(p);
    if (_active.containsKey(token)) {
      pause(token);
      return;
    }
    if (m.file == null || present(p) || p['from'] == m.me) return;
    if (!_allowed(p, p['from'])) {
      m.hint('Conversation no longer available');
      return;
    }
    if (_active.length >= 2) {
      m.hint('Two transfers are already running — please wait');
      return;
    }
    final d = _Download(this, p, token);
    _active[token] = d;
    m.change(false);
    d.begin();
  }

  void receipt(String from, Obj frame) {
    if (!validPid(frame['id'])) return;
    final p = m.items
        .where(
          (p) =>
              p['from'] == m.me &&
              p['id'] == frame['id'] &&
              p['received'] != true &&
              _allowed(p, from) &&
              p['sha'] == frame['sha'],
        )
        .firstOrNull;
    if (p != null) {
      _rates.remove('${p["id"]}:$from');
      (sent[p['id']] ??= {})[from] = (bytes: p['size'] as int, state: '已接收');
      if (p['gid'] == '') p['received'] = true;
      m.change(p['gid'] == '');
    }
  }

  void receive(String from, Obj frame) {
    if (!validPid(frame['id'])) return;
    final d = _active[transferKey(from, frame['id'])];
    if (d == null || d.author != from) return;
    if (frame['t'] == 'fileMissing') {
      pause(d.token, 'File is no longer available on the sender device');
      return;
    }
    d.accept(frame);
  }

  void pause(String token, [String? hint]) {
    final d = _active.remove(token);
    if (d == null) return;
    d.alarm?.cancel();
    if (!ready.contains(token)) {
      d.report((hint?.contains('SHA-256') == true || hint?.contains('verify') == true || hint?.contains('校验失败') == true) ? '校验失败' : '已暂停');
    }
    final future = d.close();
    _closing[token] = future;
    future.whenComplete(() {
      if (_closing[token] == future) _closing.remove(token);
    });
    if (hint != null && !m.dead) m.hint(hint);
    m.change(false);
  }

  void recheck() {
    for (final d in _active.values.toList()) {
      if (!_allowed(d.p, d.author)) pause(d.token);
    }
  }

  void connected(String id) {
    for (final d in _active.values.toList()) {
      if (d.author == id && d.alarm != null && !d.checking) d.request();
    }
  }

  void dispose() {
    _rates.clear();
    progress.dispose();
    _uploads.clear();
    for (final t in _active.keys.toList()) {
      pause(t);
    }
  }

  void remove(Obj p) {
    if (!isAttachment(p)) return;
    if (p['from'] == m.me) {
      sent.remove(p['id']);
      _rates.removeWhere((k, _) => k.startsWith('${p["id"]}:'));
    }
    if (p['from'] == m.me) m.queue.removeWhere((e) => e['p']['id'] == p['id']);
    discard(key(p));
  }

  Future<void> discard(String token) async {
    pause(token);
    ready.remove(token);
    partial.remove(token);
    if (m.file == null) return;
    await _closing[token];
    for (final part in [true, false]) {
      try {
        await local(token, part: part).delete();
      } on FileSystemException {
        continue;
      }
    }
  }
}

class _Upload {
  final String peer;
  final bool fast;
  final int blockSize;
  final bool relayed;
  int pos, limit, batch, budget;
  _Upload(
    this.peer,
    this.pos,
    this.limit,
    this.fast,
    this.batch,
    this.budget,
    this.blockSize,
    this.relayed,
  );
}

class _Download {
  final Transfers owner;
  final Obj p;
  final String token;
  _Download(this.owner, this.p, this.token);
  String get author => p['from'];
  int get size => p['size'];
  File get tmp => owner.local(token, part: true);
  Social get m => owner.m;
  Timer? alarm;
  Future<void> writes = Future.value();
  int offset = 0,
      next = 0,
      until = 0,
      reqBlock = _block,
      lastPaint = 0,
      lastSpace = 0;
  bool checking = false;
  bool get current => owner._active[token] == this && owner._allowed(p, author);
  Future<void> space() async {
    final free = await native.invokeMethod<int>('storage');
    if (free != null && free < size - offset) {
      throw const FormatException('Low device storage — transfer paused');
    }
    lastSpace = offset;
  }

  void error(Object e) {
    if (owner._active[token] == this) {
      owner.pause(token, e is FormatException ? e.message : 'Transfer paused — check device storage');
    }
  }

  Future<void> begin() async {
    try {
      await owner._closing[token];
      if (!current) return;
      offset = await tmp.exists() ? await tmp.length() : 0;
      if (offset > size) {
        await tmp.delete();
        offset = 0;
      }
      await space();
      if (!current) return;
      owner.partial[token] = offset;
      if (size == offset) {
        writes = verify().catchError(error);
        return;
      }
      request();
    } catch (e) {
      error(e);
    }
  }

  bool legacy = false, accelerated = false;
  var meter = TransferMeter();
  final Map<int, Uint8List> pending = {};
  void resetSpeed() {
    meter = TransferMeter();
    accelerated = false;
    pending.clear();
    lastPaint = 0;
  }

  // Expand only after a merged frame proves v3 support.
  int get window {
    if (m.net.isRelayed(author)) return _relayWindow;
    if (legacy) return 4;
    if (!accelerated) return _window;
    if (m.quiet) return 8;
    if (meter.rate == 0) return _window;
    return ((meter.rate * .42 / _block).ceil()).clamp(12, _maxWindow);
  }

  RandomAccessFile? file;
  Future<void> close() async {
    await writes;
    try {
      await file?.close();
    } catch (_) {}
    file = null;
  }

  void report(String state) {
    if (m.dead || !m.net.reachable(author)) return;
    m.net.send(author, {
      't': 'fileProgress',
      'id': p['id'],
      'bytes': offset,
      'state': state,
    });
  }

  void request({bool extend = false}) {
    if (!current || checking) return;
    alarm?.cancel();
    alarm = Timer(const Duration(seconds: 5), () => request());
    if (!extend && next > offset) return;
    if (!m.net.reachable(author)) {
      m.net.warm(author);
      return;
    }
    final relayed = m.net.isRelayed(author);
    final step = relayed ? _relayBlock : _block;
    if (extend && step != reqBlock) return;
    final start = extend ? until : offset;
    if (!extend) {
      reqBlock = step;
      pending.clear();
      next = offset;
      if (meter.last < 0) meter.record(offset, nowMs());
      report('接收中');
    }
    final slots = window;
    final count = extend ? slots - ((until - offset) ~/ step) : slots;
    if (count <= 0 || start >= size) return;
    until = start + (size - start).clamp(0, step * count);
    final bps = meter.rate;
    final batch = m.quiet
        ? 1
        : bps == 0 || bps >= 4194304
        ? 3
        : bps >= 1048576
        ? 2
        : 1;
    m.net.send(author, {
      't': 'filePull',
      'id': p['id'],
      'offset': start,
      'blocks': count,
      'v': 2,
      if (relayed) 'blockSize': step,
      if (!relayed && !legacy) ...{
        'burst': 3,
        'batch': batch,
        'budget': bps <= 0
            ? 524288
            : (bps * .12).round().clamp(196608, 3145728),
      },
    });
  }

  void accept(Obj frame) {
    final at = frame['offset'];
    final step = reqBlock;
    if (!current ||
        checking ||
        at is! int ||
        at < next ||
        at >= until ||
        (at - next) % step != 0) {
      return;
    }
    final data = frame['data'];
    if (data is String && frame['v'] != 2 && !legacy && step == _block) {
      legacy = true;
      until = offset + (size - offset).clamp(0, 4 * _block);
    }
    if (data is! Uint8List &&
        (data is! String || data.length > step * 4 ~/ 3 + 4)) {
      return;
    }
    final bytes = data is Uint8List ? data : base64Decode(data);
    final end = at + bytes.length;
    if (bytes.isEmpty ||
        bytes.length > (data is Uint8List ? 3 : 1) * step ||
        end > until ||
        end > size ||
        end < size && bytes.length % step != 0) {
      return;
    }
    if (bytes.length > step) accelerated = true;
    // The file stream may overtake the first data frames. Only buffer
    // non-overlapping ranges within the explicitly granted window.
    if (pending.isNotEmpty &&
        pending.entries.any(
          (e) => at < e.key + e.value.length && end > e.key,
        )) {
      return;
    }
    if (at != next) {
      pending[at] = bytes;
      return;
    }
    reserve(bytes);
    while (pending.containsKey(next)) {
      reserve(pending.remove(next)!);
    }
  }

  void reserve(Uint8List bytes) {
    next += bytes.length;
    // Reserve the offset synchronously, serialize actual writes. At most
    // a bounded window of blocks can be queued, even on a very slow filesystem.
    writes = writes
        .then<void>((_) async {
          if (!current) return;
          if (offset - lastSpace >= 8388608) await space();
          if (!current) return;
          file ??= await tmp.open(mode: FileMode.append);
          await file!.writeFrom(bytes);
          if (!current) return;
          offset += bytes.length;
          owner.partial[token] = offset;
          if (offset == size) {
            await verify();
            return;
          }
          if (nowMs() - lastPaint >= 350) {
            lastPaint = nowMs();
            meter.record(offset, lastPaint);
            report('接收中');
            owner.paint();
          }
          final step = reqBlock;
          if (offset == until) {
            request();
          } else if (!legacy &&
              !m.net.isRelayed(author) &&
              until < size &&
              until - offset <= (window ~/ 2) * step) {
            request(extend: true);
          }
        })
        .catchError(error);
  }

  Future<void> verify() async {
    checking = true;
    alarm?.cancel();
    m.change(false);
    report('校验中');
    await file?.close();
    file = null;
    if (size == 0) await tmp.create();
    String? nativeHash;
    if (Platform.isAndroid && size >= 1048576) {
      try {
        nativeHash = await rtc.invokeMethod<String>('verifyTransfer', {
          'key': token,
        });
      } catch (_) {}
    }
    final hash = nativeHash ?? await compute(_hashFile, tmp.path);
    if (!current) return;
    if (hash != p['sha']) {
      await tmp.delete();
      owner.partial.remove(token);
      throw const FormatException('SHA-256 verification failed — tap to retry');
    }
    await tmp.rename(owner.local(token).path);
    if (!current) return;
    {
      unawaited(
        m.net.send(author, {'t': 'fileReceived', 'id': p['id'], 'sha': hash}),
      );
    }
    owner.ready.add(token);
    owner.partial.remove(token);
    owner.pause(token);
  }
}
