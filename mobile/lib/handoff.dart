part of 'social.dart';

extension RouteRecovery on Social {
  bool get _hasLink => phase == '连接中' || phase == '通话中';

  void routeChanged() {
    if (dead) return;
    if (net.enabled) net.box.networkChanged();
    // A stale data channel may say OPEN for tens of seconds. A fresh
    // boot nonce lets the peer discard its other half immediately too.
    net.boot = secret(9);
    for (final id in net.sessions.keys.toList()) {
      net.drop(id);
    }
    net.resetAttempts();
    _mailCall = true;
    _ringSentDirect = false;
    if (_hasLink) {
      _lastRestart = 0;
      _recoverMedia();
    } else if (phase == '拨号中') {
      retryRing();
    } else if (phase == '来电') {
      emitPhone('ringing');
    }
    if (caller != null) net.warm(caller!);
    if (active != null && friends.containsKey(active)) net.warm(active!);
    change(false);
  }

  void _routeReady() {
    if (phase == '拨号中') retryRing();
    if (phase == '来电') emitPhone('ringing');
    if (_awaitSignal && reconnecting) _negotiate();
  }

  void _clearRecovery() {
    _negotiationWatch?.cancel();
    _negotiationWatch = null;
    _repair?.cancel();
    _expiry?.cancel();
    _acceptRetry?.cancel();
    _repair = _expiry = _acceptRetry = null;
    _lastRestart = 0;
    reconnecting = false;
    _awaitSignal = false;
  }

  void _recoverMedia() {
    if (!_hasLink || dead || caller == null) return;
    if (!reconnecting) {
      reconnecting = true;
      _callStep('Recovering');
      _expiry = Timer(const Duration(seconds: 32), () {
        final kind = callType;
        _callStep('Recovery timed out');
        endCall();
        hint('$kind call did not recover — check network and redial');
      });
      change(false);
    }
    _repair ??= Timer(const Duration(milliseconds: 650), _negotiate);
  }

  void _negotiate() {
    _repair?.cancel();
    if (!reconnecting || dead || !_hasLink) return;
    _repair = Timer(const Duration(seconds: 6), _negotiate);
    _awaitSignal =
        !net.online && net.testSignal == null && !net.live.contains(caller);
    if (_awaitSignal) {
      if (net.enabled) net.box.start();
      return;
    }
    if (nowMs() - _lastRestart < 2500) return;
    _lastRestart = nowMs();
    _mailCall = true;
    if (_outgoing) {
      rtc.invokeMethod('restart', {'id': callId}).catchError((_) {});
    } else {
      if (_acceptRetry?.isActive == true) emitPhone('yes');
      emitPhone('restart');
    }
    if (videoCall) emitPhone('camera', {'on': cameraOn});
  }
}
