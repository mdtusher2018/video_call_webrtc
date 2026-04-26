/**
 * signaling_service.dart  — Native WebSocket (no Socket.IO)
 *
 * WHY NATIVE WEBSOCKET?
 * Dart has WebSocket built-in (dart:io). No external package, no version
 * mismatch, no Socket.IO handshake issues. Just raw, reliable WebSocket.
 *
 * PROTOCOL: JSON messages with a "type" field.
 *   Send:    { "type": "join-room", "roomId": "ABC" }
 *   Receive: { "type": "room-joined", "isInitiator": true, ... }
 */

import 'dart:io';
import 'dart:convert';
import 'dart:async';

class SignalingService {
  WebSocket? _socket;
  bool _isConnected = false;
  String? _serverUrl;

  // Pending messages queued before connection is ready
  final List<Map<String, dynamic>> _queue = [];

  // ── Callbacks set by CallScreen ──
  Function(bool isInitiator, String roomId)? onRoomJoined;
  Function()? onRoomFull;
  Function(String userId)? onUserJoined;
  Function(String userId)? onUserLeft;
  Function(dynamic offer, String from)? onOffer;
  Function(dynamic answer, String from)? onAnswer;
  Function(dynamic candidate, String from)? onIceCandidate;
  Function(String error)? onError;

  /// Connect to the signaling server.
  /// [serverUrl] should be ws:// (not http://) e.g. 'ws://192.168.1.5:3000'
  Future<void> connect(String serverUrl) async {
    _serverUrl = serverUrl;
    await _connect();
  }

  Future<void> _connect() async {
    try {
      print('🔌 Connecting to $_serverUrl ...');
      _socket = await WebSocket.connect(_serverUrl!)
          .timeout(const Duration(seconds: 10));

      _isConnected = true;
      print('✅ Connected to signaling server');

      // Flush queued messages
      for (final msg in _queue) { _send(msg); }
      _queue.clear();

      // Listen for incoming messages
      _socket!.listen(
        _onMessage,
        onDone: _onDisconnected,
        onError: _onSocketError,
        cancelOnError: false,
      );
    } catch (e) {
      print('🔴 Connection failed: $e');
      print('   → Check server is running');
      print('   → URL must start with ws:// not http://');
      print('   → Use your PC LAN IP (find with ipconfig / ifconfig)');
      onError?.call(e.toString());

      // Auto-retry after 3 seconds
      await Future.delayed(const Duration(seconds: 3));
      if (!_isConnected) {
        print('🔄 Retrying connection...');
        await _connect();
      }
    }
  }

  void _onMessage(dynamic raw) {
    try {
      final msg = jsonDecode(raw as String) as Map<String, dynamic>;
      final type = msg['type'] as String;

      switch (type) {
        case 'room-joined':
          onRoomJoined?.call(msg['isInitiator'] as bool, msg['roomId'] as String);
          break;
        case 'room-full':
          onRoomFull?.call();
          break;
        case 'user-joined':
          onUserJoined?.call(msg['userId'] as String);
          break;
        case 'user-left':
          onUserLeft?.call(msg['userId'] as String);
          break;
        case 'offer':
          onOffer?.call(msg['offer'], msg['from'] as String);
          break;
        case 'answer':
          onAnswer?.call(msg['answer'], msg['from'] as String);
          break;
        case 'ice-candidate':
          onIceCandidate?.call(msg['candidate'], msg['from'] as String);
          break;
        default:
          print('Unknown message type: $type');
      }
    } catch (e) {
      print('Error parsing message: $e');
    }
  }

  void _onDisconnected() {
    print('❌ WebSocket disconnected');
    _isConnected = false;
    // Auto-reconnect after 2 seconds
    Future.delayed(const Duration(seconds: 2), () {
      if (!_isConnected) _connect();
    });
  }

  void _onSocketError(dynamic error) {
    print('🔴 WebSocket error: $error');
  }

  // ── Public API ──

  void joinRoom(String roomId) =>
      _emit({'type': 'join-room', 'roomId': roomId});

  void sendOffer(String roomId, dynamic offer) =>
      _emit({'type': 'offer', 'roomId': roomId, 'offer': offer});

  void sendAnswer(String roomId, dynamic answer) =>
      _emit({'type': 'answer', 'roomId': roomId, 'answer': answer});

  void sendIceCandidate(String roomId, dynamic candidate) =>
      _emit({'type': 'ice-candidate', 'roomId': roomId, 'candidate': candidate});

  void leaveRoom(String roomId) =>
      _emit({'type': 'leave-room', 'roomId': roomId});

  /// Emit immediately if connected, otherwise queue
  void _emit(Map<String, dynamic> msg) {
    if (_isConnected && _socket != null) {
      _send(msg);
    } else {
      print('⏳ Queuing "${msg['type']}" — not connected yet');
      _queue.add(msg);
    }
  }

  void _send(Map<String, dynamic> msg) {
    try {
      _socket?.add(jsonEncode(msg));
    } catch (e) {
      print('Send error: $e');
    }
  }

  void dispose() {
    _isConnected = false;
    _socket?.close();
    _socket = null;
  }
}