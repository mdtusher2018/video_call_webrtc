/**
 * webrtc_service.dart
 *
 * BUGS FIXED IN THIS VERSION:
 *
 * BUG 1 — ICE candidates arrive before remoteDescription is set
 * ──────────────────────────────────────────────────────────────
 * The callee gets ICE candidates from the initiator WHILE it is still
 * processing the offer. addCandidate() crashes / silently fails if called
 * before setRemoteDescription() is done. Fix: buffer candidates and drain
 * them only after remoteDescription is confirmed set.
 *
 * BUG 2 — Initiator creates offer BEFORE the callee has joined
 * ──────────────────────────────────────────────────────────────
 * The old code created the offer the moment onRoomJoined fired, even when
 * the initiator was alone in the room. The offer must be sent only AFTER
 * onUserJoined fires (second peer arrived). Fix: separate initialize() from
 * createAndSendOffer() — the screen controls when to send the offer.
 *
 * BUG 3 — onTrack fires but renderer never updates
 * ──────────────────────────────────────────────────────────────
 * onTrack can fire multiple times (once per track: audio, then video).
 * The first call (audio only) set remoteStream, but the video track hadn't
 * arrived yet so the renderer showed black. Fix: always update onRemoteStream
 * on every onTrack event so the renderer gets the final complete stream.
 */

import 'package:flutter_webrtc/flutter_webrtc.dart';

class WebRTCService {
  RTCPeerConnection? _peerConnection;
  MediaStream?       _localStream;
  MediaStream?       _remoteStream;

  // ── Callbacks ──
  Function(MediaStream stream)? onLocalStream;
  Function(MediaStream stream)? onRemoteStream;
  Function(RTCIceCandidate candidate)? onIceCandidate;
  Function(String state)? onConnectionStateChange;

  // BUG 1 FIX: Buffer ICE candidates until remote description is set
  final List<RTCIceCandidate> _iceCandidateBuffer = [];
  bool _remoteDescriptionSet = false;

  static const Map<String, dynamic> _iceServers = {
    'iceServers': [
      {'urls': 'stun:stun.l.google.com:19302'},
      {'urls': 'stun:stun1.l.google.com:19302'},
      {'urls': 'stun:stun2.l.google.com:19302'},
    ],
    'sdpSemantics': 'unified-plan',  // Required for modern WebRTC
  };

  // ─────────────────────────────────────────────────────────────────
  // STEP 1: initialize() — call this as soon as we know our role.
  //         Gets camera/mic and creates the peer connection.
  //         Does NOT create offer yet (that's createOffer() below).
  // ─────────────────────────────────────────────────────────────────
  Future<void> initialize() async {
    await _getUserMedia();
    await _createPeerConnection();
  }

  Future<void> _getUserMedia() async {
    _localStream = await navigator.mediaDevices.getUserMedia({
      'audio': true,
      'video': {
        'facingMode': 'user',
        'width':  {'ideal': 1280},
        'height': {'ideal': 720},
      },
    });
    onLocalStream?.call(_localStream!);
    print('🎥 Local stream acquired');
  }

  Future<void> _createPeerConnection() async {
    _peerConnection = await createPeerConnection(_iceServers);

    // Add our tracks so the remote peer receives our audio/video
    for (final track in _localStream!.getTracks()) {
      await _peerConnection!.addTrack(track, _localStream!);
    }

    // ICE candidate found — pass up to screen to send via signaling
    _peerConnection!.onIceCandidate = (RTCIceCandidate? c) {
      if (c != null && c.candidate != null && c.candidate!.isNotEmpty) {
        onIceCandidate?.call(c);
      }
    };

    // BUG 3 FIX: Called once per track. Notify UI on every call so the
    // renderer always ends up with the final complete stream.
    _peerConnection!.onTrack = (RTCTrackEvent event) {
      print('📡 onTrack: kind=${event.track.kind}, streams=${event.streams.length}');
      if (event.streams.isNotEmpty) {
        _remoteStream = event.streams[0];
        onRemoteStream?.call(_remoteStream!);
      }
    };

    _peerConnection!.onConnectionState = (RTCPeerConnectionState state) {
      print('🔗 Connection: $state');
      onConnectionStateChange?.call(state.name);
    };

    _peerConnection!.onIceConnectionState = (RTCIceConnectionState state) {
      print('🧊 ICE: $state');
    };

    _peerConnection!.onSignalingState = (RTCSignalingState state) {
      print('📶 Signaling: $state');
    };
  }

