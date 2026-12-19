part of 'social.dart';

// One logical group update is delivered independently to every member.
// Paging keeps each data-channel message small. Only the last page commits
// the roster, so a reconnect can safely restart from the first page.
const _pageRows = 192;

// WebRTC's data channel is ordered. A successful platform write can be
// followed by more writes while delivery receipts are travelling back.
class _Outbox {
  final due = <String, int>{};
  Timer? alarm;
  bool writing = false;
  int retryAfter = 0;
  int failures = 0;
  int? silentSince;
}

class _Partial {
  final String token;
  final Map<String, String> names = {};
  int next = 0;
  int updated = nowMs();
  _Partial(this.token);
}

extension Delivery on Social {
  bool wants(String id) =>
      active == id ||
      caller == id ||
      transfers.busy(id) ||
      queue.any((q) => q['to'].contains(id));
  void scheduleContacts({bool refresh = false}) {
    if (dead || net.enabled && !registered) return;
    if (refresh) {
      for (final id in net.sessions.keys.toList()) {
        if (!allowed(id)) {
          net.drop(id);
          continue;
        }
        if (net.live.contains(id)) {
          net.check(id);
          flush(id);
        } else if (nowMs() - (net.created[id] ?? 0) > 26500) {
          net.drop(id, keepRelay: true);
        }
      }
      for (final id in net.relayed.toList()) {
        if (!allowed(id)) {
          net.drop(id);
          continue;
        }
        net.check(id);
        flush(id);
      }
      _partials.removeWhere((_, v) => nowMs() - v.updated > 60000);
      if (active != null && friends.containsKey(active)) {
        net.check(active!, urgent: true);
      }
    }
    if (!net.online && net.testSignal == null) return;
    final pending = <String>{};
    for (final q in queue) {
      for (final x in (q['to'] as List).cast<String>()) {
        if (!net.reachable(x) && allowed(x)) {
          pending.add(x);
        }
      }
    }
    final jobs = pending.toList();
    final n = jobs.length < 6 ? jobs.length : 6;
    for (int i = 0; i < n; i++) {
      final id = jobs[(_offset + i) % jobs.length];
      net.check(id, urgent: true);
    }
    if (n > 0) _offset = (_offset + n) % jobs.length;
    if (refresh && net.sessions.length < Direct.slots && n < 6) {
      final others = friends.keys
          .where(
            (id) =>
                !net.sessions.containsKey(id) &&
                !net.reachable(id) &&
                !pending.contains(id),
          )
          .toList();
      final count = others.length < 10 ? others.length : 10;
      for (int i = 0; i < count; i++) {
        net.check(others[(_discover + i) % others.length]);
      }
      if (count > 0) _discover = (_discover + count) % others.length;
    }
  }

  bool queueTooLarge(Obj next) {
    int sizeOf(Obj packet) {
      // Chat bodies are immutable once enqueued. Do not re-encode the same
      // photo or voice note for every keystroke sent while waiting for a peer.
      if (packet['k'] == 'chat') {
        return _sizes[packet] ??= jsonEncode(packet).length;
      }
      return jsonEncode(packet).length;
    }

    int total = sizeOf(next) + 2;
    for (final q in queue) {
      if (q['p']['k'] == 'group') continue;
      total += sizeOf(q['p']) + 1;
      if (total > 9000000) return true;
    }
    return total > 9000000;
  }

