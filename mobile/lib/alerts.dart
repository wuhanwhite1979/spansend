import 'dart:io';
import 'package:flutter/services.dart';
import 'lan.dart';

const alertBridge = MethodChannel('lotus/alerts');
const toneNames = ['Spring', 'Bamboo', 'Chime', 'Starlight', 'Tap', 'Dew'];
const ringNames = ['Morning Dew', 'Clear Echo', 'Night Breeze'];

class Alerts {
  Alerts({bool? supported}) : supported = supported ?? Platform.isAndroid;
  final bool supported;
  bool prompted = false,
      background = true,
      powerAsked = false,
      lock = true,
      front = true,
      voice = true;
  bool permitted = false, running = false, powerRestricted = false;
  bool? powerAllowed;
  int chat = 0, friend = 1, ring = 0;

  void load(dynamic data) {
    if (data is! Map) return;
    int choice(String k, int fallback, int count) {
      final v = data[k];
      return v is int && v >= -1 && v < count ? v : fallback;
    }

    prompted = data['asked'] == true;
    // Old unprompted installs serialized the previous false default.
    // Keep an explicit opt-out (including a declined onboarding prompt).
    background = !prompted || data['background'] != false;
    powerAsked = data['powerAsked'] == true;
    lock = data['lock'] != false;
    front = data['front'] != false;
    voice = data['voice'] != false;
    chat = choice('chat', 0, toneNames.length);
    friend = choice('friend', 1, toneNames.length);
    ring = choice('ring', 0, ringNames.length);
  }

  Obj toJson() => {
    'asked': prompted,
    'powerAsked': powerAsked,
    'background': background,
    'lock': lock,
    'front': front,
    'voice': voice,
    'chat': chat,
    'friend': friend,
    'ring': ring,
  };

  Future<T?> invoke<T>(String name, [Obj? data]) async {
    if (!supported) return null;
    try {
      return await alertBridge.invokeMethod<T>(name, data);
    } on PlatformException {
      return null;
    } on MissingPluginException {
      return null;
    }
  }

  void listen(void Function(String event)? listener) {
    if (supported) {
      alertBridge.setMethodCallHandler(
        listener == null ? null : (call) async => listener(call.method),
      );
    }
  }

  Future<void> sync() async {
    final status = await invoke<Map>('sync', {'enabled': background});
    permitted = status?['permission'] == true;
    running = status?['running'] == true;
    powerAllowed = status?['powerAllowed'] as bool?;
    powerRestricted = status?['restricted'] == true;
  }

  Obj sound(String kind, {int? tone}) => {
    'kind': kind,
    'lock': lock,
    'front': front,
    'tone':
        tone ??
        switch (kind) {
          'chat' => chat,
          'call' => ring,
          _ => friend,
        },
    'say': kind == 'friend' && voice,
  };

  void notice(String kind, String target, {bool quiet = false}) {
    invoke<void>('notify', {...sound(kind), 'target': target, 'quiet': quiet});
  }

  void clear(String target) => invoke<void>('clear', {'target': target});
  void ringStart({bool video = false}) => invoke<void>('ring', {
    ...sound('call'),
    'target': 'incoming',
    'video': video,
  });
  void ringEnd() => invoke<void>('stopRing');
  Future<bool?> preview(String kind, int tone) =>
      invoke<bool>('preview', sound(kind, tone: tone));
  Future<bool?> test() =>
      invoke<bool>('test', {...sound('chat'), 'target': 'test'});
}
