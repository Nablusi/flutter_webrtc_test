import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';

import '../config/app_config.dart';
import '../services/signaling_service.dart';
import '../services/webrtc_service.dart';
import 'login_page.dart';

class ChannelPage extends StatefulWidget {
  const ChannelPage({super.key, required this.username});

  final String username;

  @override
  State<ChannelPage> createState() => _ChannelPageState();
}

class _ChannelPageState extends State<ChannelPage> {
  late final SignalingService _signaling;
  late final WebRtcService _webrtc;
  bool _loggingOut = false;

  @override
  void initState() {
    super.initState();
    _signaling = SignalingService();
    _webrtc = WebRtcService(signaling: _signaling);
    _webrtc.addListener(_onWebRtcUpdate);
    _connect();
  }

  Future<void> _connect() async {
    await _webrtc.initializeRenderer();
    await _webrtc.joinChannel(
      username: widget.username,
      room: AppConfig.defaultChannel,
      signalingUrl: AppConfig.signalingUrl,
    );
    if (mounted) setState(() {});
  }

  void _onWebRtcUpdate() {
    if (mounted) setState(() {});
  }

  Future<void> _logout() async {
    if (_loggingOut) return;
    _loggingOut = true;

    await _shutdown();

    if (!mounted) return;
    Navigator.of(context).pushAndRemoveUntil(
      MaterialPageRoute(builder: (_) => const LoginPage()),
      (_) => false,
    );
  }

  Future<void> _shutdown() async {
    _webrtc.removeListener(_onWebRtcUpdate);
    await _webrtc.leaveChannel();
    await _webrtc.disposeResources();
  }

  @override
  void dispose() {
    if (!_loggingOut) {
      _shutdown();
    }
    super.dispose();
  }

  String _statusLabel() {
    switch (_webrtc.status) {
      case CallStatus.idle:
        return 'Idle';
      case CallStatus.connecting:
        return 'Connecting to server…';
      case CallStatus.waitingForPeer:
        return 'Waiting for the other user…';
      case CallStatus.preparingMedia:
        return 'Opening microphone…';
      case CallStatus.negotiating:
        if (_webrtc.statusHint != null) return _webrtc.statusHint!;
        return _webrtc.peerUsername != null
            ? 'Connecting voice with ${_webrtc.peerUsername}…'
            : 'Setting up voice call…';
      case CallStatus.connected:
        if (_webrtc.voiceReady) {
          return _webrtc.peerUsername != null
              ? 'Voice ready — ${_webrtc.peerUsername}'
              : 'Voice ready';
        }
        return _webrtc.peerUsername != null
            ? 'In call with ${_webrtc.peerUsername}'
            : 'In call';
      case CallStatus.disconnected:
        return 'Disconnected';
    }
  }

  Color _statusColor(BuildContext context) {
    switch (_webrtc.status) {
      case CallStatus.connected:
        return Colors.green;
      case CallStatus.waitingForPeer:
        return Colors.orange;
      case CallStatus.preparingMedia:
      case CallStatus.negotiating:
        return Colors.blue;
      case CallStatus.disconnected:
        return Theme.of(context).colorScheme.error;
      default:
        return Theme.of(context).colorScheme.primary;
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final canTalk = _webrtc.canUseMic;

    return PopScope(
      canPop: false,
      onPopInvokedWithResult: (didPop, _) async {
        if (didPop) return;
        await _logout();
      },
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Channel'),
          actions: [
            IconButton(
              icon: const Icon(Icons.logout),
              tooltip: 'Sign out',
              onPressed: _loggingOut ? null : _logout,
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  children: [
                    CircleAvatar(
                      radius: 40,
                      child: Text(
                        widget.username[0].toUpperCase(),
                        style: theme.textTheme.headlineMedium,
                      ),
                    ),
                    const SizedBox(height: 12),
                    Text(
                      widget.username,
                      style: theme.textTheme.titleLarge,
                    ),
                    const SizedBox(height: 4),
                    Text(
                      'Room: ${AppConfig.defaultChannel}',
                      style: theme.textTheme.bodyMedium?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                    const SizedBox(height: 8),
                    Text(
                      AppConfig.signalingUrl,
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 24),
                    Row(
                      mainAxisAlignment: MainAxisAlignment.center,
                      children: [
                        Container(
                          width: 10,
                          height: 10,
                          decoration: BoxDecoration(
                            color: _statusColor(context),
                            shape: BoxShape.circle,
                          ),
                        ),
                        const SizedBox(width: 8),
                        Flexible(child: Text(_statusLabel())),
                      ],
                    ),
                    if (_webrtc.error != null) ...[
                      const SizedBox(height: 16),
                      Text(
                        _webrtc.error!,
                        textAlign: TextAlign.center,
                        style: TextStyle(color: theme.colorScheme.error),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: 1,
                      height: 1,
                      child: RTCVideoView(
                        _webrtc.remoteRenderer,
                        objectFit: RTCVideoViewObjectFit
                            .RTCVideoViewObjectFitCover,
                      ),
                    ),
                    const Spacer(),
                    Text(
                      canTalk
                          ? (_webrtc.voiceReady
                              ? 'Hold the button to talk'
                              : 'Hold the button to talk (audio still connecting)')
                          : 'Sign in as the other test user on the second emulator',
                      textAlign: TextAlign.center,
                      style: theme.textTheme.bodyLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      'Release to mute',
                      style: theme.textTheme.bodySmall?.copyWith(
                        color: theme.colorScheme.onSurfaceVariant,
                      ),
                    ),
                  ],
                ),
              ),
            ),
            Padding(
              padding: const EdgeInsets.fromLTRB(24, 0, 24, 48),
              child: GestureDetector(
                behavior: HitTestBehavior.opaque,
                onTapDown: canTalk ? (_) => _webrtc.startTalking() : null,
                onTapUp: canTalk ? (_) => _webrtc.stopTalking() : null,
                onTapCancel: canTalk ? () => _webrtc.stopTalking() : null,
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 150),
                  width: 120,
                  height: 120,
                  decoration: BoxDecoration(
                    shape: BoxShape.circle,
                    color: _webrtc.isTalking
                        ? theme.colorScheme.primary
                        : (canTalk
                            ? theme.colorScheme.primaryContainer
                            : theme.colorScheme.surfaceContainerHighest),
                    boxShadow: _webrtc.isTalking
                        ? [
                            BoxShadow(
                              color: theme.colorScheme.primary.withValues(
                                alpha: 0.4,
                              ),
                              blurRadius: 24,
                              spreadRadius: 4,
                            ),
                          ]
                        : null,
                  ),
                  child: Icon(
                    _webrtc.isTalking ? Icons.mic : Icons.mic_none,
                    size: 56,
                    color: _webrtc.isTalking
                        ? theme.colorScheme.onPrimary
                        : theme.colorScheme.onPrimaryContainer,
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}
