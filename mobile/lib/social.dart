import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';
import 'direct.dart';
import 'content_policy.dart';
import 'account_store.dart';
import 'alerts.dart';
import 'lan.dart';
import 'signal.dart';
import 'package:crypto/crypto.dart' as digest;
import 'model.dart' show native;
part 'reels.dart';
part 'handoff.dart';
part 'transfers.dart';
part 'delivery.dart';
part 'friendship.dart';
part 'moderation.dart';

bool validNumber(String n) => RegExp(r'^[a-zA-Z0-9]{1,11}$').hasMatch(n);
const genderChoices = ['Male', 'Female', 'Prefer not to say'];

Obj decodeBridgeConfig(String raw) {
  final trimmed = raw.trim();
  if (!trimmed.startsWith('MC-CFG:')) {
    throw const FormatException('Invalid config token (must start with MC-CFG:)');
  }
  final body = trimmed.substring(7).trim();
  final pad = (4 - (body.length % 4)) % 4;
  final jsonStr = utf8.decode(base64Url.decode('$body${'=' * pad}'));
  final parsed = jsonDecode(jsonStr);
  if (parsed is! Map) throw const FormatException('Invalid config payload');
  return Obj.from(parsed);
}

String encodeBridgeConfig({
  String mqtt = '',
  String mqttUser = '',
  String mqttPass = '',
  String turn = '',
  String turnUser = '',
  String turnPass = '',
}) {
  final map = <String, String>{
    if (mqtt.trim().isNotEmpty) 'mqtt': mqtt.trim(),
    if (mqttUser.trim().isNotEmpty) 'mqttUser': mqttUser.trim(),
    if (mqttPass.isNotEmpty) 'mqttPass': mqttPass,
    if (turn.trim().isNotEmpty) 'turn': turn.trim(),
    if (turnUser.trim().isNotEmpty) 'turnUser': turnUser.trim(),
    if (turnPass.isNotEmpty) 'turnPass': turnPass,
  };
  return 'MC-CFG:${b64(utf8.encode(jsonEncode(map)))}';
}

(String, String) decodeCard(String s) {
  final pieces = s.split(':');
  if (pieces.length != 3 ||
      pieces.first != 'LX3' ||
      !validNumber(pieces[1]) ||
      !validId(pieces[2])) {
    throw const FormatException('Please scan a valid SpanSend QR code');
  }
  return (pieces[1], pieces[2]);
}

List<Obj> rows(dynamic v) => List<Obj>.from(v ?? []);
String clipName(String n) => userName(n);
bool picture(String x) =>
    x.isEmpty ||
    (x.length <= 262144 &&
        x.startsWith('/9j/') &&
        base64Decode(x).length <= 196608);
String summary(Obj p) => hiddenItem(p)
    ? ContentPolicy.hidden
    : switch (p['kind']) {
        'image' => '[Image]',
        'video' => '[Video]',
        'file' => '[File] ${p["body"]}',
        'audio' => '[Voice]',
        'gone' => 'Message recalled',
        _ => p['body'] ?? '',
      };

class Social extends ChangeNotifier {
  final void Function(String) hint;
  final Alerts alerts;
  late final transfers = Transfers(this);
  final AccountStore _accountStore;
  late final MapEntry<String, String> _storedIdentity;
  Social(this.hint, {Alerts? alerts, AccountStore? accountStore})
    : alerts = alerts ?? Alerts(),
      _accountStore = accountStore ?? AccountStore.platform();
  bool visible = true;
  bool get quiet => recording || playing != null || caller != null;
  void readChat(String key) {
    alerts.clear('chat:$key');
    if (unread.remove(key) != null) change();
  }

  late Identity identity;
  late Direct net;
  String get me => identity.id;
  String nick = '';
  String get card => 'LX2-$me';

  bool _activating = false;
  String _account = '', region = '', gender = '';
  String mqttUrl = '', mqttUser = '', mqttPass = '';
  String get account => _account;
  bool get registered => !_activating && validNumber(_account);
  bool get hasCustomBroker => mqttUrl.trim().isNotEmpty;

  void updateBrokerConfig({
    required String url,
    required String user,
    required String pass,
  }) {
    final cleanUrl = url.trim();
    if (cleanUrl.isNotEmpty) {
      final uri = Uri.tryParse(cleanUrl);
      if (uri == null ||
          !['wss', 'ws', 'mqtts', 'mqtt', 'ssl', 'tls', 'tcp'].contains(
            uri.scheme.toLowerCase(),
          ) ||
          uri.host.isEmpty) {
        throw const FormatException(
          'Invalid broker URL (use wss://, ws://, mqtts://, or mqtt://)',
        );
      }
    }
    mqttUrl = cleanUrl;
    mqttUser = user.trim();
    mqttPass = pass;
    net.configureBroker(url: mqttUrl, user: mqttUser, pass: mqttPass);
    change();
  }

  int? trialTurnUntil;
  Timer? _trialTurnTimer;
  Future<Obj> Function()? trialTurnFetcher;

  bool get isTrialTurnActive =>
      trialTurnUntil != null && trialTurnUntil! > nowMs();

  int get trialTurnRemainingSec {
    final until = trialTurnUntil;
    if (until == null) return 0;
    final rem = ((until - nowMs()) / 1000).ceil();
    return rem > 0 ? rem : 0;
  }

  void clearTrialTurnFlag() {
    _trialTurnTimer?.cancel();
    _trialTurnTimer = null;
    if (trialTurnUntil != null) {
      trialTurnUntil = null;
      change();
    }
  }

  void _armTrialTurnTimer() {
    _trialTurnTimer?.cancel();
    _trialTurnTimer = null;
    final until = trialTurnUntil;
    if (until == null) return;
    final ms = until - nowMs();
    if (ms <= 0) {
      unawaited(stopProTurnTrial(expired: true));
      return;
    }
    _trialTurnTimer = Timer(Duration(milliseconds: ms + 50), () {
      _trialTurnTimer = null;
      if (!dead) unawaited(stopProTurnTrial(expired: true));
    });
  }

  Future<Obj> _fetchTrialTurn() async {
    if (trialTurnFetcher != null) return trialTurnFetcher!();
    final http = HttpClient()..connectionTimeout = const Duration(seconds: 10);
    try {
      final uri = Uri.https('relay.minicastai.com', '/api/trial-turn');
      final req = await http.postUrl(uri).timeout(const Duration(seconds: 10));
      req.headers.contentType = ContentType.json;
      req.write('{}');
      final res = await req.close().timeout(const Duration(seconds: 10));
      final body = await res.transform(utf8.decoder).join();
      Obj data = {};
      try {
        final decoded = jsonDecode(body);
        if (decoded is Map) data = Obj.from(decoded);
      } catch (_) {}
      if (res.statusCode != 200 || data['ok'] != true) {
        final msg = data['message'] is String && (data['message'] as String).isNotEmpty
            ? data['message'] as String
            : 'Free Pro TURN trial is currently unavailable (HTTP ${res.statusCode})';
        throw FormatException(msg);
      }
      return data;
    } on FormatException {
      rethrow;
    } catch (_) {
      throw const FormatException('Could not reach relay.minicastai.com — check internet connection');
    } finally {
      http.close(force: true);
    }
  }

  Future<void> startProTurnTrial() async {
    if (isTrialTurnActive) return;
    final data = await _fetchTrialTurn();
    final turn = (data['turn'] as String? ?? '').trim();
    final user = (data['turnUser'] as String? ?? '').trim();
    final pass = data['turnPass'] as String? ?? '';
    if (turn.isEmpty || user.isEmpty || pass.isEmpty) {
      throw const FormatException('Invalid trial TURN response from server');
    }
    try {
      final ok = await rtc.invokeMethod<bool>('relaySave', {
        'urls': turn,
        'user': user,
        'password': pass,
      });
      if (ok == false) throw const FormatException('Failed to activate trial TURN');
    } on MissingPluginException {
      // Non-Android / unit test environment
    }
    final ttlSec = (data['ttlSec'] is num ? (data['ttlSec'] as num).toInt() : 600).clamp(30, 3600);
    final expiresRaw = data['expiresAt'] is num ? (data['expiresAt'] as num).toInt() : null;
    trialTurnUntil = (expiresRaw != null && expiresRaw > nowMs())
        ? expiresRaw
        : nowMs() + ttlSec * 1000;
    _armTrialTurnTimer();
    reconnectAfterRelayChange();
    hint('10-minute Pro TURN trial active — reconnecting at high speed!');
  }

