/**
 * call_screen.dart
 *
 * FIXED CALL FLOW:
 *
 * INITIATOR (first person in room):
 *   join-room → onRoomJoined(isInitiator=true)
 *     → initialize WebRTC (get camera, create peer connection)
 *     → wait... (show "waiting for peer")
 *   onUserJoined fires (second person arrived)
 *     → NOW create & send offer   ← KEY FIX: offer sent here, not on room join
 *   onAnswer arrives
 *     → handleAnswer() → setRemoteDescription → drain ICE buffer
 *   onTrack fires → remote video shows  ✅
 *
 * CALLEE (second person in room):
 *   join-room → onRoomJoined(isInitiator=false)
 *     → initialize WebRTC (get camera, create peer connection)
 *   onOffer arrives
 *     → handleOffer() → setRemoteDescription → drain ICE buffer → createAnswer
 *     → sendAnswer
 *   onTrack fires → remote video shows  ✅
 */

import 'package:flutter/material.dart';
import 'package:flutter_webrtc/flutter_webrtc.dart';
import 'package:vedio_call/home_screen.dart';
import 'signaling_service.dart';
import 'webrtc_service.dart';

class CallScreen extends StatefulWidget {
  final String roomId;
  const CallScreen({super.key, required this.roomId});

  @override
  State<CallScreen> createState() => _CallScreenState();
}

class _CallScreenState extends State<CallScreen> {
  // ⚠️  ws:// not http://  |  Use your PC's LAN IP for physical device
  static const String _serverUrl = 'ws://192.168.43.192:3000';

  final SignalingService _signalingService = SignalingService();
  final WebRTCService    _webRTCService    = WebRTCService();

  final RTCVideoRenderer _localRenderer  = RTCVideoRenderer();
  final RTCVideoRenderer _remoteRenderer = RTCVideoRenderer();

  bool   _inCall        = false;
  bool   _micEnabled    = true;
  bool   _cameraEnabled = true;
  String _statusMessage = 'Connecting...';
  String? _roomId;
  bool   _isInitiator   = false;
  bool   _webrtcReady   = false; // true once initialize() completes

  @override
  void initState() {
    super.initState();
    _initialize();
  }

  Future<void> _initialize() async {
    await _localRenderer.initialize();
    await _remoteRenderer.initialize();

    _setupWebRTCCallbacks(); // set callbacks BEFORE initialize
    _setupSignalingCallbacks();

    await _signalingService.connect(_serverUrl);
    _signalingService.joinRoom(widget.roomId);
  }

  // ─────────────────────────────────────────────────────────────
  // WebRTC callbacks — wired up before any WebRTC calls happen
  // ─────────────────────────────────────────────────────────────
  void _setupWebRTCCallbacks() {
    _webRTCService.onLocalStream = (MediaStream stream) {
      if (!mounted) return;
      setState(() => _localRenderer.srcObject = stream);
      print('🎥 Local stream → renderer');
    };

    _webRTCService.onRemoteStream = (MediaStream stream) {
      if (!mounted) return;
      print('📡 Remote stream → renderer (tracks: ${stream.getTracks().length})');
      setState(() {
        _remoteRenderer.srcObject = stream;
        _inCall        = true;
        _statusMessage = '🟢 In call';
      });
    };

    _webRTCService.onIceCandidate = (RTCIceCandidate candidate) {
      if (_roomId != null) {
        _signalingService.sendIceCandidate(_roomId!, candidate.toMap());
      }
    };

    _webRTCService.onConnectionStateChange = (String state) {
      if (!mounted) return;
      print('🔗 Conn state: $state');
      if (state == 'connected') {
        setState(() => _statusMessage = '🟢 In call');
      } else if (state == 'disconnected' || state == 'failed') {
        setState(() => _statusMessage = '🔴 Connection lost');
      }
    };
  }

