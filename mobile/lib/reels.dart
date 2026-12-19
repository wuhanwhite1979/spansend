part of 'social.dart';

const chunkSize = 180 * 1024;
bool validPid(dynamic pid) =>
    pid is String && RegExp(r'^[a-zA-Z0-9_-]{20}$').hasMatch(pid);
bool goodVideo(dynamic v) =>
    v is Obj &&
    v['duration'] is int &&
    v['duration'] > 0 &&
    v['duration'] <= 60000 &&
    v['length'] is int &&
    v['length'] > 0 &&
    v['length'] <= 32 * 1024 * 1024 &&
    v['sha'] is String &&
    RegExp(r'^[a-f0-9]{64}$').hasMatch(v['sha']);
String clipKey(String id, String pid) {
  if (!validId(id) || !validPid(pid)) throw const FormatException('Invalid video');
  return '$id.$pid';
}

String videoTime(int ms) {
  final s = (ms / 1000).ceil();
  return '${s ~/ 60}:${(s % 60).toString().padLeft(2, '0')}';
}

extension Videos on Social {
  File clipFile(String key, {bool part = false}) =>
      File('${file!.parent.path}/reels/$key.${part ? 'part' : 'mp4'}');
  Future<void> prepareVideos() async {
    if (file == null) return;
    final dir = Directory('${file!.parent.path}/reels');
    await dir.create(recursive: true);
    final keep = <String>{};
    for (final p in posts.where((p) => p['video'] != null)) {
      final key = clipKey(p['author'], p['pid']);
      keep.add(key);
      final dst = clipFile(key);
      if (await dst.exists() && await dst.length() == p['video']['length']) {
        complete.add(key);
      }
    }
    await for (final item in dir.list(followLinks: false)) {
      if (item is! File) continue;
      final match = RegExp(
        r'^([\w-]{43}\.[\w-]{20})\.(mp4|part|mp4\.picking)$',
      ).firstMatch(item.uri.pathSegments.last);
      if (match != null && !keep.contains(match.group(1))) {
        try {
          await item.delete();
        } catch (_) {}
      }
    }
  }

  Future<void> discardVideo(Obj p) async {
    if (p['video'] == null || file == null) return;
    final key = clipKey(p['author'], p['pid']);
    complete.remove(key);
    progress.remove(key);
    videoPending.remove(key);
    for (final part in [false, true]) {
      final f = clipFile(key, part: part);
      try {
        if (await f.exists()) await f.delete();
      } catch (_) {}
    }
  }

  void syncVideos() {
    if (file == null || dead) return;
    final senders = <String>{};
    for (final p in posts) {
      final id = p['author'] as String;
      if (id == me ||
          hiddenItem(p) ||
          p['video'] == null ||
          !net.live.contains(id) ||
          !friends.containsKey(id)) {
        continue;
      }
      final key = clipKey(id, p['pid']);
      if (complete.contains(key) || !senders.add(id)) continue;
      if (nowMs() - (videoPending[key] ?? 0) > 12000 &&
          !writing.contains(key)) {
        pull(p);
      }
    }
  }

  Future<void> pull(Obj p) async {
    final id = p['author'] as String;
    final key = clipKey(id, p['pid']);
    if (file == null ||
        dead ||
        complete.contains(key) ||
        hiddenItem(p) ||
        !posts.contains(p) ||
        !net.live.contains(id)) {
      return;
    }
    videoPending[key] = nowMs();
    try {
      final tmp = clipFile(key, part: true);
      int offset = await tmp.exists() ? await tmp.length() : 0;
      if (offset >= p['video']['length']) {
        await tmp.delete();
        offset = 0;
      }
      progress[key] = offset / (p['video']['length'] as int);
      final ok = await net.send(id, {
        't': 'pull',
        'pid': p['pid'],
        'at': offset,
      });
      if (!ok) videoPending.remove(key);
    } catch (_) {
      videoPending.remove(key);
    }
  }

  Future<void> servePart(String id, Obj e) async {
    try {
      final pid = e['pid'], start = e['at'];
      if (!validPid(pid) || start is! int || start < 0 || file == null) return;
      final p = posts
          .where(
            (p) => p['pid'] == pid && p['author'] == me && p['video'] != null,
          )
          .firstOrNull;
      if (p == null ||
          hiddenItem(p) ||
          !p['audience'].contains(id) ||
          start >= p['video']['length']) {
        return;
      }
      final f = await clipFile(clipKey(me, pid)).open();
      try {
        await f.setPosition(start);
        final bytes = await f.read(chunkSize);
        if (bytes.isNotEmpty && posts.contains(p) && friends.containsKey(id)) {
          await net.send(id, {
            't': 'segment',
            'pid': pid,
            'at': start,
            'body': base64Encode(bytes),
          });
        }
      } finally {
        await f.close();
      }
    } catch (_) {}
  }

  Future<void> storePart(String id, Obj e) async {
    final pid = e['pid'];
    if (!validPid(pid) || file == null || !validId(id)) return;
    final key = clipKey(id, pid);
    if (complete.contains(key) ||
        !videoPending.containsKey(key) ||
        !writing.add(key)) {
      return;
    }
    Obj? next;
    try {
      final p = posts
          .where(
            (p) => p['pid'] == pid && p['author'] == id && p['video'] != null,
          )
          .firstOrNull;
      if (p == null) return;
      final temp = clipFile(key, part: true);
      final n = await temp.exists() ? await temp.length() : 0;
      if (e['at'] != n) return;
      final raw = base64Decode(e['body']);
      final total = p['video']['length'] as int;
      if (raw.isEmpty || raw.length > chunkSize || n + raw.length > total) {
        return;
      }
      await temp.writeAsBytes(raw, mode: FileMode.append);
      if (!posts.contains(p)) {
        await temp.delete();
        return;
      }
      final size = n + raw.length;
      progress[key] = size / total;
      if (size < total) {
        next = p;
      } else {
        final sha = (await digest.sha256.bind(temp.openRead()).first)
            .toString();
        if (sha != p['video']['sha'] || !posts.contains(p)) {
          await temp.delete();
          progress.remove(key);
          return;
        }
        await temp.rename(clipFile(key).path);
        complete.add(key);
        progress.remove(key);
        videoPending.remove(key);
      }
      change(false);
    } catch (_) {
      videoPending.remove(key);
    } finally {
      writing.remove(key);
    }
    if (next != null) {
      unawaited(pull(next));
    } else {
      syncVideos();
    }
  }

  Future<void> watch(String key) async {
    try {
      await native.invokeMethod('watch', {'clip': key});
    } catch (_) {
      hint('Video temporarily unavailable');
    }
  }
}