  Future<void> stopProTurnTrial({bool expired = false, bool silent = false}) async {
    _trialTurnTimer?.cancel();
    _trialTurnTimer = null;
    if (trialTurnUntil == null) return;
    trialTurnUntil = null;
    try {
      await rtc.invokeMethod<bool>('relaySave', {
        'urls': '',
        'user': '',
        'password': '',
      });
    } on MissingPluginException {
      // Non-Android / unit test environment
    } catch (_) {}
    reconnectAfterRelayChange();
    if (!silent) {
      hint(
        expired
            ? '10-minute Pro TURN trial ended — reverted to standard mode. Unlock Early Bird Pro (\$19/yr) anytime!'
            : 'Pro TURN trial stopped — reverted to standard mode',
      );
    }
  }

  void reconnectAfterRelayChange() {
    final active = <String>{
      ...net.live,
      ...net.relayed,
      ...net.sessions.keys,
      ...friends.keys.where((id) => net.needed(id)),
    };
    net.resetAllSessions(reconnectPeers: active);
    pulse();
    change();
  }
  bool registering = false, feedSeen = false, feedDot = false;
  final numbers = <String, String>{};
  final remarks = <String, String>{},
      former = <String, String>{},
      pendingCuts = <String, String>{},
      _outRequests = <String, String>{},
      _inRequests = <String, String>{};
  final _cutsSeen = <String>{};
  int _cutOffset = 0;
  final looking = <String>{}, searchBusy = <String>{};
  final videoPending = <String, int>{}, progress = <String, double>{};
  final writing = <String>{};
  final complete = <String>{};
  String get qrText => 'LX3:$account:$me';
  Future<Set<String>> Function(String, bool)? lookupTest;
  Future<Set<String>> discover(String n, bool claim) async {
    if (lookupTest != null) return lookupTest!(n, claim);
    if (!net.enabled) return {};
    if (!net.online) throw const FormatException('Connecting to signaling server, please retry');
    return net.box.lookup(n, claim: claim);
  }

  Future<void> register(
    String number,
    String name, [
    String area = 'Global',
    String sex = 'Prefer not to say',
  ]) async {
    if (registering || _account.isNotEmpty) {
      throw const FormatException('SpanSend ID cannot be changed after setup');
    }
    if (!validNumber(number)) {
      throw const FormatException('ID must be 1–11 letters or digits (A-Z, 0-9)');
    }
    final title = userName(name);
    final cleanArea = area.trim().isEmpty ? 'Global' : area.trim();
    final cleanSex = sex.trim().isEmpty ? 'Prefer not to say' : sex.trim();
    registering = true;
    try {
      if ((await discover(number, true)).isNotEmpty) {
        throw const FormatException(
          'This SpanSend ID is currently online on another device. Pick another one.',
        );
      }
      if (dead) return;
      _activating = true;
      final former = nick;
      _account = number;
      region = cleanArea;
      gender = cleanSex;
      nick = title;
      try {
        await save();
        if (file != null) {
          final persisted = jsonDecode(await file!.readAsString()) as Obj;
          if (persisted['account'] != number ||
              persisted[_storedIdentity.key] != _storedIdentity.value) {
            throw const FormatException();
          }
        }
      } catch (_) {
        nick = former;
        _account = '';
        gender = '';
        region = '';
        throw const FormatException('Failed to save account. Check device storage.');
      } finally {
        _activating = false;
      }
      if (net.enabled) net.box.bind(_account);
      rename(nick);
      pulse();
    } finally {
      registering = false;
    }
  }

  void confirmNumber(String id, dynamic n) {
    if (n is String && validNumber(n)) {
      if (numbers[id] == null ||
          numbers[id]!.toLowerCase() == n.toLowerCase()) {
        numbers[id] = n;
      }
    }
  }

  Future<String> addNumber(String n) async {
    if (!validNumber(n)) {
      throw const FormatException('Enter 1–11 letters or digits (A-Z, 0-9)');
    }
    if (account.toLowerCase() == n.toLowerCase()) {
      throw const FormatException('That is your own SpanSend ID');
    }
    if (friends.keys.any(
      (id) => numbers[id]?.toLowerCase() == n.toLowerCase(),
    )) {
      throw const FormatException('Already connected as a contact');
    }
    if (looking.any((s) => s.toLowerCase() == n.toLowerCase()) ||
        asked.any((id) => numbers[id]?.toLowerCase() == n.toLowerCase())) {
      throw const FormatException('Request already sent, waiting for approval');
    }
    if (looking.length >= 10) {
      throw const FormatException('Too many pending requests');
    }
    looking.add(n);
    change();
    return resolveNumber(n);
  }

  Future<String> resolveNumber(String n) async {
    const wait = 'Request queued — will send once both devices are online';
    if (!looking.contains(n) || !searchBusy.add(n)) return wait;
    try {
      Set<String> found;
      try {
        found = await discover(n, false);
      } catch (_) {
        return wait;
      }
      if (dead || found.isEmpty || !looking.contains(n)) return wait;
      looking.remove(n);
      change();
      if (found.length > 1) {
        throw const FormatException('Duplicate ID online — please scan QR code instead');
      }
      final id = found.single;
      confirmNumber(id, n);
      add(id);
      return friends.containsKey(id) ? 'Connected!' : 'Connection request sent';
    } finally {
      searchBusy.remove(n);
    }
  }

  void addScan(String s) {
    final pair = decodeCard(s);
    if (pair.$2 == me) throw const FormatException('That is your own QR code');
    looking.removeWhere((v) => v.toLowerCase() == pair.$1.toLowerCase());
    confirmNumber(pair.$2, pair.$1);
    add(pair.$2);
  }

  void readFeed(bool visible) {
    feedSeen = visible;
    if (visible && feedDot) {
      feedDot = false;
      change();
    }
  }

  final friends = <String, String>{},
      requests = <String, String>{},
      groups = <String, Obj>{};
  final asked = <String>{},
      removed = <String>{},
      seen = <String>{},
      pins = <String>{};
  final posts = <Obj>[],
      items = <Obj>[],
      queue = <Obj>[],
      held = <Obj>[],
      favorites = <Obj>[];
  final unread = <String, int>{};
  String cover = '';
  final portraits = <String, Uint8List>{};
  void setPortrait(Uint8List? data) {
    if (data != null &&
        (data.isEmpty || data.length > 24576 || !picture(base64Encode(data)))) {
      throw const FormatException('Please select a valid avatar image');
    }
    if (data == null) {
      portraits.remove(me);
    } else {
      portraits[me] = data;
    }
    for (final id in {...net.live, ...net.relayed}) {
      sendProfile(id);
    }
    change();
  }

  void sendProfile(String id) {
    final b = portraits[me];
    net.send(id, {
      't': 'name',
      'a': account,
      'name': nick,
      'portrait': b == null ? '' : base64Encode(b),
    });
  }