  // ─────────────────────────────────────────────────────────────
  // Signaling callbacks
  // ─────────────────────────────────────────────────────────────
  void _setupSignalingCallbacks() {

    // ── We joined a room ──
    _signalingService.onRoomJoined = (bool isInitiator, String roomId) async {
      _roomId      = roomId;
      _isInitiator = isInitiator;

      setState(() => _statusMessage = isInitiator
          ? '⏳ Waiting for peer...'
          : '⏳ Joining call...');

      // Initialize WebRTC for both roles (get camera, create peer connection)
      await _webRTCService.initialize();
      _webrtcReady = true;
      print('✅ WebRTC initialized (isInitiator=$isInitiator)');

      // Callee: offer hasn't arrived yet — just wait
      // Initiator: also wait — offer is sent when second peer joins (onUserJoined)
    };

    // ── Second peer joined our room (initiator only) ──
    // BUG 2 FIX: Create offer HERE, not at room join time
    _signalingService.onUserJoined = (String userId) async {
      setState(() => _statusMessage = '🤝 Peer joined! Connecting...');

      if (_isInitiator && _webrtcReady) {
        print('📤 Creating offer for peer $userId');
        final offer = await _webRTCService.createOffer();
        _signalingService.sendOffer(_roomId!, offer);
        setState(() => _statusMessage = '📤 Offer sent...');
      }
    };

    // ── Offer received (callee only) ──
    _signalingService.onOffer = (dynamic offer, String from) async {
      if (!_webrtcReady) {
        print('⚠️  Offer arrived before WebRTC ready — waiting...');
        // Wait for initialization
        while (!_webrtcReady) {
          await Future.delayed(const Duration(milliseconds: 100));
        }
      }
      print('📥 Handling offer from $from');
      setState(() => _statusMessage = '📥 Offer received...');
      final answer = await _webRTCService.handleOffer(
        Map<String, dynamic>.from(offer as Map),
      );
      _signalingService.sendAnswer(_roomId!, answer);
      setState(() => _statusMessage = '📤 Answer sent...');
    };

    // ── Answer received (initiator only) ──
    _signalingService.onAnswer = (dynamic answer, String from) async {
      print('📥 Handling answer from $from');
      await _webRTCService.handleAnswer(
        Map<String, dynamic>.from(answer as Map),
      );
    };

    // ── ICE candidate received ──
    _signalingService.onIceCandidate = (dynamic candidate, String from) async {
      await _webRTCService.addIceCandidate(
        Map<String, dynamic>.from(candidate as Map),
      );
    };

    // ── Peer left ──
    _signalingService.onUserLeft = (String userId) {
      if (!mounted) return;
      setState(() {
        _inCall        = false;
        _statusMessage = '👋 Peer disconnected';
        _remoteRenderer.srcObject = null;
      });
      _showPeerLeftDialog();
    };

    // ── Room full ──
    _signalingService.onRoomFull = () {
      if (!mounted) return;
      setState(() => _statusMessage = '❌ Room full');
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text('Room is full (max 2 people)'),
          backgroundColor: Colors.red,
        ),
      );
    };

    _signalingService.onError = (String err) {
      if (!mounted) return;
      setState(() => _statusMessage = '🔴 Server error: $err');
    };
  }

  void _showPeerLeftDialog() {
    showDialog(
      context: context,
      builder: (ctx) => AlertDialog(
        backgroundColor: const Color(0xFF1A2035),
        title: const Text('Call Ended', style: TextStyle(color: Colors.white)),
        content: const Text('The other person has left.',
            style: TextStyle(color: Colors.white70)),
        actions: [
          TextButton(
            onPressed: () { Navigator.of(ctx).pop(); Navigator.of(context).pop(); },
            child: const Text('OK', style: TextStyle(color: Color(0xFF4F8EF7))),
          ),
        ],
      ),
    );
  }

  void _endCall() {
    if (_roomId != null) _signalingService.leaveRoom(_roomId!);
    Navigator.of(context).pop();
  }

  @override
  void dispose() {
    _signalingService.dispose();
    _webRTCService.dispose();
    _localRenderer.dispose();
    _remoteRenderer.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      backgroundColor: Colors.black,
      body: Stack(
        children: [



          // ── Remote video (full screen) ──
          Positioned.fill(
            child: _inCall
                ? RTCVideoView(
                    _remoteRenderer,
                    objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                  )
                : _WaitingScreen(message: _statusMessage, roomId: widget.roomId),
          ),
 Positioned(
  top: 100,left: 0,right: 0,
   child: Container(width: 80,height: 80,
     child: _CtrlBtn(
                      icon: Icons.home,
                      color: _micEnabled ? Colors.white24 : Colors.red,
                      onTap: () {
                       Navigator.push(context, MaterialPageRoute(builder: (context) => HomeScreen(),));
                      },
                    ),
   ),
 ),
          // ── Local video (picture-in-picture, top right) ──
          Positioned(
            top: 56, right: 16,
            width: 110, height: 150,
            child: ClipRRect(
              borderRadius: BorderRadius.circular(12),
              child: _cameraEnabled
                  ? RTCVideoView(
                      _localRenderer,
                      mirror: true,
                      objectFit: RTCVideoViewObjectFit.RTCVideoViewObjectFitCover,
                    )
                  : Container(
                      color: const Color(0xFF1A2035),
                      child: const Icon(Icons.videocam_off, color: Colors.white54),
                    ),
            ),
          ),

          // ── Room ID badge (top left) ──
          Positioned(
            top: 56, left: 16,
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              decoration: BoxDecoration(
                color: Colors.black54,
                borderRadius: BorderRadius.circular(20),
              ),
              child: Text(
                'Room: ${widget.roomId}',
                style: const TextStyle(color: Colors.white, fontSize: 12),
              ),
            ),
          ),

          // ── Status badge (bottom of screen, above controls) ──
          if (_inCall)
            Positioned(
              bottom: 120, left: 0, right: 0,
              child: Center(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 6),
                  decoration: BoxDecoration(
                    color: Colors.black45,
                    borderRadius: BorderRadius.circular(20),
                  ),
                  child: Text(_statusMessage,
                      style: const TextStyle(color: Colors.white70, fontSize: 12)),
                ),
              ),
            ),

          // ── Control bar ──
          Positioned(
            bottom: 40, left: 0, right: 0,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                _CtrlBtn(
                  icon: _micEnabled ? Icons.mic : Icons.mic_off,
                  color: _micEnabled ? Colors.white24 : Colors.red,
                  onTap: () {
                    setState(() => _micEnabled = !_micEnabled);
                    _webRTCService.toggleMic(_micEnabled);
                  },
                ),
                _CtrlBtn(
                  icon: Icons.call_end,
                  color: Colors.red,
                  size: 64,
                  onTap: _endCall,
                ),
                _CtrlBtn(
                  icon: _cameraEnabled ? Icons.videocam : Icons.videocam_off,
                  color: _cameraEnabled ? Colors.white24 : Colors.red,
                  onTap: () {
                    setState(() => _cameraEnabled = !_cameraEnabled);
                    _webRTCService.toggleCamera(_cameraEnabled);
                  },
                ),
                _CtrlBtn(
                  icon: Icons.flip_camera_ios,
                  color: Colors.white24,
                  onTap: () => _webRTCService.switchCamera(),
                ),
              ],
            ),
          ),
        ],
      ),
    );
  }
}

