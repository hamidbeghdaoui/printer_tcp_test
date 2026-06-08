import 'dart:async';
import 'dart:developer';
import 'dart:io';
import 'dart:typed_data';
import 'package:bluetooth_low_energy/bluetooth_low_energy.dart';

/// محاكي طابعة BLE يدعم عدة بروفايلات لأقصى توافقية مع تطبيقات POS على أندرويد
class PrinterBleServer {
  // ===== البروفايلات المدعومة =====
  // ⚠️ على macOS (CoreBluetooth) يجب تقليل عدد الخدمات لتجنب مشاكل الاتصال
  // الأساسي: Custom Chinese Printer (يستخدمه معظم تطبيقات POS)
  // الثانوي: NUS (Nordic UART) للتوافقية

  // 1. Custom Printer Profile - يستخدمه معظم الطابعات الصينية وتطبيقات POS (مثل Gprinter)
  // هذا هو البروفايل الرئيسي - أغلب تطبيقات POS تبحث عن هذا الـ UUID
  static const String _customPrinterServiceUuid =
      '49535343-FE7D-4AE5-8FA9-9FAFD205E455';
  static const String _customPrinterWriteUuid =
      '49535343-8841-43F4-A8D4-ECBE34729BB3'; // Write
  static const String _customPrinterNotifyUuid =
      '49535343-1E4D-4BD9-BA61-23C647249616'; // Notify

  // 2. Nordic UART Service (NUS) - بروفايل ثانوي للتوافقية
  static const String _nusServiceUuid = '6E400001-B5A3-F393-E0A9-E50E24DCCA9E';
  static const String _nusRxUuid =
      '6E400002-B5A3-F393-E0A9-E50E24DCCA9E'; // Write (من الموبايل لنا)
  static const String _nusTxUuid =
      '6E400003-B5A3-F393-E0A9-E50E24DCCA9E'; // Notify (منا للموبايل)

  final PeripheralManager _manager = PeripheralManager();

  StreamSubscription? _stateSubscription;
  StreamSubscription? _writeSubscription;
  StreamSubscription? _readSubscription;
  StreamSubscription? _connectionSubscription;
  StreamSubscription? _mtuSubscription;
  StreamSubscription? _managerStateSubscription;
  Timer? _heartbeatTimer;

  // تجميع البيانات من عدة writes (تطبيقات POS ترسل على دفعات صغيرة 20 بايت)
  final List<int> _dataBuffer = [];
  Timer? _flushTimer;
  static const Duration _flushDelay = Duration(milliseconds: 500);

  // حفظ اسم الجهاز لإعادة البث
  String _deviceName = 'Bluetooth Printer';

  // حفظ الأجهزة المتصلة
  final Set<String> _connectedCentrals = {};

  final Function(Uint8List) onData;
  final Function(String) onStatusChanged;

  PrinterBleServer({required this.onData, required this.onStatusChanged});

  Future<void> checkPermissions() async {
    onStatusChanged('1. جاري بدء الفحص...');
    log("Checking permissions...");
    try {
      if (Platform.isAndroid) {
        await _manager.authorize();
      }

      onStatusChanged('2. قراءة الحالة الحالية...');
      log("Reading current state...");
      var state = _manager.state;

      onStatusChanged('3. الحالة المقروءة: $state');
      log("Current state: $state");

      if (state == BluetoothLowEnergyState.unknown) {
        onStatusChanged('4. الحالة غير معروفة، ننتظر تحديث النظام...');
        log("State is unknown, waiting for update...");
        try {
          final event = await _manager.stateChanged.first
              .timeout(const Duration(seconds: 3));
          state = event.state;
          onStatusChanged('5. تم تحديث الحالة إلى: $state');
          log("State updated to: $state");
        } catch (_) {
          onStatusChanged('5. انتهى وقت انتظار التحديث (Timeout)');
          log("Timeout waiting for state update");
        }
      }

      if (state == BluetoothLowEnergyState.poweredOn) {
        onStatusChanged('✅ البلوتوث يعمل وجاهز (PoweredOn)');
        log("Bluetooth is powered on and ready.");
      } else if (state == BluetoothLowEnergyState.poweredOff) {
        onStatusChanged('⚠️ البلوتوث مطفأ! (PoweredOff)');
        log("Bluetooth is powered off.");
      } else if (state == BluetoothLowEnergyState.unauthorized) {
        onStatusChanged('🚫 غير مصرح (Unauthorized)');
        log("Bluetooth is unauthorized.");
      } else if (state == BluetoothLowEnergyState.unsupported) {
        onStatusChanged('❌ غير مدعوم (Unsupported)');
        log("Bluetooth is unsupported.");
      } else {
        onStatusChanged('❓ الحالة النهائية: $state');
        log("Final state: $state");
      }
    } catch (e) {
      onStatusChanged('❌ خطأ فادح: $e');
      log("Fatal error: $e");
    }
  }