  final _windows = <String, _Outbox>{};
  final _sizes = Expando<int>();
  String? active, playing;
  Timer? timer, batchTimer;
  int _offset = 0, _discover = 0;
  final _partials = <String, _Partial>{};
  final _rosters = <String, List<MapEntry<String, String>>>{};
  bool dead = false;
  int seq = 0;
  Future<void> saving = Future.value();
  File? file;
  Future<void> init({
    String? dir,
    bool connect = true,
    String initial = '',
    bool restoreInbox = false,
    bool Function()? sessionActive,
  }) async {
    Obj o = {};
    var existing = false;
    if (dir != null) {
      file = File('$dir/social2.json');
      if (await file!.exists()) {
        existing = true;
        o = jsonDecode(await file!.readAsString()) as Obj;
      }
    }
    final loaded = await _accountStore.load(
      o,
      requireExisting: existing || restoreInbox,
    );
    identity = loaded.identity;
    _storedIdentity = loaded.stored;
    nick = o['name'] ?? initial;
    _account = o['account'] ?? '';
    region = o['region'] ?? '';
    gender = o['gender'] ?? '';
    mqttUrl = o['mqttUrl'] ?? '';
    mqttUser = o['mqttUser'] ?? '';
    mqttPass = o['mqttPass'] ?? '';
    trialTurnUntil = o['trialTurnUntil'] is int ? o['trialTurnUntil'] as int : null;
    if (trialTurnUntil != null) {
      if (trialTurnUntil! <= nowMs()) {
        trialTurnUntil = null;
        try {
          await rtc.invokeMethod<bool>('relaySave', {
            'urls': '',
            'user': '',
            'password': '',
          });
        } on MissingPluginException {
          // Non-Android / unit test environment
        } catch (_) {}
      } else {
        _armTrialTurnTimer();
      }
    }
    numbers.addAll(Map<String, String>.from(o['numbers'] ?? {}));
    for (final e in {
      'remarks': remarks,
      'former': former,
      'cuts': pendingCuts,
      'outRequests': _outRequests,
      'inRequests': _inRequests,
    }.entries) {
      e.value.addAll(Map<String, String>.from(o[e.key] ?? {}));
    }
    _cutsSeen.addAll(List<String>.from(o['cutsSeen'] ?? []));
    looking.addAll(List<String>.from(o['looking'] ?? []));
    cover = o['cover'] ?? '';
    feedDot = o['dot'] == true;
    alerts.load(o['alerts']);
    if (restoreInbox && (!registered || !alerts.background)) {
      throw StateError('Background sync disabled or account not set up');
    }
    for (final e in Map<String, String>.from(o['portraits'] ?? {}).entries) {
      if (e.value.isNotEmpty && e.value.length <= 32768 && picture(e.value)) {
        portraits[e.key] = base64Decode(e.value);
      }
    }
    friends.addAll(Map<String, String>.from(o['friends'] ?? {}));
    requests.addAll(Map<String, String>.from(o['requests'] ?? {}));
    groups.addAll(Map<String, Obj>.from(o['groups'] ?? {}));
    unread.addAll(Map<String, int>.from(o['unread'] ?? {}));
    for (final x in {
      'asked': asked,
      'removed': removed,
      'seen': seen,
      'pins': pins,
    }.entries) {
      x.value.addAll(List<String>.from(o[x.key] ?? []));
    }
    for (final x in {
      'posts': posts,
      'items': items,
      'queue': queue,
      'favorites': favorites,
      'held': held,
    }.entries) {
      x.value.addAll(rows(o[x.key]));
    }
    _screenRestoredData(o['policyRevision'] != 1);
    net = Direct(
      identity,
      (id) => (!net.enabled || registered) && allowed(id),
      control,
      receive,
      connected,
      pulse,
      media,
    );
    net.configureBroker(url: mqttUrl, user: mqttUser, pass: mqttPass);
    net.keep = (s) => s == caller || s == active || transfers.busy(s);
    net.needed = wants;
    for (final q in queue.toList()) {
      final p = q['p'];
      if (p['k'] == 'undo' &&
          (p['gid'] ?? '') == '' &&
          validPid(p['ref']) &&
          q['to'].length == 1) {
        _cancelPendingOriginal(q['to'].first, p['ref']);
      }
    }
    await prepareVideos();
    await transfers.load();
    if (sessionActive?.call() == false) return;
    if (restoreInbox) {
      // A restarted service has no Activity and may not receive a UI frame.
      // Attach notifications before starting the network. No permission
      // prompts, microphone, camera, playback or call auto-answer here.
      visible = false;
      backgrounded = true;
      alerts.listen((event) {
        if (dead || !net.enabled) return;
        if (event == 'maintain') maintainConnection();
        if (event == 'network') routeChanged();
      });
      await alerts.sync();
    } else {
      await save();
    }
    if (connect && sessionActive?.call() != false) {
      net.start();
      if (registered) net.box.bind(account);
      batchTimer = Timer.periodic(const Duration(seconds: 3), (_) {
        if (dead || !registered) return;
        final peer = active;
        if (visible &&
            peer != null &&
            friends.containsKey(peer) &&
            !net.reachable(peer)) {
          net.box.maintain();
          net.check(peer, urgent: true);
        }
        if (queue.isNotEmpty) scheduleContacts();
      });
      timer = Timer.periodic(const Duration(seconds: 14), (_) => pulse());
    }
  }

  // The history may include several MB of images and audio. Let an isolate
  // serialize that snapshot instead of stalling input and network callbacks.
  static List<int> _encodeCache(Obj data) {
    final avatars = data['portraits'] as Map<String, Uint8List>;
    data['portraits'] = {
      for (final e in avatars.entries) e.key: base64Encode(e.value),
    };
    return json.fuse(utf8).encode(data);
  }

  Future<void> save() {
    final f = file;
    if (f == null) return Future.value();
    final k = ++seq;
    return saving = saving
        .then((_) async {
          if (k != seq) return;
          final tmp = File('${f.path}.tmp');
          await tmp.writeAsBytes(
            await compute(_encodeCache, <String, dynamic>{
              'policyRevision': 1,
              _storedIdentity.key: _storedIdentity.value,
              'account': account,
              'region': region,
              'gender': gender,
              'mqttUrl': mqttUrl,
              'mqttUser': mqttUser,
              'mqttPass': mqttPass,
              'trialTurnUntil': isTrialTurnActive ? trialTurnUntil : null,
              'numbers': numbers,
              'remarks': remarks,
              'former': former,
              'cuts': pendingCuts,
              'outRequests': _outRequests,
              'inRequests': _inRequests,
              'cutsSeen': _cutsSeen.toList(),
              'looking': looking.toList(),
              'cover': cover,
              'dot': feedDot,
              'alerts': alerts.toJson(),
              'portraits': portraits,
              'name': nick,
              'friends': friends,
              'groups': groups,
              'requests': requests,
              'asked': asked.toList(),
              'unread': unread,
              'pins': pins.toList(),
              'removed': removed.toList(),
              'seen': seen.toList(),
              'items': items,
              'posts': posts,
              'queue': queue,
              'favorites': favorites,
              'held': held,
            }),
            flush: true,
          );
          await tmp.rename(f.path);
        })
        .catchError((_) {
          hint('Failed to save — check free storage');
        });
  }

  void change([bool persist = true]) {
    if (dead) return;
    if (persist) unawaited(save());
    notifyListeners();
  }

  Set<String> get peers => {
    ...friends.keys,
    for (final g in groups.values) ...(g['members'] as Map).keys.cast<String>(),
  }..remove(me);
  bool allowed(String id) =>
      friends.containsKey(id) ||
      groups.values.any((g) => g['members'][id] != null);
  Set<String> members(String group) =>
      Map<String, String>.from(groups[group]!['members']).keys.toSet();
  String label(String id) => remarks[id] ?? publicName(id);
  String publicName(String id) {
    if (me == id) return nick;
    if (groups.containsKey(id)) return groups[id]!['name'];
    if (friends.containsKey(id)) return friends[id]!;
    for (final g in groups.values) {
      if (g['members'][id] != null) return g['members'][id];
    }
    return former[id] ?? 'Left';
  }

  int get count => unread.values.fold(0, (a, b) => a + b);
  List<Obj> history(String chat) =>
      items.where((p) => p['chat'] == chat).toList();
  int pending(String id) => queue.where((e) => e['p']['id'] == id).length;
  void rename(String n) {
    nick = clipName(n);
    for (final g in groups.values) {
      g['members'][me] = nick;
    }
    for (final p in posts) {
      if (p['author'] == me) p['name'] = nick;
    }
    for (final id in {...net.live, ...net.relayed}) {
      sendProfile(id);
    }
    change();
  }