// ── Waiting / connecting screen ──
class _WaitingScreen extends StatelessWidget {
  final String message;
  final String roomId;
  const _WaitingScreen({required this.message, required this.roomId});

  @override
  Widget build(BuildContext context) {
    return Container(
      color: const Color(0xFF0A0E1A),
      child: Column(
        mainAxisAlignment: MainAxisAlignment.center,
        children: [
          const CircularProgressIndicator(color: Color(0xFF4F8EF7)),
          const SizedBox(height: 24),
          Text(message,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white70, fontSize: 16)),
          const SizedBox(height: 16),
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
            decoration: BoxDecoration(
              color: const Color(0xFF1A2035),
              borderRadius: BorderRadius.circular(8),
            ),
            child: Text('Room: $roomId',
                style: const TextStyle(
                    color: Color(0xFF4F8EF7),
                    fontFamily: 'monospace',
                    fontWeight: FontWeight.bold)),
          ),
        ],
      ),
    );
  }
}

// ── Reusable control button ──
class _CtrlBtn extends StatelessWidget {
  final IconData icon;
  final Color color;
  final VoidCallback onTap;
  final double size;
  const _CtrlBtn({required this.icon, required this.color, required this.onTap, this.size = 56});

  @override
  Widget build(BuildContext context) {
    return GestureDetector(
      onTap: onTap,
      child: Container(
        width: size, height: size,
        decoration: BoxDecoration(color: color, shape: BoxShape.circle),
        child: Icon(icon, color: Colors.white, size: size * 0.45),
      ),
    );
  }
}