  /// ينشئ خدمة GATT مع خاصيتين:
  /// - RX (Write with Response) — لاستقبال بيانات الطباعة من الهاتف
  /// - TX (Notify/Read/Indicate) — لإرسال حالة الطابعة للهاتف
  GATTService _buildService({
    required String serviceUuid,
    required String rxUuid,
    required String txUuid,
  }) {
    // خاصية الكتابة — فقط write (مع تأكيد/response)
    // ⚠️ مهم جداً: لا نضيف writeWithoutResponse!
    // على macOS CoreBluetooth (كسيرفر/peripheral)، الـ callback:
    // peripheralManager(_:didReceiveWrite:) يتم استدعاؤه فقط لـ write (withResponse)
    // أما writeWithoutResponse فلا يصل callback أبداً!
    // بإزالة writeWithoutResponse من الخصائص، نجبر تطبيق POS على استخدام
    // write (withResponse) وبالتالي نستقبل البيانات عبر الـ callback
    final rxCharacteristic = GATTCharacteristic.mutable(
      uuid: UUID.fromString(rxUuid),
      properties: [
        GATTCharacteristicProperty.write,
      ],
      permissions: [
        GATTCharacteristicPermission.write,
      ],
      descriptors: [],
    );

    // خاصية الإرسال (TX) — notify + indicate + read
    final txCharacteristic = GATTCharacteristic.mutable(
      uuid: UUID.fromString(txUuid),
      properties: [
        GATTCharacteristicProperty.notify,
        GATTCharacteristicProperty.read,
        GATTCharacteristicProperty.indicate,
      ],
      permissions: [
        GATTCharacteristicPermission.read,
      ],
      descriptors: [],
    );

    return GATTService(
      uuid: UUID.fromString(serviceUuid),
      isPrimary: true,
      characteristics: [rxCharacteristic, txCharacteristic],
      includedServices: [],
    );
  }

