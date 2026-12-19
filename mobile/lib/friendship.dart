part of 'social.dart';

const notFriends = 'Not paired with this contact yet. Send a pairing request first.';

extension Friendship on Social {
  void setRemark(String id, String text) {
    if (!friends.containsKey(id)) throw const FormatException(notFriends);
    final value = text.trim();
    if (value.isEmpty) {
      remarks.remove(id);
    } else {
      remarks[id] = clipName(value);
    }
    change();
  }

  bool knownPeer(String id) =>
      friends.containsKey(id) || former.containsKey(id);
  bool rosterAllowed(String id, dynamic gid) =>
      friends.containsKey(id) || (gid is String && groups[gid]?['owner'] == id);
  List<String> commonGroups(String id) =>
      groups.keys.where((g) => groups[g]!['members'][id] != null).toList();

  // Delete is a reliable control exchange, independent of data-channel
  // eligibility. Stay able to receive a future request; deleting is not a ban.
  void removeFriend(String id) {
    if (!friends.containsKey(id)) return;
    pendingCuts[id] = secret();
    _forget(id);
    _sendCut(id);
    if (!allowed(id)) net.drop(id);
  }

  void _forget(String id) {
    net.forgetPeer(id);
    final name = friends.remove(id);
    if (name == null) return;
    if (caller == id) endCall();
    transfers.recheck();
    former[id] = name;
    remarks.remove(id);
    removed.remove(id);
    asked.remove(id);
    requests.remove(id);
    _outRequests.remove(id);
    _inRequests.remove(id);
    pins.remove(id);
    unread.remove(id);
    alerts.clear('chat:$id');
    final canceled = <String>{};
    for (final q in queue) {
      final p = q['p'] as Obj;
      final gid = p['gid'];
      if (gid is String && gid.isNotEmpty && groups.containsKey(gid)) continue;
      if (q['to'].remove(id) == true) canceled.add(p['id']);
    }
    queue.removeWhere((q) => q['to'].isEmpty);
    for (final p in items) {
      if (p['chat'] == id && p['from'] == me && canceled.contains(p['id'])) {
        p['failed'] = true;
      }
    }
    for (final p in posts.where((p) => p['author'] == id)) {
      discardVideo(p);
    }
    posts.removeWhere((p) => p['author'] == id);
    for (final p in posts) {
      p['audience']?.remove(id);
    }
    change();
  }

  void _relationPacket(String id, Obj packet) {
    net.signal(id, packet);
    if (net.reachable(id)) net.send(id, packet);
  }

  void _sendCut(String id) {
    final token = pendingCuts[id];
    if (token != null) _relationPacket(id, {'t': 'unlink', 'token': token});
  }

  void _retryCuts() {
    final keys = pendingCuts.keys.toList();
    if (keys.isEmpty) return;
    final count = keys.length.clamp(0, 10);
    for (int i = 0; i < count; i++) {
      _sendCut(keys[(_cutOffset + i) % keys.length]);
    }
    _cutOffset = (_cutOffset + count) % keys.length;
  }

  void _relationEvent(String id, Obj e) {
    final token = e['token'];
    if (!validPid(token)) return;
    if (e['t'] == 'unlinkOk') {
      if (pendingCuts[id] != token) return;
      pendingCuts.remove(id);
      change();
      if (asked.contains(id)) request(id);
      return;
    }
    if (e['t'] != 'unlink' || !knownPeer(id) && !asked.contains(id)) return;
    // A retried delete must never undo a later accepted friendship.
    final key = '$id:$token';
    if (_cutsSeen.add(key)) {
      if (_cutsSeen.length > 2048) _cutsSeen.remove(_cutsSeen.first);
      if (friends.containsKey(id)) {
        _forget(id);
      } else if (!former.containsKey(id) && asked.remove(id)) {
        _outRequests.remove(id);
        former[id] = numbers[id] ?? 'Former Peer';
      }
      change();
    }
    _relationPacket(id, {'t': 'unlinkOk', 'token': token});
    if (!allowed(id)) net.drop(id);
  }

  void _acceptFriend(String id, String n) {
    friends[id] = n;
    former.remove(id);
    removed.remove(id);
    pendingCuts.remove(id);
    _outRequests.remove(id);
    _inRequests.remove(id);
    change();
  }
}