  void add(String input) {
    final id =
        RegExp(
          r'LX2-([\w-]{43})(?![\w-])',
        ).firstMatch(input.trim())?.group(1) ??
        input.trim();
    if (!validId(id)) throw const FormatException('Please paste a valid SpanSend LX3 card');
    if (id == me) throw const FormatException('That is your own SpanSend card');
    if (friends.containsKey(id)) throw const FormatException('Already paired');
    if (requests.containsKey(id)) {
      approve(id);
      return;
    }
    if (asked.length > 30) throw const FormatException('Too many pending requests');
    if (asked.contains(id)) throw const FormatException('Request already sent — waiting for approval');
    _outRequests[id] = secret();
    asked.add(id);
    removed.remove(id);
    change();
    request(id);
  }

  void request(String id) {
    if (pendingCuts.containsKey(id)) {
      _sendCut(id);
      return;
    }
    net.signal(id, {
      't': 'request',
      'name': nick,
      'a': account,
      'r': _outRequests.putIfAbsent(id, () => secret()),
    });
  }

  void approve(String id) {
    final n = requests.remove(id);
    if (requests.isEmpty) alerts.clear('requests');
    if (n == null) return;
    asked.remove(id);
    final token = _inRequests[id];
    _acceptFriend(id, n);
    net.signal(id, {'t': 'approved', 'name': nick, 'a': account, 'r': token});
    net.check(id);
  }

  void reject(String id) {
    requests.remove(id);
    _inRequests.remove(id);
    if (requests.isEmpty) alerts.clear('requests');
    removed.add(id);
    change();
    net.signal(id, {'t': 'rejected'});
  }

  void control(String id, Obj e) {
    if (nick.isEmpty ||
        id == me ||
        !validId(id) ||
        net.enabled && !registered) {
      return;
    }
    try {
      if (e['t'] == 'unlink' || e['t'] == 'unlinkOk') {
        _relationEvent(id, e);
        return;
      }
      if (e['t'] == 'hello') {
        if (pendingCuts.containsKey(id)) _sendCut(id);
        return;
      }
      if (e['t'] == 'rejected') {
        if (asked.remove(id)) {
          _outRequests.remove(id);
          change();
          hint('Pairing request declined');
        }
        return;
      }
      final n = clipName(e['name']);
      confirmNumber(id, e['a']);
      if (e['t'] == 'request') {
        if (removed.contains(id)) {
          net.signal(id, {'t': 'rejected'});
          return;
        }
        if (friends.containsKey(id)) {
          net.signal(id, {
            't': 'approved',
            'name': nick,
            'a': account,
            'r': e['r'],
          });
          net.check(id);
          return;
        }
        if (requests.length >= 50 || requests.containsKey(id)) return;
        if (validPid(e['r'])) _inRequests[id] = e['r'];
        requests[id] = n;
        if (asked.contains(id)) {
          approve(id);
          return;
        }
        alerts.notice('friend', 'requests', quiet: quiet);
        if (visible) hint('$n wants to pair with you');
        change();
      } else if (e['t'] == 'approved' && asked.contains(id)) {
        if (pendingCuts.containsKey(id) ||
            (e['r'] != null || former.containsKey(id)) &&
                (e['r'] == null || e['r'] != _outRequests[id])) {
          return;
        }
        asked.remove(id);
        _acceptFriend(id, n);
        alerts.notice('approved', 'chat:$id', quiet: quiet);
        if (visible) hint('Paired with $n');
        net.check(id);
      }
    } catch (_) {}
  }

  // The notification service requests a health check independently of
  // Flutter frames. No view updates and no scanning all contacts here.
  void maintainConnection() {
    if (dead || !registered) return;
    if (net.enabled) net.box.maintain();
    for (final id in {...net.live, ...net.relayed}) {
      if (!allowed(id)) continue;
      if (nowMs() - (net.touched[id] ?? 0) > 5500) {
        net.check(id, urgent: wants(id));
      }
      if (net.reachable(id) && queue.isNotEmpty) flush(id);
    }
    final key = active;
    if (key != null && !net.reachable(key) && friends.containsKey(key)) {
      net.check(key, urgent: true);
    }
    if (queue.isNotEmpty) scheduleContacts();
  }

  void pulse() {
    if (dead) return;
    if (nick.isNotEmpty && (!net.enabled || registered)) {
      if (net.online) {
        _routeReady();
        for (final s in looking.toList()) {
          resolveNumber(s).catchError((Object err) {
            if (err is FormatException) hint(err.message);
            return '';
          });
        }
      }
      syncVideos();
      _retryCuts();
      for (final id in asked.toList()) {
        if (pendingCuts.containsKey(id)) continue;
        request(id);
      }
      scheduleContacts(refresh: true);
    }
    change(false);
  }

  void connected(String id, bool up) {
    if (up) {
      if (caller == id) _routeReady();
      flush(id);
      transfers.connected(id);
      sendProfile(id);
      syncVideos();
    } else {
      transfers.offline(id);
      _windows.remove(id)?.alarm?.cancel();
      _partials.remove(id);
      // A media session may still be recovering on a detached transport.
      if (caller == id && phase == '拨号中') retryRing();
    }
    change(false);
  }

  void enqueue(Iterable<String> to, Obj msg) {
    if (msg['k'] == 'chat' && _blockedChat(msg)) {
      throw FormatException(
        isAttachment(msg) ? ContentPolicy.fileNotice : ContentPolicy.notice,
      );
    }
    msg.putIfAbsent('id', () => secret());
    final recipients = to.toSet()..remove(me);
    if (recipients.isEmpty) return;
    if (msg['k'] == 'group') {
      msg['members'] = Map<String, String>.from(msg['members']);
    } else if (queue.length >= 300 || queueTooLarge(msg)) {
      throw const FormatException('Send queue is full — wait for peer to come online');
    }
    queue.add({'to': recipients.toList(), 'p': msg});
    for (final id in {...net.live, ...net.relayed}) {
      if (recipients.contains(id)) flush(id);
    }
    if (recipients.length <= 6) {
      for (final id in recipients) {
        if (!net.reachable(id)) {
          net.warm(id);
        }
      }
    } else {
      scheduleMicrotask(() => scheduleContacts());
    }
  }

  void flush(String id) {
    if (dead || !net.reachable(id)) return;
    final window = _windows.putIfAbsent(id, _Outbox.new);
    if (!window.writing) unawaited(_pumpOutbox(id, window));
  }

  void ack(String id, String mid) {
    final entry = queue
        .where((q) => q['p']['id'] == mid && q['to'].contains(id))
        .firstOrNull;
    if (entry == null) return;
    entry['to'].remove(id);
    if (entry['to'].isEmpty) {
      queue.remove(entry);
      _rosters.remove(mid);
    }
    _windows[id]?.due.remove(mid);
    change();
    scheduleMicrotask(() => flush(id));
  }

  void receive(String id, Obj p) {
    if (dead) return;
    if (p['t'] == 'unlink' || p['t'] == 'unlinkOk') {
      control(id, p);
      return;
    }
    if (!allowed(id)) return;
    try {
      switch (p['t']) {
        case 'roster':
          takeRoster(id, p);
        case 'moreRoster':
          nextRoster(id, p);
        case 'ack':
          ack(id, p['id']);
        case 'name':
          final n = clipName(p['name']);
          confirmNumber(id, p['a']);
          if (friends.containsKey(id)) friends[id] = n;
          final img = p['portrait'];
          if (img is String && img.length <= 32768 && picture(img)) {
            if (img.isEmpty) {
              portraits.remove(id);
            } else {
              portraits[id] = base64Decode(img);
            }
          }
          for (final g in groups.values) {
            if (g['members'][id] != null) g['members'][id] = n;
          }
          change();
        case 'event':
          final e = p['p'] as Obj;
          if (e['k'] == 'chat' &&
              (e['gid'] ?? '') == '' &&
              !friends.containsKey(id)) {
            _sendCut(id);
            return;
          }
          final mid = e['id'] as String;
          if (mid.length != 20) return;
          final key = '$id:$mid';
          if (!seen.contains(key)) {
            if (!apply(id, e)) return;
            seen.add(key);
            if (seen.length > 2400) seen.remove(seen.first);
            change();
          }
          net.send(id, {'t': 'ack', 'id': mid});
        case 'filePull':
          unawaited(transfers.serve(id, p));
        case 'fileProgress':
          transfers.updateSent(id, p);
        case 'fileReceived':
          transfers.receipt(id, p);
        case 'fileBlock':
        case 'fileMissing':
          transfers.receive(id, p);
        case 'pull':
          if (friends.containsKey(id)) servePart(id, p);
        case 'segment':
          if (friends.containsKey(id)) storePart(id, p);
        case 'phone':
          if (friends.containsKey(id)) phone(id, p);
      }
    } catch (_) {}
  }

