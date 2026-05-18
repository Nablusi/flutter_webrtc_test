import 'dart:io';

import 'package:flutter/foundation.dart';

class AppConfig {
  AppConfig._();

  static const defaultChannel = 'main';
  /// Must match SIGNALING_PORT in start_signaling.bat
  static const signalingPort = 9000;

  /// STUN + TURN (TURN helps two emulators on one PC).
  static const iceServers = [
    {'urls': 'stun:stun.l.google.com:19302'},
    {'urls': 'stun:stun1.l.google.com:19302'},
    {
      'urls': [
        'turn:openrelay.metered.ca:80?transport=udp',
        'turn:openrelay.metered.ca:80?transport=tcp',
        'turn:openrelay.metered.ca:443?transport=tcp',
      ],
      'username': 'openrelayproject',
      'credential': 'openrelayproject',
    },
  ];

  /// WebSocket URL for the signaling server.
  /// Android emulator: 10.0.2.2 maps to host machine localhost.
  static String get signalingUrl {
    if (kIsWeb) {
      final host = Uri.base.host.isEmpty ? 'localhost' : Uri.base.host;
      return 'ws://$host:$signalingPort';
    }
    if (Platform.isAndroid) {
      return 'ws://10.0.2.2:$signalingPort';
    }
    return 'ws://127.0.0.1:$signalingPort';
  }
}
