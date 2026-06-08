import 'dart:async';
import 'dart:developer';
import 'dart:typed_data';
import 'package:flutter/services.dart';

/// Bluetooth Classic SPP Server (macOS only)
/// يستخدم IOBluetooth framework عبر Platform Channel
/// لإنشاء سيرفر RFCOMM/SPP حقيقي يستقبل بيانات من تطبيقات POS
class BluetoothSPPService {
  static const _methodChannel = MethodChannel('sel_printer/bluetooth_spp');
  static const _eventChannel = EventChannel('sel_printer/bluetooth_spp_data');

  StreamSubscription? _eventSubscription;

  final Function(Uint8List) onData;
  final Function(String) onStatusChanged;
  final Function(bool, String)? onConnectionChanged;

  bool _isRunning = false;
  bool get isRunning => _isRunning;

  BluetoothSPPService({
    required this.onData,
    required this.onStatusChanged,
    this.onConnectionChanged,
  });

  /// هل البلوتوث الكلاسيكي متاح؟
  static Future<bool> isAvailable() async {
    try {
      final result = await _methodChannel.invokeMethod<bool>('isAvailable');
      return result ?? false;
    } catch (e) {
      log('SPP: isAvailable error: $e');
      return false;
    }
  }

  /// بدء السيرفر
  Future<bool> start(String deviceName) async {
    try {
      onStatusChanged('SPP: جاري التشغيل...');

      // الاستماع للأحداث من Native
      _eventSubscription = _eventChannel.receiveBroadcastStream().listen(
        (event) => _handleEvent(event),
        onError: (error) {
          log('SPP: Event stream error: $error');
          onStatusChanged('❌ SPP: خطأ في البث: $error');
        },
      );

      final result = await _methodChannel.invokeMethod<bool>('start', {
        'name': deviceName,
      });

      _isRunning = result ?? false;

      if (_isRunning) {
        onStatusChanged('✅ SPP: جاهز كـ "$deviceName"');
      } else {
        onStatusChanged('❌ SPP: فشل التشغيل');
      }

      return _isRunning;
    } catch (e) {
      log('SPP: start error: $e');
      onStatusChanged('❌ SPP: خطأ: $e');
      return false;
    }
  }

  /// إيقاف السيرفر
  Future<void> stop() async {
    try {
      await _methodChannel.invokeMethod('stop');
    } catch (e) {
      log('SPP: stop error: $e');
    }
    await _eventSubscription?.cancel();
    _eventSubscription = null;
    _isRunning = false;
  }

  /// فتح إعدادات البلوتوث في النظام (عشان الإقتران + الاكتشاف)
  static Future<void> openBluetoothSettings() async {
    try {
      await _methodChannel.invokeMethod('openBluetoothSettings');
    } catch (e) {
      log('SPP: openBluetoothSettings error: $e');
    }
  }

  /// معالجة الأحداث من Native
  void _handleEvent(dynamic event) {
    if (event is! Map) return;

    final type = event['type'] as String?;

    switch (type) {
      case 'data':
        final bytesData = event['bytes'];
        Uint8List bytes;
        if (bytesData is Uint8List) {
          bytes = bytesData;
        } else if (bytesData is List) {
          bytes = Uint8List.fromList(List<int>.from(bytesData));
        } else {
          return;
        }
        log('SPP: Received ${bytes.length} bytes from native');
        onData(bytes);
        break;

      case 'status':
        final message = event['message'] as String? ?? '';
        log('SPP: Status: $message');
        onStatusChanged(message);
        break;

      case 'connection':
        final connected = event['connected'] as bool? ?? false;
        final device = event['device'] as String? ?? '';
        log('SPP: Connection changed: $connected ($device)');
        onConnectionChanged?.call(connected, device);
        break;
    }
  }
}