  String group(String name, Set<String> selected, {String? existing}) {
    final title = clipName(name);
    final id = existing ?? 'g:$me:${secret()}';
    final old = groups[id];
    if (old != null && old['owner'] != me) {
      throw const FormatException('Only the group owner can invite members');
    }
    final list = {if (old != null) ...members(id), me, ...selected};
    if (list.length < 2 || selected.any((s) => !friends.containsKey(s))) {
      throw const FormatException('Select at least one contact');
    }
    final g = {
      'owner': me,
      'name': title,
      'gid': id,
      'members': {for (final s in list) s: publicName(s)},
      'rev': (old?['rev'] ?? 0) + 1,
    };
    enqueue(list, {'k': 'group', ...g});
    groups[id] = g;
    change();
    return id;
  }

  void leave(String id) {
    final g = groups[id];
    if (g == null) return;
    final owner = g['owner'] as String;
    enqueue(owner == me ? members(id) : [owner], {'k': 'leave', 'gid': id});
    removeGroup(id);
    change();
  }

  void removeGroup(String id) {
    groups.remove(id);
    held.removeWhere((p) => p['event']['gid'] == id);
    unread.remove(id);
    alerts.clear('chat:$id');
    pins.remove(id);
    for (final e in items.where((e) => e['chat'] == id)) {
      transfers.remove(e);
    }
    items.removeWhere((e) => e['chat'] == id);
    queue.removeWhere((q) => q['p']['gid'] == id && q['p']['k'] != 'leave');
    _rosters.removeWhere((mid, _) => !queue.any((q) => q['p']['id'] == mid));
    for (final s in {...net.live, ...net.relayed}) {
      if (!allowed(s)) net.drop(s);
    }
  }

  void storeItem(Obj p) {
    items.add(p);
    while (items.length > 600 ||
        items.fold<int>(0, (n, x) => n + (x['body'] as String).length) >
            9000000) {
      transfers.remove(items.removeAt(0));
    }
  }

  void chat(String id, String body, {String kind = 'text', int seconds = 0}) {
    final g = groups.containsKey(id);
    if (!g && !friends.containsKey(id)) throw const FormatException(notFriends);
    if (!const ['text', 'image', 'audio'].contains(kind) ||
        body.trim().isEmpty ||
        body.length > (kind == 'text' ? 3000 : 262144)) {
      throw const FormatException('Message is empty or too long');
    }
    final p = {
      'id': secret(),
      'k': 'chat',
      'gid': g ? id : '',
      'revision': g ? groups[id]!['rev'] : 0,
      'kind': kind,
      'body': body,
      'seconds': seconds,
      'at': nowMs(),
    };
    enqueue(g ? members(id) : [id], p);
    storeItem({...p, 'from': me, 'chat': id, 'name': nick});
    change();
  }

  Future<({int sent, List<String> skipped})> forwardMessages(
    Iterable<String> targetChats,
    List<Obj> msgs, {
    bool merged = false,
    String comment = '',
  }) async {
    final targets = targetChats
        .toSet()
        .where((id) => friends.containsKey(id) || groups.containsKey(id))
        .toList();
    if (targets.isEmpty) {
      throw const FormatException('Select at least one contact or group');
    }
    final sorted =
        msgs
            .where((m) => !hiddenItem(m) && m['kind'] != 'gone')
            .toList()
          ..sort(
            (a, b) =>
                ((a['at'] ?? 0) as int).compareTo((b['at'] ?? 0) as int),
          );
    if (sorted.isEmpty) {
      throw const FormatException('No forwardable messages selected');
    }

    var sent = 0;
    final skipped = <String>[];
    for (final target in targets) {
      if (merged && sorted.length > 1) {
        final lines = <String>['[Forwarded Chat History]'];
        for (final m in sorted) {
          final sender = m['from'] == me
              ? (nick.isEmpty ? 'Me' : nick)
              : label(m['from'] as String);
          lines.add('$sender: ${summary(m)}');
        }
        var digest = lines.join('\n');
        if (digest.length > 2950) digest = '${digest.substring(0, 2945)}…';
        chat(target, digest);
        sent++;
      } else {
        for (final m in sorted) {
          final kind = m['kind'] as String;
          if (kind == 'text' || kind == 'image' || kind == 'audio') {
            chat(
              target,
              m['body'] as String,
              kind: kind,
              seconds: (m['seconds'] ?? 0) as int,
            );
            sent++;
          } else if (isAttachment(m)) {
            try {
              await transfers.forward(target, m);
              sent++;
            } on FormatException catch (e) {
              skipped.add(e.message);
            }
          }
        }
      }
      final note = comment.trim();
      if (note.isNotEmpty) {
        chat(target, note);
      }
    }
    return (sent: sent, skipped: skipped);
  }

  void revoke(Obj p) {
    final id = p['chat'] as String;
    if (!groups.containsKey(id) && !friends.containsKey(id)) {
      throw const FormatException(notFriends);
    }
    if (p['from'] != me || nowMs() - p['at'] > 120000) {
      throw const FormatException('Messages can only be recalled within 2 minutes');
    }
    enqueue(groups.containsKey(id) ? members(id) : [id], {
      'k': 'undo',
      'ref': p['id'],
      'gid': p['gid'],
    });
    if (!groups.containsKey(id)) _cancelPendingOriginal(id, p['id']);
    transfers.remove(p);
    p['kind'] = 'gone';
    p['body'] = '';
    change();
  }

  bool apply(String id, Obj e) {
    final g = e['gid'] ?? '';
    final isFriend = friends.containsKey(id);
    switch (e['k']) {
      case 'group':
        if (_unsafeLabel(e['name'])) return true;
        if (!rosterAllowed(id, g) ||
            e['owner'] != id ||
            !g.startsWith('g:$id:') ||
            g.length != 66) {
          return true;
        }
        final list = Map<String, String>.from(e['members']);
        if (!list.containsKey(id) || !list.containsKey(me)) {
          return true;
        }
        final rev = e['rev'] as int;
        if ((groups[g]?['rev'] ?? 0) >= rev) return true;
        for (final k in list.keys) {
          if (!validId(k)) return true;
          list[k] =
              friends[k] ??
              (_unsafeLabel(list[k]) ? 'SpanSend User' : clipName(list[k]!));
        }
        list[me] = nick;
        if (!groups.containsKey(g)) hint('${label(id)} invited you to a group');
        groups[g] = {
          'owner': id,
          'name': clipName(e['name']),
          'gid': g,
          'members': list,
          'rev': rev,
        };
        transfers.recheck();
        // Group-only peers connect on demand instead of forming an idle full mesh.
        // Another member can deliver a chat before the owner's new roster.
        for (final pending in held.toList()) {
          final msg = pending['event'] as Obj;
          if (msg['gid'] == g && (msg['revision'] ?? 1) <= rev) {
            held.remove(pending);
            if (list.containsKey(pending['from'])) {
              try {
                apply(pending['from'], msg);
              } catch (_) {}
            }
          }
        }
      case 'leave':
        final old = groups[g];
        if (old == null) return true;
        if (old['owner'] == id) {
          removeGroup(g);
        } else if (old['owner'] == me && old['members'][id] != null) {
          old['members'].remove(id);
          old['rev']++;
          transfers.recheck();
          for (final q in queue) {
            if (q['p']['gid'] == g) q['to'].remove(id);
          }
          queue.removeWhere((q) => q['to'].isEmpty);
          enqueue(members(g), {'k': 'group', ...old});
        }
      case 'chat':
        // Drop and acknowledge rejected messages. Do not retain a pending
        // group message, ring, increment unread or trigger retries.
        if (g is! String || _blockedChat(e)) return true;
        if (g.isNotEmpty &&
            g.length == 66 &&
            g.startsWith('g:') &&
            rosterAllowed(g.substring(2, 45), g) &&
            (groups[g]?['rev'] ?? 0) < (e['revision'] ?? 1)) {
          if (held.length >= 32) held.removeAt(0);
          held.add({'from': id, 'event': e});
          return true;
        }
        if (g == '' ? !isFriend : groups[g]?['members'][id] == null) {
          return true;
        }
        final chat = g == '' ? id : g;
        final body = e['body'] as String;
        final kind = e['kind'];
        if (body.isEmpty ||
            !['text', 'audio', 'image'].contains(kind) && !validAttachment(e)) {
          return true;
        }
        if (kind == 'text' && body.length > 3000 ||
            kind == 'image' && !picture(body)) {
          return true;
        }
        if (kind == 'audio' &&
            (body.length > 262144 ||
                base64Decode(body).length < 16 ||
                e['seconds'] is! int)) {
          return true;
        }
        storeItem({
          'id': e['id'],
          'chat': chat,
          'gid': g,
          'from': id,
          'name': publicName(id),
          'kind': kind,
          if (isAttachment(e)) ...{'sha': e['sha'], 'size': e['size']},
          'body': body,
          'seconds': e['seconds'],
          'at': nowMs(),
        });
        if (id != me) {
          if (!visible || active != chat || caller != null && !minimized) {
            unread[chat] = (unread[chat] ?? 0) + 1;
          }
          alerts.notice('chat', 'chat:$chat', quiet: quiet);
        }
      case 'undo':
        for (final p in items) {
          if (p['from'] == id &&
              p['id'] == e['ref'] &&
              nowMs() - p['at'] < 180000) {
            transfers.remove(p);
            p['kind'] = 'gone';
            p['body'] = '';
          }
        }
      default:
        if (isFriend) feedEvent(id, e);
    }
    return true;
  }