  Future<void> start(String deviceName) async {
    await stop();
    _deviceName = deviceName;
    onStatusChanged('BLE: بدء تشغيل خدمة الطابعة...');

    try {
      if (Platform.isAndroid) {
        await _manager.authorize();
      }

      BluetoothLowEnergyState state = _manager.state;

      if (state != BluetoothLowEnergyState.poweredOn) {
        onStatusChanged('انتظار جاهزية البلوتوث (الحالة الحالية: $state)...');
        try {
          await _manager.stateChanged
              .firstWhere(
                  (event) => event.state == BluetoothLowEnergyState.poweredOn)
              .timeout(const Duration(seconds: 5));
          state = BluetoothLowEnergyState.poweredOn;
        } catch (_) {
          state = _manager.state;
        }
      }

      if (state != BluetoothLowEnergyState.poweredOn) {
        throw 'البلوتوث ليس جاهزاً (الحالة: $state). تأكد من تشغيله.';
      }

      // ===== إعداد الخدمات (2 بروفايل فقط لتجنب مشاكل macOS) =====
      // ⚠️ macOS CoreBluetooth يمكن يسبب مشاكل مع خدمات كثيرة
      // خصوصاً إذا أرسل الطرف الآخر writes لخدمات مختلفة في نفس الوقت
      await _manager.removeAllServices();

      // 1. Custom Chinese Printer Service (الأساسي - يعمل مع معظم تطبيقات POS)
      final customService = _buildService(
        serviceUuid: _customPrinterServiceUuid,
        rxUuid: _customPrinterWriteUuid,
        txUuid: _customPrinterNotifyUuid,
      );
      await _manager.addService(customService);
      log('BLE: ✅ Custom Printer Service added (Primary)');

      // 2. NUS Service (ثانوي - للتوافقية مع تطبيقات BLE أخرى)
      try {
        final nusService = _buildService(
          serviceUuid: _nusServiceUuid,
          rxUuid: _nusRxUuid,
          txUuid: _nusTxUuid,
        );
        await _manager.addService(nusService);
        log('BLE: ✅ NUS Service added (Secondary)');
      } catch (e) {
        log('BLE: ⚠️ NUS Service skipped: $e');
      }

      // ===== إعداد المستمعين (يستقبلون من جميع الخدمات) =====

      // A. استماع لجميع طلبات الكتابة (هنا تأتي بيانات الطباعة)
      log('BLE: بدء الاستماع لطلبات الكتابة...');
      _writeSubscription =
          _manager.characteristicWriteRequested.listen((eventArgs) async {
        final request = eventArgs.request;
        final value = request.value;
        final central = eventArgs.central;
        final characteristic = eventArgs.characteristic;

        log('BLE: [Write] Central: ${central.uuid}, Char: ${characteristic.uuid}, Size: ${value.length}, Offset: ${request.offset}');

        // ⚡ رد فوري - مهم جداً!
        // نستخدم try-catch لأن writeWithoutResponse ممكن يرمي خطأ عند محاولة الرد
        try {
          await _manager.respondWriteRequest(request);
          log('BLE: [Write Respond OK]');
        } catch (e) {
          // هذا طبيعي لـ writeWithoutResponse — ما يحتاج رد
          log('BLE: [Write Respond Skip] $e');
        }

        if (value.isNotEmpty) {
          // تسجيل الجهاز كمتصل
          _connectedCentrals.add(central.uuid.toString());

          onStatusChanged(
              '📥 بيانات (${value.length} بايت) - ${_dataBuffer.length + value.length} مجموع');

          // تجميع البيانات - تطبيقات POS ترسل البيانات على دفعات صغيرة (عادة 20 بايت BLE MTU)
          _dataBuffer.addAll(value);
          _flushTimer?.cancel();
          _flushTimer = Timer(_flushDelay, () {
            if (_dataBuffer.isNotEmpty) {
              final allData = Uint8List.fromList(_dataBuffer);
              _dataBuffer.clear();
              log('BLE: [Flush] إرسال ${allData.length} بايت مجمعة');
              onData(allData);
            }
          });
        }
      });

      // B. ⚡ استماع لطلبات القراءة - مهم! لازم نرد وإلا الاتصال ينقطع
      log('BLE: بدء الاستماع لطلبات القراءة...');
      _readSubscription =
          _manager.characteristicReadRequested.listen((eventArgs) async {
        final request = eventArgs.request;
        final central = eventArgs.central;
        final characteristic = eventArgs.characteristic;

        final msg =
            '🔎 Read Request من ${central.uuid} - ${characteristic.uuid}';
        log(msg);
        onStatusChanged(msg);

        // ⚡ الرد على طلب القراءة فوراً - بدون هذا الاتصال يفشل!
        // نرسل بيانات حالة الطابعة (جاهزة، بدون خطأ، ورق متوفر)
        try {
          // بايتات حالة الطابعة: 0x00 = جاهزة، لا أخطاء
          // بعض الطابعات ترد ببايت واحد (0x00 = OK)
          // بعضها ترد ببايتين أو أكثر
          final statusBytes = Uint8List.fromList([0x00]);
          await _manager.respondReadRequestWithValue(
            request,
            value: statusBytes,
          );
          log('BLE: [Read Respond OK] Sent printer status: ready');
        } catch (e) {
          log('BLE: [Read Respond Error] $e');
          // محاولة الرد بخطأ بدل تجاهل الطلب
          try {
            await _manager.respondReadRequestWithError(
              request,
              error: GATTError.unlikelyError,
            );
          } catch (_) {}
        }
      });

      // C. استماع لاشتراكات التنبيه (معرفة من اتصل)
      log('BLE: بدء الاستماع لاشتراكات التنبيه...');
      _stateSubscription =
          _manager.characteristicNotifyStateChanged.listen((eventArgs) async {
        final central = eventArgs.central;
        final characteristic = eventArgs.characteristic;
        final notifyState = eventArgs.state;

        if (notifyState) {
          _connectedCentrals.add(central.uuid.toString());
          final msg =
              '🟢 جهاز اتصل واشترك: ${central.uuid}\n   Char: ${characteristic.uuid}';
          log('BLE: [Subscribe] $msg');
          onStatusChanged(msg);

          // ⚡ إرسال حالة الطابعة كتنبيه أولي (بعض التطبيقات تتوقع هذا)
          try {
            // إرسال بايت "جاهز" عبر TX characteristic
            final readyStatus = Uint8List.fromList([0x00]);
            await _manager.notifyCharacteristic(
              central,
              characteristic,
              value: readyStatus,
            );
            log('BLE: [Notify] Sent initial ready status to ${central.uuid}');
          } catch (e) {
            log('BLE: [Notify Error] $e');
          }
        } else {
          _connectedCentrals.remove(central.uuid.toString());
          final msg = '🔴 جهاز ألغى الاشتراك: ${central.uuid}';
          log('BLE: [Unsubscribe] $msg');
          onStatusChanged(msg);

          // ⚡ إعادة البث بعد فقدان الاتصال (مهم على macOS!)
          if (_connectedCentrals.isEmpty) {
            _restartAdvertising();
          }
        }
      });

      // D. مراقبة حالة الاتصال (Android فقط)
      try {
        _connectionSubscription =
            _manager.connectionStateChanged.listen((eventArgs) {
          final central = eventArgs.central;
          final connState = eventArgs.state;
          final msg = connState == ConnectionState.connected
              ? '🟢 [Connection] ${central.uuid} متصل'
              : '🔴 [Connection] ${central.uuid} انقطع';
          log(msg);
          onStatusChanged(msg);

          if (connState == ConnectionState.connected) {
            _connectedCentrals.add(central.uuid.toString());
          } else {
            _connectedCentrals.remove(central.uuid.toString());
            // ⚡ إعادة البث بعد انقطاع الاتصال
            if (_connectedCentrals.isEmpty) {
              _restartAdvertising();
            }
          }
        });
      } catch (e) {
        // connectionStateChanged غير متاح على macOS - طبيعي
        log('BLE: connectionStateChanged not available: $e');
      }

      // E. مراقبة تغيير MTU (حجم البيانات)
      try {
        _mtuSubscription = _manager.mtuChanged.listen((eventArgs) {
          final msg =
              '📐 MTU Changed: ${eventArgs.mtu} bytes (${eventArgs.central.uuid})';
          log(msg);
          onStatusChanged(msg);
        });
      } catch (e) {
        log('BLE: mtuChanged not available: $e');
      }

      // ===== بدء البث بجميع الخدمات =====
      await _startAdvertising();

      onStatusChanged(
          '✅ BLE Advertising: "$deviceName"\n📡 Services: Custom Printer + NUS');
      log('BLE: Advertising started with 2 profiles (Custom + NUS).');

      // مراقبة حالة الأدابتور
      _managerStateSubscription = _manager.stateChanged.listen((event) {
        log('BLE: [Adapter State] ${event.state}');
        if (event.state != BluetoothLowEnergyState.poweredOn) {
          onStatusChanged('⚠️ حالة البلوتوث تغيرت: ${event.state}');
        } else {
          // البلوتوث رجع - نعيد البث
          _restartAdvertising();
        }
      });

      // Heartbeat كل 10 ثواني
      _heartbeatTimer = Timer.periodic(const Duration(seconds: 10), (timer) {
        log('BLE Heartbeat: Running... (State: ${_manager.state}, Connected: ${_connectedCentrals.length})');
      });
    } catch (e) {
      onStatusChanged('فشل التشغيل: $e');
      rethrow;
    }
  }

