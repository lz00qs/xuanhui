import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';

const credentialsChannel = MethodChannel('top.hylcreative.xuanhui/credentials');

String credentialStorageLabel() {
  if (Platform.isMacOS || Platform.isIOS) return '系统钥匙串';
  if (Platform.isWindows) return 'Windows 凭据管理器';
  return '本机安全凭据';
}

class DeviceSecret {
  const DeviceSecret({this.password, this.token});

  factory DeviceSecret.decode(String? raw) {
    if (raw == null || raw.isEmpty) return const DeviceSecret();
    try {
      final json = jsonDecode(raw);
      if (json is Map<String, dynamic>) {
        final password = json['password'];
        final token = json['token'];
        return DeviceSecret(
          password: password is String && password.isNotEmpty ? password : null,
          token: token is String && token.isNotEmpty ? token : null,
        );
      }
    } on FormatException {
      // Ignore malformed stored records.
    }
    return const DeviceSecret();
  }

  final String? password;
  final String? token;

  bool get hasPassword => password != null && password!.isNotEmpty;
  bool get hasToken => token != null && token!.isNotEmpty;
  bool get isEmpty => !hasPassword && !hasToken;

  DeviceSecret withToken(String? nextToken) => DeviceSecret(
    password: password,
    token: nextToken != null && nextToken.isNotEmpty ? nextToken : null,
  );

  String encode() => jsonEncode({
    if (hasPassword) 'password': password,
    if (hasToken) 'token': token,
  });
}

abstract interface class CredentialStore {
  Future<DeviceSecret?> read(String key);
  Future<void> write(String key, DeviceSecret secret);
  Future<void> delete(String key);
}

class NoopCredentialStore implements CredentialStore {
  const NoopCredentialStore();

  @override
  Future<DeviceSecret?> read(String key) async => null;

  @override
  Future<void> write(String key, DeviceSecret secret) async {}

  @override
  Future<void> delete(String key) async {}
}

class MemoryCredentialStore implements CredentialStore {
  final Map<String, String> _items = {};

  Map<String, String> get snapshot => Map.unmodifiable(_items);

  @override
  Future<DeviceSecret?> read(String key) async {
    final raw = _items[key];
    if (raw == null) return null;
    final secret = DeviceSecret.decode(raw);
    return secret.isEmpty ? null : secret;
  }

  @override
  Future<void> write(String key, DeviceSecret secret) async {
    if (secret.isEmpty) {
      _items.remove(key);
      return;
    }
    _items[key] = secret.encode();
  }

  @override
  Future<void> delete(String key) async {
    _items.remove(key);
  }
}

class DesktopCredentialStore implements CredentialStore {
  const DesktopCredentialStore({this.channel = credentialsChannel});

  final MethodChannel channel;

  @override
  Future<DeviceSecret?> read(String key) async {
    if (key.isEmpty) return null;
    try {
      final raw = await channel.invokeMethod<String>('read', {'key': key});
      if (raw == null || raw.isEmpty) return null;
      final secret = DeviceSecret.decode(raw);
      return secret.isEmpty ? null : secret;
    } on MissingPluginException {
      return null;
    } on PlatformException {
      return null;
    }
  }

  @override
  Future<void> write(String key, DeviceSecret secret) async {
    if (key.isEmpty) return;
    if (secret.isEmpty) {
      await delete(key);
      return;
    }
    try {
      await channel.invokeMethod<void>('write', {
        'key': key,
        'value': secret.encode(),
      });
    } on MissingPluginException {
      // Ignore on unsupported hosts.
    } on PlatformException {
      // Fall back to in-memory session when the OS credential store is locked.
    }
  }

  @override
  Future<void> delete(String key) async {
    if (key.isEmpty) return;
    try {
      await channel.invokeMethod<void>('delete', {'key': key});
    } on MissingPluginException {
      // Ignore on unsupported hosts.
    } on PlatformException {
      // Best-effort deletion.
    }
  }
}