  void publish(
    String text,
    String photo, {
    Obj? reel,
    String? clipId,
    List<String> more = const [],
  }) {
    if (text.length > 800) throw const FormatException('Post text too long');
    ContentPolicy.check(text);
    if (more.length > 8 ||
        more.isNotEmpty &&
            (reel != null ||
                photo.isEmpty ||
                more.any((s) => s.isEmpty || !picture(s)))) {
      throw const FormatException('Select 1 video or up to 9 photos');
    }
    if (reel != null && (!goodVideo(reel) || !validPid(clipId))) {
      throw const FormatException('Please select a valid video');
    }
    if (text.trim().isEmpty && photo.isEmpty) {
      throw const FormatException('Write something or attach a photo');
    }
    final p = <String, dynamic>{
      'pid': clipId ?? secret(),
      'video': ?reel,
      'author': me,
      'name': nick,
      'at': nowMs(),
      'text': text.trim(),
      'photo': photo,
      if (more.isNotEmpty) 'extra': List.of(more),
      'likes': <String, String>{},
      'comments': <Obj>[],
      'audience': friends.keys.toList(),
    };
    // Each image is a separate bounded packet on the ordered data channel.
    // Reserve the entire batch before the first write, so it is all-or-none.
    final batch = <Obj>[
      {
        'k': 'post',
        if (more.isNotEmpty) 'extraCount': more.length,
        'video': ?reel,
        'pid': p['pid'],
        'text': p['text'],
        'photo': photo,
        'at': p['at'],
      },
      for (int i = 0; i < more.length; i++)
        {'k': 'postPhoto', 'pid': p['pid'], 'index': i, 'photo': more[i]},
    ];
    if (friends.isNotEmpty) {
      for (final msg in batch) {
        msg['id'] = secret();
      }
      if (queue.length + batch.length > 300 ||
          queueTooLarge({'batch': batch})) {
        throw const FormatException('Send queue is full — please try again shortly');
      }
      for (final msg in batch) {
        enqueue(friends.keys, msg);
      }
    }
    if (reel != null) complete.add(clipKey(me, clipId!));
    addPost(p);
    change();
  }

  void addPost(Obj p) {
    posts.insert(0, p);
    trimPosts();
  }

  void trimPosts() {
    while (posts.length > 100 ||
        posts.fold<int>(
              0,
              (n, p) =>
                  n +
                  (p['photo'] as String).length +
                  ((p['extra'] as List?) ?? []).fold<int>(
                    0,
                    (len, x) => len + (x as String).length,
                  ),
            ) >
            6500000) {
      discardVideo(posts.removeLast());
    }
  }

  void deletePost(Obj p) {
    if (p['author'] == me) {
      enqueue(List<String>.from(p['audience']), {
        'k': 'erase',
        'pid': p['pid'],
      });
    }
    posts.remove(p);
    discardVideo(p);
    change();
  }

  void react(Obj p, {String? comment}) {
    if (hiddenItem(p)) return;
    if (comment != null) {
      if (comment.length > 180) throw const FormatException('Comment too long');
      ContentPolicy.check(comment);
    }
    final e = <String, dynamic>{
      'k': 'reaction',
      'pid': p['pid'],
      'comment': comment,
      'like': !p['likes'].containsKey(me),
    };
    if (p['author'] == me) {
      reaction(p, me, e);
    } else {
      if (comment == null) {
        if (e['like']) {
          p['likes'][me] = nick;
        } else {
          p['likes'].remove(me);
        }
      } else {
        p['comments'].add({'name': nick, 'text': comment});
      }
      enqueue([p['author'] as String], e);
    }
    change();
  }

  void reaction(Obj p, String from, Obj e) {
    if (hiddenItem(p)) return;
    if (e['comment'] == null) {
      if (e['like'] == true) {
        p['likes'][from] = publicName(from);
      } else {
        p['likes'].remove(from);
      }
    } else {
      final c = (e['comment'] as String).trim();
      if (c.isEmpty || c.length > 180 || ContentPolicy.blocked(c)) return;
      p['comments'].add({'by': from, 'name': publicName(from), 'text': c});
      if (p['comments'].length > 50) p['comments'].removeAt(0);
    }
    final audience = List<String>.from(p['audience']);
    // Only the author sees all interactions. Each friend receives their own and
    // the author's replies, not the public keys of other contacts.
    for (final who in audience) {
      if (who != from && from != me) continue;
      final body = {
        'k': 'feedback',
        'pid': p['pid'],
        'likes': {
          for (final s in [who, me])
            if (p['likes'][s] != null) s: p['likes'][s],
        },
        'comments': rows(p['comments'])
            .where((c) => !hiddenItem(c) && (c['by'] == who || c['by'] == me))
            .map((c) => {'name': c['name'], 'text': c['text']})
            .toList(),
      };
      enqueue([who], body);
    }
  }

  void feedEvent(String id, Obj e) {
    final pid = e['pid'] as String;
    if (!validPid(pid)) return;
    if (e['k'] == 'post') {
      final text = e['text'] as String, photo = e['photo'] as String;
      if (text.length > 800 || ContentPolicy.blocked(text) || !picture(photo)) {
        return;
      }
      if (posts.any((p) => p['pid'] == pid && p['author'] == id)) return;
      final video = e['video'];
      final count = e['extraCount'] ?? 0;
      if (count is! int ||
          count < 0 ||
          count > 8 ||
          count > 0 && (photo.isEmpty || video != null)) {
        return;
      }
      if (video != null && !goodVideo(video)) return;
      if (!feedSeen) feedDot = true;
      addPost({
        'video': ?video,
        'pid': pid,
        'author': id,
        'name': publicName(id),
        'at': nowMs(),
        'text': text,
        'photo': photo,
        if (count > 0) 'extra': List<String>.filled(count, ''),
        'likes': <String, String>{},
        'comments': <Obj>[],
      });
      if (video != null) syncVideos();
      return;
    }
    final p = posts
        .where(
          (p) =>
              p['pid'] == pid &&
              p['author'] == (e['k'] == 'reaction' ? me : id),
        )
        .firstOrNull;
    if (p == null || (hiddenItem(p) && e['k'] != 'erase')) return;
    if (e['k'] == 'postPhoto') {
      final idx = e['index'], photo = e['photo'], extra = p['extra'];
      if (idx is! int ||
          extra is! List ||
          idx < 0 ||
          idx >= extra.length ||
          extra[idx] != '' ||
          photo is! String ||
          photo.isEmpty ||
          !picture(photo)) {
        return;
      }
      extra[idx] = photo;
      trimPosts();
      return;
    }
    if (e['k'] == 'erase') {
      posts.remove(p);
      discardVideo(p);
    }
    if (e['k'] == 'reaction' && p['audience'].contains(id)) reaction(p, id, e);
    if (e['k'] == 'feedback') {
      final list = rows(e['comments']);
      if (list.length > 50 || list.any(_unsafeComment)) return;
      final likes = Map<String, String>.from(e['likes']);
      if (likes.length <= 2 && !likes.values.any(_unsafeLabel)) {
        p['likes'] = likes;
        p['comments'] = list;
      }
    }
  }

