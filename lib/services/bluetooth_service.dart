import 'dart:async';
import 'dart:developer' as dev;

import 'package:flutter/services.dart';

/// Connection state of the Bluetooth SPP server.
enum BtConnectionState {
  disconnected,
  serverRunning,
  connected,
}

/// Bluetooth SPP service that communicates with native macOS code
/// via MethodChannel / EventChannel.
class BluetoothService {
  BluetoothService._();
  static final BluetoothService instance = BluetoothService._();

  // Channels
  static const _controlChannel = MethodChannel('bt_printer/control');
  static const _dataChannel = EventChannel('bt_printer/data_stream');

  // State
  BtConnectionState _state = BtConnectionState.disconnected;
  BtConnectionState get state => _state;
  String _deviceName = '';
  String get deviceName => _deviceName;
  int _totalBytesReceived = 0;
  int get totalBytesReceived => _totalBytesReceived;

  // Streams
  final _stateController = StreamController<BtConnectionState>.broadcast();
  Stream<BtConnectionState> get stateStream => _stateController.stream;

  final _dataController = StreamController<Uint8List>.broadcast();
  Stream<Uint8List> get dataStream => _dataController.stream;

  // Log uses a non-broadcast controller so we can buffer messages
  final _logController = StreamController<String>.broadcast();
  Stream<String> get logStream => _logController.stream;

  // Buffer early logs before UI listener attaches
  final List<String> _earlyLogs = [];
  bool _logListenerAttached = false;

  StreamSubscription? _eventSubscription;
  bool _initialized = false;

  /// Mark that the UI log listener is ready — flush buffered logs.
  void markLogListenerReady() {
    _logListenerAttached = true;
    for (final line in _earlyLogs) {
      _logController.add(line);
    }
    _earlyLogs.clear();
  }

  /// Start listening to the native EventChannel.
  void initialize() {
    if (_initialized) return;
    _initialized = true;

    _log('Bluetooth service initializing...');

    try {
      _eventSubscription?.cancel();
      _eventSubscription = _dataChannel
          .receiveBroadcastStream()
          .listen(_handleEvent, onError: _handleError);
      _log('✅ EventChannel connected to native side');
    } catch (e) {
      _log('❌ EventChannel failed: $e');
    }

    _log('Bluetooth service ready. Press Start Server.');
  }

  /// Dispose resources.
  void dispose() {
    _eventSubscription?.cancel();
    _stateController.close();
    _dataController.close();
    _logController.close();
    _initialized = false;
  }

  // ─── Control Methods ──────────────────────────────────────

  /// Start the Bluetooth SPP server.
  Future<bool> startServer() async {
    try {
      _log('Starting Bluetooth SPP server...');
      _log('Calling native startServer via MethodChannel...');
      final result = await _controlChannel.invokeMethod<bool>('startServer');
      _log('Native returned: $result');
      if (result == true) {
        _state = BtConnectionState.serverRunning;
        _stateController.add(_state);
        _log('✅ Bluetooth SPP server started successfully!');
        _log('📡 Mac is now discoverable as "SEL Virtual Printer"');
        _log('Waiting for Android device to connect...');
        return true;
      }
      _log('❌ Failed to start server (result=$result)');
      return false;
    } on PlatformException catch (e) {
      _log('❌ PlatformException: ${e.code} - ${e.message}');
      if (e.details != null) _log('   Details: ${e.details}');
      return false;
    } catch (e) {
      _log('❌ Unexpected error: $e');
      return false;
    }
  }

  /// Stop the Bluetooth SPP server.
  Future<bool> stopServer() async {
    try {
      _log('Stopping Bluetooth SPP server...');
      final result = await _controlChannel.invokeMethod<bool>('stopServer');
      if (result == true) {
        _state = BtConnectionState.disconnected;
        _deviceName = '';
        _stateController.add(_state);
        _log('🛑 Bluetooth SPP server stopped');
        return true;
      }
      return false;
    } on PlatformException catch (e) {
      _log('❌ Error stopping server: ${e.message}');
      return false;
    }
  }

  /// Query the current connection status from native side.
  Future<Map<String, dynamic>> getConnectionStatus() async {
    try {
      final result = await _controlChannel
          .invokeMapMethod<String, dynamic>('getConnectionStatus');
      return result ?? {};
    } on PlatformException catch (e) {
      _log('Error getting status: ${e.message}');
      return {};
    }
  }

  // ─── Event Handling ───────────────────────────────────────

  void _handleEvent(dynamic event) {
    if (event is! Map) return;
    final map = Map<String, dynamic>.from(event);
    final type = map['type'] as String?;

    switch (type) {
      case 'connected':
        _deviceName = (map['deviceName'] as String?) ?? 'Unknown';
        _state = BtConnectionState.connected;
        _stateController.add(_state);
        _log('📱 Device connected: $_deviceName');
        break;

      case 'data':
        final raw = map['bytes'];
        Uint8List bytes;
        if (raw is Uint8List) {
          bytes = raw;
        } else if (raw is List) {
          bytes = Uint8List.fromList(List<int>.from(raw));
        } else {
          return;
        }
        _totalBytesReceived += bytes.length;
        _dataController.add(bytes);
        _log('📦 Received ${bytes.length} bytes (total: $_totalBytesReceived)');
        break;

      case 'disconnected':
        final name = (map['deviceName'] as String?) ?? '';
        _state = BtConnectionState.serverRunning;
        _deviceName = '';
        _stateController.add(_state);
        _log('🔌 Device disconnected: $name');
        break;

      case 'error':
        final message = (map['message'] as String?) ?? 'Unknown error';
        _log('❌ Error: $message');
        break;

      case 'log':
        final message = (map['message'] as String?) ?? '';
        _log('🔧 [Native] $message');
        break;
    }
  }

  void _handleError(dynamic error) {
    _log('❌ EventChannel error: $error');
  }

  void _log(String message) {
    final timestamp = DateTime.now().toIso8601String().substring(11, 23);
    final line = '[$timestamp] $message';
    dev.log(line, name: 'BT-SPP');
    if (_logListenerAttached) {
      _logController.add(line);
    } else {
      _earlyLogs.add(line);
    }
  }
}
