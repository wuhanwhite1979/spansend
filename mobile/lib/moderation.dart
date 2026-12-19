part of 'social.dart';

// A body is user-visible text for these three types only. In particular, do
// not run pattern matching over photo/audio base64 or individual file blocks.
bool _blockedChat(Obj event) {
  final limit = switch (event['kind']) {
    'text' => 3000,
    'file' || 'video' => 240,
    _ => 0,
  };
  if (limit == 0) return false;
  final body = event['body'];
  return body is! String || body.length > limit || ContentPolicy.blocked(body);
}

bool hiddenItem(Obj p) => p['_hidden'] == true && p['kind'] != 'gone';

bool _unsafeLabel(dynamic name) =>
    name is! String || name.length > 72 || ContentPolicy.blocked(name);

bool _unsafeComment(Obj c) {
  final text = c['text'];
  return _unsafeLabel(c['name']) ||
      text is! String ||
      text.length > 180 ||
      ContentPolicy.blocked(text);
}

extension _RestorePolicy on Social {
  // Prior versions may already have enqueued content. Screen it BEFORE
  // connecting. Do not delete local chat history or its attachment files.
  void _screenRestoredData(bool migrate) {
    String labelFor(String value) => _unsafeLabel(value) ? 'SpanSend User' : value;
    void names(Map values) {
      for (final key in values.keys) {
        values[key] = labelFor(values[key]);
      }
    }

    void cleanGroup(Obj g) {
      if (_unsafeLabel(g['name'])) g['name'] = 'Group';
      names(g['members']);
    }

    if (migrate) {
      nick = labelFor(nick);
      for (final map in [friends, requests, former, remarks]) {
        names(map);
      }
      groups.values.forEach(cleanGroup);
      for (final p in items.followedBy(favorites)) {
        if (_unsafeLabel(p['name'])) p['name'] = 'SpanSend User';
        if (_blockedChat(p)) p['_hidden'] = true;
      }
      for (final p in posts) {
        if (ContentPolicy.blocked(p['text'])) p['_hidden'] = true;
        if (_unsafeLabel(p['name'])) p['name'] = 'SpanSend User';
        names(p['likes']);
        for (final c in rows(p['comments'])) {
          if (_unsafeComment(c)) c['_hidden'] = true;
        }
      }
    }
    // Always re-check unsent legacy packets, including a post's extra
    // photos. Do not allow an older pending comment to be republished.
    final suppressed = {
      for (final p in posts)
        if (hiddenItem(p) && p['author'] == me) p['pid'],
    };
    for (final q in queue) {
      final e = q['p'] as Obj;
      if (e['k'] == 'post' && ContentPolicy.blocked(e['text'])) {
        suppressed.add(e['pid']);
      }
    }
    queue.removeWhere((q) {
      final e = q['p'] as Obj;
      switch (e['k']) {
        case 'chat':
          return _blockedChat(e);
        case 'group':
          if (migrate) cleanGroup(e);
        case 'post':
        case 'postPhoto':
          return suppressed.contains(e['pid']);
        case 'reaction':
          return e['comment'] != null && ContentPolicy.blocked(e['comment']);
        case 'feedback':
          return suppressed.contains(e['pid']) ||
              rows(e['comments']).any(_unsafeComment) ||
              (e['likes'] as Map).values.any(_unsafeLabel);
      }
      return false;
    });
    held.removeWhere((p) => _blockedChat(p['event']));
  }
}