  String? caller, callId;
  String phase = '';
  bool muted = false, speaker = false, recording = false;
  int started = 0;
  Timer? callTimer;
  bool minimized = false, systemPip = false;
  bool reconnecting = false, _outgoing = false, _awaitSignal = false;
  Timer? _repair, _expiry, _acceptRetry, _negotiationWatch;
  int _lastRestart = 0;
  bool get canMinimize => caller != null && phase == '通话中';
  bool get keepAudio => !videoCall && (phase == '连接中' || phase == '通话中');
  void showCall(bool full) {
    if (!canMinimize) return;
    minimized = !full;
    change(false);
  }

  bool get videoCall => callId?.startsWith('video/') == true;
  String get callType => videoCall ? 'Video' : 'Voice';
  int? localTexture, remoteTexture;
  double localRatio = 9 / 16, remoteRatio = 9 / 16;
  bool cameraOn = true, peerCameraOn = true, changingCamera = false;
  bool backgrounded = false;

  void dialTone(bool ringing) {
    rtc
        .invokeMethod<void>('dial', {'id': callId, 'ringing': ringing})
        .catchError((_) {});
  }

  void stopDial() {
    rtc.invokeMethod<void>('stopDial', {'id': callId}).catchError((_) {});
  }

  Future<void> toggleCamera() async {
    final cid = callId;
    if (!videoCall || phase != '通话中' || changingCamera) return;
    final wanted = !cameraOn;
    changingCamera = true;
    try {
      final ok = await rtc.invokeMethod<bool>('camera', {
        'id': cid,
        'on': wanted,
      });
      if (cid != callId || dead) return;
      if (ok != true) throw StateError('camera');
      cameraOn = wanted;
      emitPhone('camera', {'on': wanted});
    } catch (_) {
      if (cid == callId) {
        if (!wanted) endCall();
        hint(wanted ? 'Failed to enable camera' : 'Failed to disable camera — call ended');
      }
    } finally {
      if (cid == callId) {
        changingCamera = false;
        change(false);
      }
    }
  }

  Future<void> flipCamera() async {
    if (!videoCall || !cameraOn || phase != '通话中' || changingCamera) return;
    try {
      await rtc.invokeMethod<void>('flip', {'id': callId});
    } catch (_) {
      hint('Failed to switch camera');
    }
  }

  Future<bool> mic({bool video = false}) async {
    try {
      if (await rtc.invokeMethod<bool>('mic', {'video': video}) == true) {
        return true;
      }
    } catch (_) {}
    hint(video ? 'Allow camera & microphone permission for SpanSend in Settings' : 'Allow microphone permission for SpanSend in Settings');
    return false;
  }

  // Ring and negotiate over the encrypted mailbox when the peer's data
  // connection is not ready. Reuse requires bilateral support and a
  // matching, live session belonging to this particular friend.
  Timer? _retry;
  bool _mailCall = false, _ringSentDirect = false, _askingMic = false;
  final _ended = <String>{};
  String? _invitedLink, _callLink;
  bool _lateShare = false;
  String callStatus = 'None';
  void _callStep(String step) {
    final route = _callLink == null ? 'Dedicated' : 'Shared Data Channel';
    callStatus = '$callType · $route · $step';
  }

  String? _liveSession(String id) =>
      net.live.contains(id) && validPid(net.sessions[id])
      ? net.sessions[id]
      : null;
  String? _matchingLink(String id, Obj packet) {
    final info = packet['signal'];
    if (info is! Map || !validPid(info['share'])) return null;
    return info['share'] == _liveSession(id) ? info['share'] as String : null;
  }

  void _sendPhone(String id, Obj packet, {required bool mailbox}) {
    if (mailbox && (net.online || net.testSignal != null) ||
        !net.live.contains(id)) {
      net.signal(id, packet);
      return;
    }
    net.send(id, packet).then((sent) {
      if (dead || sent) return;
      if (packet['op'] == 'end' ||
          packet['op'] == 'busy' ||
          packet['cid'] == callId) {
        net.signal(id, packet);
      }
    });
  }

  void emitPhone(String op, [Obj? s]) {
    if (caller == null) return;
    final p = <String, dynamic>{
      't': 'phone',
      'op': op,
      'cid': callId,
      'signal': s,
    };
    final peer = caller!;
    // Keep invitations compatible. Use the confirmed channel for call
    // negotiation even when a ring acknowledgement arrived via the mailbox.
    if (op == 'ring') {
      p['signal'] = _invitedLink == null
          ? {'shareWhenReady': true}
          : {'share': _invitedLink};
    }
    if (op == 'yes' && _callLink != null) p['signal'] = {'share': _callLink};
    final shared = _callLink != null && _liveSession(peer) == _callLink;
    if (shared && op == 'end' && !(_mailCall && reconnecting)) {
      net.signal(peer, p);
    }
    // During ICE repair OPEN may describe the old, broken path. Send
    // negotiation via the encrypted mailbox instead of trusting that state.
    _sendPhone(peer, p, mailbox: _mailCall && (!shared || reconnecting));
  }

  void timeout() {
    callTimer?.cancel();
    callTimer = Timer(const Duration(seconds: 38), () {
      final message = switch (phase) {
        '对方已响铃' => 'No answer',
        '连接中' => '$callType call timed out — check network and redial',
        '来电' => 'Missed $callType call',
        _ =>
          net.online || net.live.contains(caller)
              ? 'No response from peer — check network connection'
              : 'Local connection not ready — check network and retry',
      };
      if (phase == '连接中') _callStep('Negotiation timed out');
      endCall();
      hint(message);
    });
  }

  void retryRing() {
    final id = caller;
    if (id == null || phase != '拨号中') return;
    if (net.enabled && !net.online) net.box.start();
    final direct = net.live.contains(id);
    if (!direct) net.check(id, urgent: true);
    // Old clients do not acknowledge ringing. Send a single invitation on
    // each live data connection and use the new mailbox route for retries.
    if (!direct) _ringSentDirect = false;
    if (direct && !_ringSentDirect) {
      _ringSentDirect = true;
      _mailCall = false;
      emitPhone('ring');
    } else if (net.online || net.testSignal != null) {
      _mailCall = true;
      emitPhone('ring');
    }
  }

  Future<void> call(String id, {bool video = false}) async {
    if (!friends.containsKey(id) || caller != null || recording || _askingMic) {
      return;
    }
    _askingMic = true;
    final ok = await mic(video: video);
    _askingMic = false;
    if (!ok ||
        backgrounded ||
        dead ||
        caller != null ||
        recording ||
        !friends.containsKey(id)) {
      return;
    }
    _outgoing = true;
    _invitedLink = _liveSession(id);
    _lateShare = _invitedLink == null;
    _callLink = null;
    caller = id;
    callId = '${video ? "video" : "voice"}/${secret()}';
    dialTone(false);
    phase = '拨号中';
    _ringSentDirect = false;
    timeout();
    _retry = Timer.periodic(const Duration(seconds: 3), (_) => retryRing());
    change(false);
    retryRing();
  }

