import 'dart:async';

import 'package:flutter/foundation.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:permission_handler/permission_handler.dart';

import '../config/app_config.dart';
import 'signaling_service.dart';

enum CallStatus {
  idle,
  connecting,
  waitingForPeer,
  preparingMedia,
  negotiating,
  connected,
  disconnected,
}

class WebRtcService extends ChangeNotifier {
  WebRtcService({required SignalingService signaling})
      : _signaling = signaling {
    _signaling.onMessage = _onSignalingMessage;
    _signaling.onDisconnected = _onSignalingDisconnected;
  }

  final SignalingService _signaling;

  RTCPeerConnection? _peerConnection;
  MediaStream? _localStream;
  final RTCVideoRenderer remoteRenderer = RTCVideoRenderer();

  String? _username;
  String? _peerUsername;
  String? _signalingUrl;
  CallStatus _status = CallStatus.idle;
  bool _isTalking = false;
  bool _hasLeft = false;
  bool _sessionStarting = false;
  bool _voiceLinkUp = false;
  String? _error;
  String? _statusHint;
  final List<RTCIceCandidate> _pendingIceCandidates = [];
  final List<Map<String, dynamic>> _pendingOffers = [];
  bool _remoteDescriptionSet = false;
  int _iceRestartAttempts = 0;
  Timer? _iceRecoveryTimer;
  Timer? _voiceLinkTimeout;

  static const _maxIceRestarts = 3;
  static const _voiceLinkTimeoutSec = 90;

  CallStatus get status => _status;
  bool get isTalking => _isTalking;
  String? get error => _error;
  String? get statusHint => _statusHint;
  String? get peerUsername => _peerUsername;
  String? get signalingUrl => _signalingUrl;
  bool get voiceReady => _voiceLinkUp;

  /// Mic is usable once both users are in the call (do not wait for ICE).
  bool get canUseMic =>
      !_hasLeft &&
      _peerUsername != null &&
      _localStream != null &&
      (_status == CallStatus.negotiating ||
          _status == CallStatus.connected);

  Map<String, dynamic> get _peerConfig => {
        'iceServers': AppConfig.iceServers,
        'sdpSemantics': 'unified-plan',
        'iceCandidatePoolSize': 10,
      };

  Future<void> initializeRenderer() async {
    await remoteRenderer.initialize();
  }

  Future<void> joinChannel({
    required String username,
    String room = 'main',
    required String signalingUrl,
  }) async {
    if (_hasLeft) return;

    _username = username;
    _signalingUrl = signalingUrl;
    _error = null;
    _statusHint = null;
    _setStatus(CallStatus.connecting);

    final micGranted = await _requestMicrophone();
    if (_hasLeft) return;
    if (!micGranted) {
      _error = 'Microphone permission is required';
      _setStatus(CallStatus.idle);
      return;
    }

    try {
      await _signaling.connect(signalingUrl);
      if (_hasLeft) return;
      _signaling.join(username: username, room: room);
    } catch (e) {
      _error =
          'Cannot reach signaling server.\n'
          'URL: $signalingUrl\n'
          'Start start_signaling.bat and check the port matches app_config.dart.\n'
          '$e';
      _setStatus(CallStatus.disconnected);
    }
  }

  void _onSignalingDisconnected() {
    if (_hasLeft) return;
    _voiceLinkUp = false;
    _error = 'Lost connection to signaling server';
    _setStatus(CallStatus.disconnected);
  }

  Future<bool> _requestMicrophone() async {
    final status = await Permission.microphone.request();
    return status.isGranted;
  }