  /// بدء البث
  /// ⚠️ macOS (CoreBluetooth) يقيّد عدد UUIDs في الإعلان
  /// إذا أرسلنا أكثر من 1-2 UUID ممكن يتم حذف بعضها
  /// الحل: نبث UUID واحد فقط (الأكثر شيوعاً) ونخلي الباقي discoverable عبر GATT
  Future<void> _startAdvertising() async {
    // نبث فقط الـ Custom Chinese Printer UUID (الأكثر استخداماً في تطبيقات POS)
    // + NUS كخيار ثاني
    // تطبيقات POS تبحث عن الخدمات عبر Service Discovery بعد الاتصال
    final advertisement = Advertisement(
      name: _deviceName,
      serviceUUIDs: [
        UUID.fromString(_customPrinterServiceUuid),
      ],
    );
    try {
      await _manager.startAdvertising(advertisement);
      log('BLE: Advertising started with name: $_deviceName, UUID: $_customPrinterServiceUuid');
    } catch (e) {
      log('BLE: startAdvertising error: $e');
      // محاولة ثانية بدون UUID (فقط الاسم)
      try {
        final fallbackAd = Advertisement(
          name: _deviceName,
          serviceUUIDs: [],
        );
        await _manager.startAdvertising(fallbackAd);
        log('BLE: Advertising started with name only (no UUIDs)');
      } catch (e2) {
        log('BLE: All advertising attempts failed: $e2');
        rethrow;
      }
    }
  }

