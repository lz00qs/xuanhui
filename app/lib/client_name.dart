import 'dart:convert';

import 'package:flutter/services.dart';
import 'package:flutter/widgets.dart' show FlutterError, StringCharacters;

import 'native_panel.dart';

/// Optional display label for the authenticated BLE link. Read it afresh on
/// each connection so a system rename reaches the lamp without restarting.
Future<String?> readClientName() async {
  final Object? value;
  try {
    value = await desktopChannel
        .invokeMethod<Object>('clientName')
        .timeout(const Duration(seconds: 1), onTimeout: () => null);
  } on MissingPluginException {
    return null;
  } on PlatformException {
    return null;
  } on FlutterError {
    // A headless client may have no Flutter binding.
    return null;
  }
  if (value is! String) return null;
  final name = value
      .replaceAll(RegExp(r'[\u200b\u202a-\u202e\u2066-\u2069\ufeff]'), '')
      .replaceAll(
        RegExp(
          r'[\x00-\x1f\x7f-\x9f\u2028\u2029\ud800-\udfff]+',
          unicode: true,
        ),
        ' ',
      )
      .trim();

  // The lamp stores up to 48 UTF-8 bytes. Keep joined emoji and combining
  // marks intact even if the next grapheme would straddle the byte limit.
  final label = StringBuffer();
  var remaining = 48;
  for (final character in name.characters) {
    remaining -= utf8.encode(character).length;
    if (remaining < 0) break;
    label.write(character);
  }
  final result = label.toString().trimRight();
  return result.isEmpty ? null : result;
}