  // ─────────────────────────────────────────────────────────────────
  // STEP 2a (Initiator): Call AFTER the second peer joins.
  // Creates SDP offer and returns it to be sent via signaling.
  // ─────────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> createOffer() async {
    final offer = await _peerConnection!.createOffer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': true,
    });
    await _peerConnection!.setLocalDescription(offer);
    print('📤 Offer created & local description set');
    return offer.toMap();
  }

  // ─────────────────────────────────────────────────────────────────
  // STEP 2b (Callee): Called when offer arrives from initiator.
  // Sets remote description, creates answer, returns it for sending.
  // ─────────────────────────────────────────────────────────────────
  Future<Map<String, dynamic>> handleOffer(Map<String, dynamic> offerMap) async {
    await _peerConnection!.setRemoteDescription(
      RTCSessionDescription(offerMap['sdp'], offerMap['type']),
    );

    // BUG 1 FIX: Now that remote description is set, drain buffered ICE candidates
    await _drainIceCandidateBuffer();

    final answer = await _peerConnection!.createAnswer({
      'offerToReceiveAudio': true,
      'offerToReceiveVideo': true,
    });
    await _peerConnection!.setLocalDescription(answer);
    print('📥 Answer created & set');
    return answer.toMap();
  }

  // ─────────────────────────────────────────────────────────────────
  // STEP 3 (Initiator): Called when answer arrives from callee.
  // ─────────────────────────────────────────────────────────────────
  Future<void> handleAnswer(Map<String, dynamic> answerMap) async {
    await _peerConnection!.setRemoteDescription(
      RTCSessionDescription(answerMap['sdp'], answerMap['type']),
    );
    // BUG 1 FIX: Drain buffered ICE candidates now that remote desc is set
    await _drainIceCandidateBuffer();
    print('✅ Remote answer set');
  }

  // ─────────────────────────────────────────────────────────────────
  // ICE candidate received from remote peer via signaling
  // BUG 1 FIX: Buffer if remote description isn't set yet
  // ─────────────────────────────────────────────────────────────────
  Future<void> addIceCandidate(Map<String, dynamic> map) async {
    final candidate = RTCIceCandidate(
      map['candidate'],
      map['sdpMid'],
      map['sdpMLineIndex'],
    );

    if (_remoteDescriptionSet) {
      await _peerConnection!.addCandidate(candidate);
      print('🧊 ICE candidate added');
    } else {
      print('🧊 ICE candidate buffered (remote desc not set yet)');
      _iceCandidateBuffer.add(candidate);
    }
  }

  Future<void> _drainIceCandidateBuffer() async {
    _remoteDescriptionSet = true;
    print('🧊 Draining ${_iceCandidateBuffer.length} buffered ICE candidates');
    for (final c in _iceCandidateBuffer) {
      await _peerConnection!.addCandidate(c);
    }
    _iceCandidateBuffer.clear();
  }

  // ── Controls ──

  void toggleMic(bool enabled) {
    _localStream?.getAudioTracks().forEach((t) => t.enabled = enabled);
  }

  void toggleCamera(bool enabled) {
    _localStream?.getVideoTracks().forEach((t) => t.enabled = enabled);
  }

  Future<void> switchCamera() async {
    final track = _localStream?.getVideoTracks().firstOrNull;
    if (track != null) await Helper.switchCamera(track);
  }

  Future<void> dispose() async {
    _iceCandidateBuffer.clear();
    _remoteDescriptionSet = false;
    _localStream?.getTracks().forEach((t) => t.stop());
    await _localStream?.dispose();
    await _remoteStream?.dispose();
    await _peerConnection?.close();
    _peerConnection = null;
    _localStream    = null;
    _remoteStream   = null;
  }
}