  Future<void> answer() async {
    final cid = callId;
    if (cid == null || phase != '来电' || _askingMic) return;
    alerts.ringEnd();
    _askingMic = true;
    final ok = await mic(video: videoCall);
    _askingMic = false;
    if (dead || cid != callId || phase != '来电') return;
    if (!ok || backgrounded) {
      endCall();
      return;
    }
    phase = '连接中';
    timeout();
    change(false);
    final live = _liveSession(caller!);
    _callLink = _lateShare || _invitedLink == live ? live : null;
    await openCall(false);
    if (callId != cid) return;
    emitPhone('yes');
    // Acceptance can fall between two default routes.
    _acceptRetry = Timer.periodic(const Duration(seconds: 3), (t) {
      if (callId != cid || phase != '连接中') {
        t.cancel();
        return;
      }
      _mailCall = true;
      emitPhone('yes');
    });
  }

  Future<void> openCall(bool offer) async {
    final cid = callId;
    final kind = callType;
    if (backgrounded || cid == null) {
      endCall();
      return;
    }
    speaker = videoCall;
    _callStep('Negotiating');
    try {
      await rtc.invokeMethod('open', {
        'id': cid,
        'voice': true,
        if (_callLink != null) 'share': _callLink,
        'video': videoCall,
        'offer': offer,
      });
      if (cid == callId && phase == '连接中') {
        _negotiationWatch = Timer(const Duration(seconds: 9), () {
          if (callId == cid && phase == '连接中') _recoverMedia();
        });
      }
    } catch (_) {
      if (cid == callId) {
        _callStep('Start failed');
        endCall();
        hint('$kind call failed');
      }
    }
  }

  void phone(String id, Obj p) {
    final op = p['op'], cid = p['cid'];
    if (cid is! String || !RegExp(r'^(voice|video)/[\w-]{20}$').hasMatch(cid)) {
      return;
    }
    if (!friends.containsKey(id) || dead) return;
    if (op == 'ring') {
      if (_ended.contains('$id:$cid')) return;
      if (p['viaBox'] == true && p['at'] is int && nowMs() - p['at'] > 38000) {
        return;
      }
      if (caller == id && callId == cid) {
        if (phase == '来电') emitPhone('ringing');
        return;
      }
      if (caller != null || recording) {
        _sendPhone(id, {
          't': 'phone',
          'cid': cid,
          'op': 'busy',
        }, mailbox: p['viaBox'] == true);
        return;
      }
      _outgoing = false;
      _invitedLink = _matchingLink(id, p);
      final offer = p['signal'];
      _lateShare =
          offer is Map &&
          offer['shareWhenReady'] == true &&
          offer['share'] == null;
      _callLink = null;
      caller = id;
      callId = cid;
      _mailCall = p['viaBox'] == true;
      phase = '来电';
      timeout();
      if (playing != null) rtc.invokeMethod('stop').catchError((_) {});
      alerts.ringStart(video: videoCall);
      change(false);
      emitPhone('ringing');
      return;
    }
    if (op == 'end') rememberEnded(id, cid);
    if (cid != callId || id != caller) return;
    if (op == 'restart' && _outgoing && _hasLink) {
      _mailCall = true;
      _recoverMedia();
    }
    if (op == 'ringing' && phase == '拨号中') {
      _retry?.cancel();
      _mailCall = p['viaBox'] == true;
      dialTone(true);
      phase = '对方已响铃';
      change(false);
    }
    if (op == 'camera' &&
        videoCall &&
        p['signal'] is Map &&
        p['signal']['on'] is bool) {
      peerCameraOn = p['signal']['on'];
      change(false);
    }
    if (op == 'yes' && (phase == '拨号中' || phase == '对方已响铃')) {
      stopDial();
      _retry?.cancel();
      _mailCall = p['viaBox'] == true;
      phase = '连接中';
      timeout();
      change(false);
      final matched = _matchingLink(id, p);
      _callLink = _lateShare || matched == _invitedLink ? matched : null;
      if (p['signal'] is Map &&
          p['signal']['share'] != null &&
          _callLink == null) {
        callStatus = '$callType · Route changed on answer';
        endCall();
        hint('Network changed during call — please redial');
        return;
      }
      openCall(true);
    }
    if (op == 'end' || op == 'busy') {
      endCall(false);
      hint(op == 'busy' ? 'Peer is busy' : 'Call ended');
    }
    if (op == 'signal' && (phase == '连接中' || phase == '通话中')) {
      final s = p['signal'];
      if (s is! Obj ||
          !const ['offer', 'answer', 'ice'].contains(s['kind']) ||
          s['sdp'] is! String) {
        return;
      }
      if (s['kind'] == 'offer' && !_outgoing) {
        _acceptRetry?.cancel();
        if (p['viaBox'] == true) _mailCall = true;
      }
      rtc.invokeMethod('signal', {...s, 'id': cid}).catchError((_) {
        if (cid == callId) {
          _callStep('Negotiation failed');
          endCall();
        }
      });
    }
  }

  void media(Obj e) {
    if (e['event'] == 'network') {
      routeChanged();
      return;
    }
    if (e['event'] == 'pip') {
      systemPip = e['active'] == true;
      change(false);
      return;
    }
    if (e['event'] == 'played') {
      playing = null;
      change(false);
      return;
    }
    if (callId == null || callId != e['id']) return;
    switch (e['event']) {
      case 'unstable':
        _recoverMedia();
      case 'hangup':
        endCall();
      case 'foregroundOnly':
        hint('Background call restricted — keep SpanSend open');
      case 'texture':
        if (!videoCall) return;
        final w = e['width'] as int, h = e['height'] as int;
        if (w < 1 || h < 1) return;
        if (e['local'] == true) {
          localTexture = e['texture'];
          localRatio = w / h;
        } else {
          remoteTexture = e['texture'];
          remoteRatio = w / h;
        }
        change(false);
      case 'switchFailed':
        hint('Failed to switch camera');
      case 'cameraFailed':
        cameraOn = false;
        emitPhone('camera', {'on': false});
        hint('Camera unavailable — continuing with audio');
        change(false);
      case 'down':
        final connected = phase == '通话中';
        final kind = callType;
        _callStep(connected ? 'Disconnected' : 'Failed to connect');
        endCall();
        hint(connected ? '$kind call disconnected' : '$kind call failed — check network and redial');
      case 'signal':
        emitPhone('signal', e);
      case 'up':
        _callStep(reconnecting ? 'Recovered' : 'Connected');
        _clearRecovery();
        change(false);
        if (phase != '通话中') {
          phase = '通话中';
          callTimer?.cancel();
          started = nowMs();
          change(false);
        }
    }
  }

  void rememberEnded(String id, String cid) {
    _ended.add('$id:$cid');
    if (_ended.length > 96) _ended.remove(_ended.first);
  }

  void endCall([bool notify = true]) {
    if (callId == null) return;
    _clearRecovery();
    _lastRestart = 0;
    _retry?.cancel();
    if (phase == '来电') alerts.ringEnd();
    if (phase == '拨号中' || phase == '对方已响铃') stopDial();
    rememberEnded(caller!, callId!);
    if (notify) emitPhone('end');
    rtc.invokeMethod('drop', {'id': callId}).catchError((_) {});
    _lateShare = false;
    _invitedLink = null;
    _callLink = null;
    caller = null;
    minimized = false;
    callId = null;
    phase = '';
    callTimer?.cancel();
    muted = false;
    speaker = false;
    localTexture = remoteTexture = null;
    changingCamera = false;
    cameraOn = peerCameraOn = true;
    change(false);
  }

  Future<void> play(Obj p) async {
    if (recording || caller != null) return;
    try {
      if (playing == p['id']) {
        await rtc.invokeMethod('stop');
        playing = null;
      } else {
        await rtc.invokeMethod('play', {'data': base64Decode(p['body'])});
        playing = p['id'];
      }
    } catch (_) {
      hint('Failed to play voice message');
      playing = null;
    }
    change(false);
  }

  @override
  void dispose() {
    dead = true;
    _trialTurnTimer?.cancel();
    _trialTurnTimer = null;
    transfers.dispose();
    timer?.cancel();
    batchTimer?.cancel();
    for (final window in _windows.values) {
      window.alarm?.cancel();
    }
    _windows.clear();
    endCall();
    net.dispose();
    super.dispose();
  }
}
