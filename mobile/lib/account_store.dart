import 'dart:io';
import 'package:flutter/services.dart';
import 'lan.dart';
import 'signal.dart';

const accountChannel = MethodChannel('lotus/account');

/// Keep the wrapped representation for every subsequent snapshot. Only
/// opening a session needs the platform key, including a service restart.
class AccountStore {
  final MethodChannel? channel;
  const AccountStore(this.channel);
  factory AccountStore.platform() =>
      AccountStore(Platform.isAndroid ? accountChannel : null);

  Future<({Identity identity, MapEntry<String, String> stored})> load(
    Obj snapshot, {
    required bool requireExisting,
  }) async {
    final vault = channel;
    if (snapshot.containsKey('sealedSeed')) {
      final envelope = snapshot['sealedSeed'];
      if (vault == null ||
          envelope is! String ||
          snapshot.containsKey('seed')) {
        throw StateError('Local identity verification failed');
      }
      final value = await vault.invokeMethod<String>('open', envelope);
      if (value == null || !_seed.hasMatch(value)) {
        throw StateError('Failed to read local identity key');
      }
      return (
        identity: await Identity.create(value),
        stored: MapEntry('sealedSeed', envelope),
      );
    }
    final old = snapshot['seed'];
    if ((old == null && requireExisting) ||
        (old != null && (old is! String || !_seed.hasMatch(old)))) {
      throw StateError('Local account is missing a valid key');
    }
    final identity = await Identity.create(old);
    if (vault == null) {
      // Non-Android test and command-line fixtures only.
      return (identity: identity, stored: MapEntry('seed', identity.seed));
    }
    final blob = await vault.invokeMethod<String>('seal', identity.seed);
    if (blob == null || blob.isEmpty || blob == identity.seed) {
      throw StateError('Failed to protect account key');
    }
    return (identity: identity, stored: MapEntry('sealedSeed', blob));
  }

  static final _seed = RegExp(r'^[a-zA-Z0-9_-]{43}$');
}
