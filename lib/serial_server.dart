import 'dart:async';
import 'package:flutter_libserialport/flutter_libserialport.dart';

class PrinterSerialServer {
  final String
      _portName; // We will need to allow user to select this later?? For now autodetect?
  // No, auto-detecting 'printer' is hard. We should probably return a list of ports and let UI choose.
  // But for this class, we assume we are given a port or use the first available.

  SerialPort? _port;
  SerialPortReader? _reader;
  final Function(List<int>) onData;
  final Function(String) onStatusChanged;

  PrinterSerialServer(
      {required this.onData, required this.onStatusChanged, String? portName})
      : _portName = portName ?? _findFirstAvailablePort();

  static String _findFirstAvailablePort() {
    final available = SerialPort.availablePorts;
    return available.isNotEmpty ? available.first : '';
  }

  static List<String> getAvailablePorts() {
    return SerialPort.availablePorts;
  }

  Future<void> start() async {
    if (_portName.isEmpty) {
      onStatusChanged('No Serial Ports found');
      return;
    }

    try {
      final port = SerialPort(_portName);
      if (!port.openReadWrite()) {
        // Try just read
        if (!port.openRead()) {
          onStatusChanged('Failed to open $_portName');
          return;
        }
      }

      _port = port;

      // Standard Printer configs
      port.config.baudRate = 9600;
      port.config.bits = 8;
      port.config.stopBits = 1;
      port.config.parity = 0;
      port.config.setFlowControl(SerialPortFlowControl.none);
      port.config.rts = 1;
      port.config.dtr = 1;
      port.config.cts = 0;
      port.config.dsr = 0;

      _reader = SerialPortReader(port);
      _reader!.stream.listen((data) {
        onData(data);
      }, onError: (e) {
        onStatusChanged('Error reading: $e');
      });

      onStatusChanged('Listening on $_portName');
    } catch (e) {
      onStatusChanged('Error: $e');
    }
  }

  Future<void> stop() async {
    _reader?.close();
    _port?.close();
    onStatusChanged('Stopped');
  }
}