  // Never let a paged membership update or a failed native write be
  // overtaken. Retry individual missing receipts using the same message id.
  Future<void> _pumpOutbox(String id, _Outbox window) async {
    if (window.writing) return;
    window.writing = true;
    window.alarm?.cancel();
    bool valid() => !dead && net.reachable(id) && _windows[id] == window;
    try {
      while (valid()) {
        final now = nowMs();
        if (window.retryAfter > now) break;
        final relayed = net.isRelayed(id);
        final waiting = <Obj>[
          for (final q in queue)
            if (q['to'].contains(id)) q['p'],
        ];
        final ids = {for (final p in waiting) p['id'] as String};
        window.due.removeWhere((key, _) => !ids.contains(key));
        Obj? next;
        for (final p in waiting) {
          final due = window.due[p['id']];
          final paged =
              p['k'] == 'group' && (p['members'] as Map).length > _pageRows;
          if (due == null && window.due.length >= (relayed ? 4 : 8)) break;
          if (due == null || due <= now) {
            next = p;
            break;
          }
          if (paged) break;
        }
        if (next == null) break;
        final mid = next['id'] as String;
        final light = next['k'] == 'chat' && next['kind'] == 'text';
        window.silentSince ??= now;
        final activity = net.touched[id] ?? 0;
        final silentLimit = relayed ? 22000 : 9500;
        if (net.enabled &&
            now - window.silentSince! > silentLimit &&
            now - activity > silentLimit &&
            (window.failures >= 4 || light && window.due.containsKey(mid))) {
          net.drop(id);
          net.check(id, urgent: true);
          return;
        }
        window.due[mid] =
            now + (light ? (relayed ? 3500 : 2400) : (relayed ? 16000 : 10000));
        bool ok;
        try {
          ok = await transmit(id, next);
        } catch (_) {
          ok = false;
        }
        if (!valid()) return;
        if (!ok && window.due.remove(mid) != null) {
          window.failures++;
          window.retryAfter = nowMs() + (window.failures < 4 ? 180 : 850);
          break;
        }
        window.failures = 0;
      }
    } finally {
      window.writing = false;
      if (valid()) {
        final now = nowMs();
        if (window.due.isEmpty && window.retryAfter <= now) {
          _windows.remove(id);
        } else {
          final wake = window.retryAfter > now
              ? window.retryAfter
              : window.due.values.reduce((a, b) => a < b ? a : b);
          window.alarm = Timer(
            Duration(milliseconds: (wake - now).clamp(25, 10000)),
            () => flush(id),
          );
        }
      }
    }
  }

  Future<bool> transmit(String key, Obj e, [int page = 0]) async {
    if (e['k'] != 'group' || (e['members'] as Map).length <= _pageRows) {
      return net.send(key, {'t': 'event', 'p': e});
    }
    final roster = e['members'] as Map;
    final token = e['id'] as String;
    final entries = _rosters.putIfAbsent(
      token,
      () => Map<String, String>.from(roster).entries.toList(growable: false),
    );
    if (page < 0 || page * _pageRows >= entries.length) return false;
    final slice = entries.skip(page * _pageRows).take(_pageRows);
    final window = _windows[key];
    if (window != null && window.due.containsKey(token)) {
      window.due[token] = nowMs() + 10000;
    }
    return net.send(key, {
      't': 'roster',
      'n': page,
      'end': (page + 1) * _pageRows >= entries.length,
      'p': {...e, 'members': Map<String, String>.fromEntries(slice)},
    });
  }

  void nextRoster(String from, Obj packet) {
    final q = queue
        .where(
          (q) =>
              q['p']['id'] == packet['id'] &&
              q['p']['k'] == 'group' &&
              q['to'].contains(from),
        )
        .firstOrNull;
    if (q == null || packet['n'] is! int || packet['n'] < 1) return;
    transmit(from, q['p'], packet['n']);
  }

  void takeRoster(String from, Obj frame) {
    final e = frame['p'] as Obj;
    if (!rosterAllowed(from, e['gid'])) return;
    final mid = e['id'] as String;
    if (!validPid(mid) ||
        e['owner'] != from ||
        e['k'] != 'group' ||
        !(e['gid'] as String).startsWith('g:$from:')) {
      return;
    }
    if (seen.contains('$from:$mid')) {
      net.send(from, {'t': 'ack', 'id': mid});
      return;
    }
    final n = frame['n'] as int;
    final part = Map<String, String>.from(e['members']);
    if (part.isEmpty ||
        part.length > _pageRows ||
        part.values.any((s) => s.length > 72)) {
      return;
    }
    if (n == 0) _partials[from] = _Partial(mid);
    final buf = _partials[from];
    if (buf == null || buf.token != mid || n != buf.next) return;
    for (final k in part.keys) {
      if (!validId(k) || buf.names.containsKey(k)) {
        _partials.remove(from);
        return;
      }
    }
    buf.names.addAll(part);
    buf.next++;
    buf.updated = nowMs();
    if (frame['end'] == true) {
      _partials.remove(from);
      receive(from, {
        't': 'event',
        'p': <String, dynamic>{...e, 'members': buf.names},
      });
    } else {
      scheduleMicrotask(
        () => net.send(from, {'t': 'moreRoster', 'id': mid, 'n': buf.next}),
      );
    }
  }

  // Never resend an original text that was revoked while still queued.
  void _cancelPendingOriginal(String id, String mid) {
    queue.removeWhere(
      (q) =>
          q['p']['id'] == mid &&
          q['p']['k'] == 'chat' &&
          (q['p']['gid'] ?? '') == '' &&
          q['to'].length == 1 &&
          q['to'].contains(id),
    );
    _windows[id]?.due.remove(mid);
  }
}
