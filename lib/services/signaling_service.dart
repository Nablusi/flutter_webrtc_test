import 'dart:async';
import 'dart:convert';

import 'package:flutter/foundation.dart';
import 'package:web_socket_channel/io.dart';
import 'package:web_socket_channel/web_socket_channel.dart';

typedef SignalingCallback = void Function(Map<String, dynamic> message);

class SignalingService {
  WebSocketChannel? _channel;
  StreamSubscription? _subscription;
  Timer? _pingTimer;
  SignalingCallback? onMessage;
  VoidCallback? onDisconnected;

  bool get isConnected => _channel != null;

  Future<void> connect(String url) async {
    await disconnect();

    try {
      if (kIsWeb) {
        _channel = WebSocketChannel.connect(Uri.parse(url));
      } else {
        final channel = IOWebSocketChannel.connect(Uri.parse(url));
        await channel.ready.timeout(
          const Duration(seconds: 8),
          onTimeout: () => throw TimeoutException(
            'Signaling server not reachable at $url',
          ),
        );
        _channel = channel;
      }

      _subscription = _channel!.stream.listen(
        (dynamic data) {
          try {
            final message =
                jsonDecode(data as String) as Map<String, dynamic>;
            if (message['type'] == 'pong') return;
            onMessage?.call(message);
          } catch (_) {}
        },
        onDone: () {
          _stopPing();
          _channel = null;
          onDisconnected?.call();
        },
        onError: (_) {
          _stopPing();
          _channel = null;
          onDisconnected?.call();
        },
      );

      _startPing();
    } catch (e) {
      await disconnect();
      rethrow;
    }
  }

  void _startPing() {
    _pingTimer?.cancel();
    _pingTimer = Timer.periodic(const Duration(seconds: 15), (_) {
      send({'type': 'ping'});
    });
  }

  void _stopPing() {
    _pingTimer?.cancel();
    _pingTimer = null;
  }

  void send(Map<String, dynamic> message) {
    if (_channel == null) return;
    _channel!.sink.add(jsonEncode(message));
  }

  void join({required String username, required String room}) {
    send({'type': 'join', 'username': username, 'room': room});
  }

  void sendOffer({
    required String to,
    required Map<String, dynamic> sdp,
  }) {
    send({'type': 'offer', 'to': to, 'sdp': sdp});
  }

  void sendAnswer({
    required String to,
    required Map<String, dynamic> sdp,
  }) {
    send({'type': 'answer', 'to': to, 'sdp': sdp});
  }

  void sendIceCandidate({
    required String to,
    required Map<String, dynamic> candidate,
  }) {
    send({'type': 'ice', 'to': to, 'candidate': candidate});
  }

  void sendIceRestartRequest({required String to}) {
    send({'type': 'ice_restart_request', 'to': to});
  }

  Future<void> leave() async {
    if (_channel == null) return;
    send({'type': 'leave'});
    await Future<void>.delayed(const Duration(milliseconds: 80));
  }

  Future<void> disconnect() async {
    _stopPing();
    await _subscription?.cancel();
    _subscription = null;
    try {
      await _channel?.sink.close();
    } catch (_) {}
    _channel = null;
  }
}