  /// إعادة البث بعد انقطاع الاتصال (مهم على macOS - CoreBluetooth يوقف البث بعد الاتصال)
  Future<void> _restartAdvertising() async {
    log('BLE: Restarting advertising...');
    try {
      await _manager.stopAdvertising();
    } catch (_) {}
    // تأخير قصير قبل إعادة البث
    await Future.delayed(const Duration(milliseconds: 300));
    try {
      await _startAdvertising();
      onStatusChanged(
          '✅ Re-advertising: "$_deviceName" (بعد انقطاع)\n📡 Custom Printer + NUS');
      log('BLE: Re-advertising started with 2 profiles.');
    } catch (e) {
      log('BLE: Re-advertising failed: $e');
      onStatusChanged('⚠️ فشل إعادة البث: $e');
    }
  }

  Future<void> stop() async {
    _heartbeatTimer?.cancel();
    _flushTimer?.cancel();
    // تفريغ أي بيانات متبقية في البفر
    if (_dataBuffer.isNotEmpty) {
      final remaining = Uint8List.fromList(_dataBuffer);
      _dataBuffer.clear();
      onData(remaining);
    }
    _connectedCentrals.clear();
    await _writeSubscription?.cancel();
    await _stateSubscription?.cancel();
    await _readSubscription?.cancel();
    await _connectionSubscription?.cancel();
    await _mtuSubscription?.cancel();
    await _managerStateSubscription?.cancel();
    try {
      await _manager.stopAdvertising();
      log('BLE: Advertising stopped.');
    } catch (_) {}
    try {
      await _manager.removeAllServices();
    } catch (_) {}
  }

  /// يولّد بيانات ESC/POS وهمية لاختبار الـ pipeline بالكامل
  static Uint8List generateTestReceipt() {
    final bytes = <int>[];

    // ESC @ - Initialize printer
    bytes.addAll([0x1B, 0x40]);

    // Center alignment - ESC a 1
    bytes.addAll([0x1B, 0x61, 0x01]);

    // Double size - GS ! 0x11
    bytes.addAll([0x1D, 0x21, 0x11]);
    bytes.addAll('SEL STORE\n'.codeUnits);

    // Normal size - GS ! 0x00
    bytes.addAll([0x1D, 0x21, 0x00]);
    bytes.addAll('---------------------\n'.codeUnits);

    // Left alignment - ESC a 0
    bytes.addAll([0x1B, 0x61, 0x00]);

    bytes.addAll('Date: 2026-02-11\n'.codeUnits);
    bytes.addAll('Time: 14:30:00\n'.codeUnits);
    bytes.addAll('Cashier: Admin\n'.codeUnits);
    bytes.addAll('Receipt#: BT-TEST-001\n'.codeUnits);
    bytes.addAll('---------------------\n'.codeUnits);

    // Items
    bytes.addAll('Coffee          x2  8.00\n'.codeUnits);
    bytes.addAll('Sandwich        x1  5.50\n'.codeUnits);
    bytes.addAll('Water           x3  4.50\n'.codeUnits);
    bytes.addAll('---------------------\n'.codeUnits);

    // Bold - ESC E 1
    bytes.addAll([0x1B, 0x45, 0x01]);
    bytes.addAll('TOTAL:          18.00\n'.codeUnits);
    // Bold off - ESC E 0
    bytes.addAll([0x1B, 0x45, 0x00]);

    bytes.addAll('CASH:           20.00\n'.codeUnits);
    bytes.addAll('CHANGE:          2.00\n'.codeUnits);
    bytes.addAll('---------------------\n'.codeUnits);

    // Center
    bytes.addAll([0x1B, 0x61, 0x01]);
    bytes.addAll('** BLE Test Print **\n'.codeUnits);
    bytes.addAll('Thank you!\n'.codeUnits);
    bytes.addAll('\n\n\n'.codeUnits);

    // Cut paper - GS V 66 3
    bytes.addAll([0x1D, 0x56, 0x42, 0x03]);

    return Uint8List.fromList(bytes);
  }
}