  Future<void> _ensureLocalStream() async {
    if (_localStream != null) return;

    _localStream = await navigator.mediaDevices
        .getUserMedia({'audio': true, 'video': false})
        .timeout(
          const Duration(seconds: 20),
          onTimeout: () => throw TimeoutException(
            'Microphone timed out. Close the other app using the mic and retry.',
          ),
        );

    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = false;
    }
  }

  Future<void> _setLocalTransmitMuted(bool muted) async {
    if (_localStream == null) return;
    for (final track in _localStream!.getAudioTracks()) {
      track.enabled = !muted;
    }
  }

  Future<void> startTalking() async {
    if (!canUseMic || _isTalking) return;
    _isTalking = true;
    await _setLocalTransmitMuted(false);
    notifyListeners();
  }

  Future<void> stopTalking() async {
    if (!_isTalking || _localStream == null) return;
    _isTalking = false;
    await _setLocalTransmitMuted(true);
    notifyListeners();
  }

  Future<void> _onSignalingMessage(Map<String, dynamic> message) async {
    if (_hasLeft) return;

    final type = message['type'] as String?;

    switch (type) {
      case 'joined':
        final peers = (message['peers'] as List<dynamic>?) ?? [];
        if (peers.isEmpty) {
          _setStatus(CallStatus.waitingForPeer);
        } else {
          _peerUsername = peers.first as String;
          await _beginPeerSession();
        }
        break;

      case 'peer_joined':
        _peerUsername = message['username'] as String?;
        await _beginPeerSession();
        break;

      case 'peer_left':
        _peerUsername = null;
        _voiceLinkUp = false;
        _sessionStarting = false;
        _remoteDescriptionSet = false;
        _pendingIceCandidates.clear();
        _pendingOffers.clear();
        await _closePeerConnection();
        _setStatus(CallStatus.waitingForPeer);
        break;

      case 'offer':
        final from = message['from'] as String?;
        final sdp = message['sdp'] as Map<String, dynamic>?;
        if (from == null || sdp == null) return;
        _peerUsername = from;

        if (_sessionStarting || _peerConnection == null) {
          _pendingOffers.add(message);
          if (!_sessionStarting) {
            await _beginPeerSession();
          }
          return;
        }

        if (_remoteDescriptionSet) {
          await _handleRenegotiationOffer(sdp, from);
        } else {
          await _handleOffer(sdp, from);
        }
        break;

      case 'answer':
        final sdp = message['sdp'] as Map<String, dynamic>?;
        if (sdp != null && _peerConnection != null) {
          await _peerConnection!.setRemoteDescription(
            RTCSessionDescription(sdp['sdp'] as String, sdp['type'] as String),
          );
          _remoteDescriptionSet = true;
          await _flushPendingIceCandidates();
          _markInCall();
          await _setLocalTransmitMuted(true);
        }
        break;

      case 'ice':
        await _addRemoteIceCandidate(
          message['candidate'] as Map<String, dynamic>?,
        );
        break;

      case 'ice_restart_request':
        if (_shouldInitiateCall()) {
          await _recoverIceConnection();
        }
        break;

      case 'error':
        _error = message['message'] as String? ?? 'Signaling error';
        if (_status == CallStatus.connecting) {
          _setStatus(CallStatus.disconnected);
        } else {
          notifyListeners();
        }
        break;
    }
  }

  Future<void> _beginPeerSession() async {
    if (_peerUsername == null || _sessionStarting || _hasLeft) return;
    if (_peerConnection != null) return;

    _sessionStarting = true;
    _voiceLinkUp = false;
    _setStatus(CallStatus.preparingMedia);

    try {
      await _ensureLocalStream();
      if (_hasLeft) return;

      await _createPeerConnection();
      if (_hasLeft) return;

      await _processPendingOffers();

      if (_peerConnection != null && _shouldInitiateCall()) {
        await _createOffer();
      } else if (_peerConnection != null) {
        _statusHint = 'Waiting for voice offer from $_peerUsername…';
        _setStatus(CallStatus.negotiating);
      }
    } catch (e) {
      _error = e.toString();
      await _closePeerConnection();
      _setStatus(CallStatus.waitingForPeer);
    } finally {
      _sessionStarting = false;
    }
  }

  Future<void> _processPendingOffers() async {
    if (_pendingOffers.isEmpty || _peerConnection == null) return;

    final pending = List<Map<String, dynamic>>.from(_pendingOffers);
    _pendingOffers.clear();

    for (final message in pending) {
      final from = message['from'] as String?;
      final sdp = message['sdp'] as Map<String, dynamic>?;
      if (from == null || sdp == null) continue;
      _peerUsername = from;
      await _handleOffer(sdp, from);
    }
  }

  bool _shouldInitiateCall() {
    if (_username == null || _peerUsername == null) return false;
    return _username!.compareTo(_peerUsername!) < 0;
  }

  Future<void> _createPeerConnection() async {
    if (_peerConnection != null) return;

    _remoteDescriptionSet = false;
    _voiceLinkUp = false;
    _pendingIceCandidates.clear();

    _peerConnection = await createPeerConnection(_peerConfig);

    _peerConnection!.onIceCandidate = (candidate) {
      if (_peerUsername != null && candidate.candidate != null) {
        _signaling.sendIceCandidate(
          to: _peerUsername!,
          candidate: candidate.toMap(),
        );
      }
    };

    _peerConnection!.onTrack = (event) {
      if (event.streams.isNotEmpty) {
        remoteRenderer.srcObject = event.streams.first;
        notifyListeners();
      }
    };

    _peerConnection!.onIceConnectionState = (state) {
      if (_hasLeft) return;

      switch (state) {
        case RTCIceConnectionState.RTCIceConnectionStateConnected:
        case RTCIceConnectionState.RTCIceConnectionStateCompleted:
          _iceRecoveryTimer?.cancel();
          _cancelVoiceLinkTimeout();
          _iceRestartAttempts = 0;
          _voiceLinkUp = true;
          _statusHint = null;
          _error = null;
          _setStatus(CallStatus.connected);
          break;
        case RTCIceConnectionState.RTCIceConnectionStateChecking:
          _voiceLinkUp = false;
          _statusHint = 'Establishing voice link…';
          if (_status != CallStatus.connected) {
            _setStatus(CallStatus.negotiating);
          } else {
            notifyListeners();
          }
          break;
        case RTCIceConnectionState.RTCIceConnectionStateDisconnected:
          _voiceLinkUp = false;
          _scheduleIceRecovery();
          break;
        case RTCIceConnectionState.RTCIceConnectionStateFailed:
          _voiceLinkUp = false;
          unawaited(_handleIceFailure());
          break;
        default:
          break;
      }
    };

    if (_localStream != null) {
      for (final track in _localStream!.getTracks()) {
        await _peerConnection!.addTrack(track, _localStream!);
      }
    }

    await _configureAudioOutput();
  }

  void _scheduleIceRecovery() {
    _iceRecoveryTimer?.cancel();
    _statusHint = 'Voice reconnecting…';
    notifyListeners();
    _iceRecoveryTimer = Timer(const Duration(seconds: 8), () {
      if (_hasLeft || _voiceLinkUp) return;
      unawaited(_handleIceFailure());
    });
  }

  Future<void> _handleIceFailure() async {
    if (_hasLeft || _peerUsername == null || _peerConnection == null) return;

    if (_iceRestartAttempts >= _maxIceRestarts) {
      _error =
          'Voice link failed. Use two emulators with internet, or test with '
          'one emulator + one phone on the same Wi‑Fi.';
      _statusHint = null;
      _setStatus(CallStatus.disconnected);
      return;
    }

    if (_shouldInitiateCall()) {
      await _recoverIceConnection();
    } else {
      _statusHint = 'Voice reconnecting…';
      notifyListeners();
      _signaling.sendIceRestartRequest(to: _peerUsername!);
    }
  }

  Future<void> _recoverIceConnection() async {
    if (_hasLeft || _peerUsername == null || _peerConnection == null) return;

    _iceRestartAttempts++;
    _statusHint = 'Reconnecting voice…';
    _setStatus(CallStatus.negotiating);
    notifyListeners();

    try {
      await _peerConnection!.restartIce();
      final offer = await _peerConnection!.createOffer({'iceRestart': true});
      await _peerConnection!.setLocalDescription(offer);
      _signaling.sendOffer(to: _peerUsername!, sdp: offer.toMap());
    } catch (e) {
      _error = 'Reconnect failed: $e';
      _statusHint = null;
      _setStatus(CallStatus.disconnected);
    }
  }

  Future<void> _configureAudioOutput() async {
    if (kIsWeb) return;
    try {
      await Helper.setSpeakerphoneOn(true);
    } catch (_) {}
  }

  void _startVoiceLinkTimeout() {
    _cancelVoiceLinkTimeout();
    _voiceLinkTimeout = Timer(const Duration(seconds: _voiceLinkTimeoutSec), () {
      if (_hasLeft || _voiceLinkUp) return;
      _statusHint =
          'Audio path slow — you can still hold the mic. '
          'Check internet on both devices.';
      notifyListeners();
    });
  }

  void _cancelVoiceLinkTimeout() {
    _voiceLinkTimeout?.cancel();
    _voiceLinkTimeout = null;
  }

  Future<void> _createOffer() async {
    if (_peerConnection == null || _peerUsername == null) return;
    _statusHint = 'Starting voice call…';
    _setStatus(CallStatus.negotiating);
    _startVoiceLinkTimeout();

    final offer = await _peerConnection!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': false,
    });
    await _peerConnection!.setLocalDescription(offer);
    _signaling.sendOffer(to: _peerUsername!, sdp: offer.toMap());
  }

  Future<void> _handleOffer(
    Map<String, dynamic> sdpMap,
    String from,
  ) async {
    if (_peerConnection == null) {
      await _beginPeerSession();
      if (_peerConnection == null) return;
    }

    _statusHint = 'Answering voice call…';
    _setStatus(CallStatus.negotiating);
    _startVoiceLinkTimeout();
    await _peerConnection!.setRemoteDescription(
      RTCSessionDescription(sdpMap['sdp'] as String, sdpMap['type'] as String),
    );
    _remoteDescriptionSet = true;
    await _flushPendingIceCandidates();

    final answer = await _peerConnection!.createAnswer();
    await _peerConnection!.setLocalDescription(answer);
    _signaling.sendAnswer(to: from, sdp: answer.toMap());
    _markInCall();
    await _setLocalTransmitMuted(true);
  }

  void _markInCall() {
    if (_peerUsername == null) return;
    _statusHint = _voiceLinkUp
        ? null
        : 'Hold the mic to talk (audio path still connecting)';
    _setStatus(CallStatus.connected);
  }

  Future<void> _handleRenegotiationOffer(
    Map<String, dynamic> sdpMap,
    String from,
  ) async {
    if (_peerConnection == null) return;

    _statusHint = 'Reconnecting voice…';
    notifyListeners();
    await _peerConnection!.setRemoteDescription(
      RTCSessionDescription(sdpMap['sdp'] as String, sdpMap['type'] as String),
    );
    final answer = await _peerConnection!.createAnswer();
    await _peerConnection!.setLocalDescription(answer);
    _signaling.sendAnswer(to: from, sdp: answer.toMap());
  }

  Future<void> _addRemoteIceCandidate(
    Map<String, dynamic>? candidateMap,
  ) async {
    if (candidateMap == null) return;

    final candidate = RTCIceCandidate(
      candidateMap['candidate'] as String?,
      candidateMap['sdpMid'] as String?,
      candidateMap['sdpMLineIndex'] as int?,
    );

    if (_peerConnection == null || !_remoteDescriptionSet) {
      _pendingIceCandidates.add(candidate);
      return;
    }

    await _peerConnection!.addCandidate(candidate);
  }

  Future<void> _flushPendingIceCandidates() async {
    if (_peerConnection == null) return;
    for (final candidate in _pendingIceCandidates) {
      await _peerConnection!.addCandidate(candidate);
    }
    _pendingIceCandidates.clear();
  }

  Future<void> _closePeerConnection() async {
    _iceRecoveryTimer?.cancel();
    _cancelVoiceLinkTimeout();
    _iceRestartAttempts = 0;
    _voiceLinkUp = false;
    await _peerConnection?.close();
    _peerConnection = null;
    remoteRenderer.srcObject = null;
    _remoteDescriptionSet = false;
    _pendingIceCandidates.clear();
    _pendingOffers.clear();
  }

  void _setStatus(CallStatus status) {
    _status = status;
    notifyListeners();
  }

  Future<void> leaveChannel() async {
    if (_hasLeft) return;
    _hasLeft = true;

    _iceRecoveryTimer?.cancel();
    _cancelVoiceLinkTimeout();
    await stopTalking();
    _signaling.onMessage = null;
    _signaling.onDisconnected = null;

    await _signaling.leave();
    await _closePeerConnection();
    await _localStream?.dispose();
    _localStream = null;
    await _signaling.disconnect();

    _peerUsername = null;
    _username = null;
    _sessionStarting = false;
    _statusHint = null;
    _setStatus(CallStatus.idle);
  }

  Future<void> disposeResources() async {
    await remoteRenderer.dispose();
  }
}
