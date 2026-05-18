import 'dart:convert';
import 'dart:io';

/// Standalone WebSocket signaling server for two-party WebRTC.
/// Run from the server folder (avoids Flutter build hooks):
///   cd server
///   dart run bin/signaling_server.dart
///
/// Optional port: dart run bin/signaling_server.dart 8081
/// Or: set PORT=8081 (update lib/config/app_config.dart signalingPort too).
void main(List<String> args) async {
  final port = _resolvePort(args);

  final HttpServer server;
  try {
    server = await HttpServer.bind(InternetAddress.anyIPv4, port);
  } on SocketException catch (e) {
    if (e.osError?.errorCode == 10048 || e.message.contains('Address already in use')) {
      // ignore: avoid_print
      print('Port $port is already in use.');
      // ignore: avoid_print
      print('Another signaling server may still be running.');
      // ignore: avoid_print
      print('Windows: netstat -ano | findstr :$port');
      // ignore: avoid_print
      print('Then: taskkill /PID <pid> /F');
      // ignore: avoid_print
      print('Or use another port: set PORT=8081 && dart run bin/signaling_server.dart');
      exit(1);
    }
    rethrow;
  }

  // ignore: avoid_print
  print('Signaling server listening on ws://0.0.0.0:$port');

  final rooms = <String, Map<String, WebSocket>>{};

  await for (final request in server) {
    if (!WebSocketTransformer.isUpgradeRequest(request)) {
      request.response
        ..statusCode = 200
        ..headers.contentType = ContentType.text
        ..write('WebRTC signaling server. Connect via WebSocket.')
        ..close();
      continue;
    }

    final socket = await WebSocketTransformer.upgrade(request);
    String? username;
    String? roomId;

    socket.listen(
      (dynamic raw) {
        try {
          final message = jsonDecode(raw as String) as Map<String, dynamic>;
          final type = message['type'] as String?;

          switch (type) {
            case 'join':
              username = message['username'] as String?;
              roomId = message['room'] as String? ?? 'main';
              if (username == null || username!.isEmpty) return;

              rooms.putIfAbsent(roomId!, () => {});
              final room = rooms[roomId!]!;

              // Replace stale socket when the same user re-logs in (hot restart).
              final existing = room[username!];
              if (existing != null) {
                room.remove(username);
                try {
                  existing.close();
                } catch (_) {}
              }

              room[username!] = socket;

              final peers = room.keys.where((u) => u != username).toList();
              socket.add(jsonEncode({
                'type': 'joined',
                'room': roomId,
                'username': username,
                'peers': peers,
              }));

              for (final peer in peers) {
                room[peer]?.add(jsonEncode({
                  'type': 'peer_joined',
                  'username': username,
                }));
              }
              break;

            case 'offer':
            case 'answer':
            case 'ice':
            case 'ice_restart_request':
              final to = message['to'] as String?;
              if (roomId == null || to == null) return;
              final target = rooms[roomId!]?[to];
              if (target != null) {
                message['from'] = username;
                target.add(jsonEncode(message));
              }
              break;

            case 'leave':
              _removePeer(rooms, roomId, username, socket);
              roomId = null;
              username = null;
              break;

            case 'ping':
              socket.add(jsonEncode({'type': 'pong'}));
              break;
          }
        } catch (_) {
          socket.add(jsonEncode({
            'type': 'error',
            'message': 'Invalid message',
          }));
        }
      },
      onDone: () => _removePeer(rooms, roomId, username, socket),
      onError: (_) => _removePeer(rooms, roomId, username, socket),
    );
  }
}

int _resolvePort(List<String> args) {
  if (args.isNotEmpty) {
    final fromArg = int.tryParse(args.first);
    if (fromArg != null && fromArg > 0) return fromArg;
  }
  final fromEnv = int.tryParse(Platform.environment['PORT'] ?? '');
  if (fromEnv != null && fromEnv > 0) return fromEnv;
  return 9000;
}

void _removePeer(
  Map<String, Map<String, WebSocket>> rooms,
  String? roomId,
  String? username,
  WebSocket socket,
) {
  if (roomId == null || username == null) return;
  final room = rooms[roomId];
  if (room == null) return;

  room.remove(username);
  if (room.isEmpty) {
    rooms.remove(roomId);
  } else {
    for (final peer in room.values) {
      peer.add(jsonEncode({
        'type': 'peer_left',
        'username': username,
      }));
    }
  }
}
