import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/widgets.dart';

import '../common/sim_log.dart';
import 'vfd_parser.dart';

/// The two protocols of the POS. In dalseen_pos_desktop it is the switch
/// «بروتوكول Epson»: on = epsonEscQ, off = genericLf. [code] is how the
/// POS names it (CustomerDisplayModel / VfdProtocol.code).
enum VfdProtocol {
  genericLf('Epson مطفأ (عام LF)', 'genericLf'),
  epsonEscQ('Epson مفعّل (ESC Q)', 'epsonEscQ');

  const VfdProtocol(this.label, this.code);
  final String label;
  final String code;
}

class VfdBridgeClient {
  VfdBridgeClient(this.socket)
      : address = '${socket.remoteAddress.address}:${socket.remotePort}';

  final Socket socket;
  final String address;
  final List<int> handshake = [];
  bool accepted = false;
  String? port;
}

/// A pole display (VFD) behind a bridge, like Geidea's: dalseen_pos_desktop
/// (debug build) sends a port it does not have — COM3 on a Mac — to
/// 127.0.0.1:7700. It first sends one JSON line with the port and its
/// settings; the display answers `OK` when that is its port («المنفذ»
/// here), or `ERR …` (the POS then shows «تعذّر الوصول إلى الشاشة», as for
/// a missing port). Then come the display's bytes.
///
/// The settings mirror pos-desktop «شاشة عرض السعر (VFD)»; the starting
/// values are the ones the user set there on 2026-11-29.
class VfdScreenController extends ChangeNotifier with SimLogMixin {
  VfdScreenController({
    this.bridgePort = defaultBridgePort,
    bool autoStart = true,
  }) {
    if (autoStart) start();
  }

  /// pos-desktop `SerialVfdPort.debugBridge`. Not a 9xxx port: those are
  /// the printers' (the printer tab adds 9100, 9200, 9300...).
  static const int defaultBridgePort = 7700;

  // Same lists as CustomerDisplayModel in dalseen_pos_desktop.
  static const List<int> baudRates = [2400, 4800, 9600, 19200];
  static const List<int> columnOptions = [8, 16, 20];
  static const List<int> lineOptions = [1, 2];

  /// dalseen_pos_desktop DisplayConfig.brand, the first line of its test.
  static const String brand = 'DAL SEEN POS';

  final int bridgePort;

  /// The COM this display is on: the same text as «المنفذ» in the POS.
  final portController = TextEditingController(text: 'COM3');

  final VfdParser parser = VfdParser(columns: 16, lines: 1);
  int baudRate = 2400;
  VfdProtocol protocol = VfdProtocol.epsonEscQ;
  bool isRunning = false;
  String? error;
  int totalBytes = 0;
  final List<VfdBridgeClient> clients = [];

  /// The settings the POS sent on its last accepted connection.
  Map<String, dynamic>? lastHello;

  ServerSocket? _server;

  int get columns => parser.columns;
  int get lines => parser.lines;
  List<String> get rows => parser.rows;
  bool get epson => protocol == VfdProtocol.epsonEscQ;
  String get displayPort => portController.text.trim();
  int? get boundPort => _server?.port;
  List<VfdBridgeClient> get connected =>
      clients.where((c) => c.accepted).toList();

  /// What the POS set differently from this display. On a real display a
  /// different speed or protocol shows garbage, and a different size cuts
  /// or shifts the text.
  List<String> get mismatches {
    final hello = lastHello;
    if (hello == null || connected.isEmpty) return const [];
    String epsonOf(Object? code) =>
        code == VfdProtocol.epsonEscQ.code ? 'مفعّل' : 'مطفأ';
    return [
      if (hello['baud'] != baudRate)
        'السرعة: الكاشير ${hello['baud']} والشاشة $baudRate',
      if (hello['columns'] != columns)
        'الأعمدة: الكاشير ${hello['columns']} والشاشة $columns',
      if (hello['lines'] != lines)
        'الأسطر: الكاشير ${hello['lines']} والشاشة $lines',
      if (hello['protocol'] != protocol.code)
        'بروتوكول Epson: الكاشير ${epsonOf(hello['protocol'])} '
            'والشاشة ${epsonOf(protocol.code)}',
    ];
  }

  // Each row cycles to the next choice when tapped, as in pos-desktop.
  static int _next(List<int> choices, int current) =>
      choices[(choices.indexOf(current) + 1) % choices.length];

  void nextBaud() {
    baudRate = _next(baudRates, baudRate);
    notifyListeners();
  }

  void nextColumns() {
    parser.resize(
        columns: _next(columnOptions, parser.columns), lines: parser.lines);
    notifyListeners();
  }

  void nextLines() {
    parser.resize(
        columns: parser.columns, lines: _next(lineOptions, parser.lines));
    notifyListeners();
  }

  void setEpson(bool on) {
    protocol = on ? VfdProtocol.epsonEscQ : VfdProtocol.genericLf;
    notifyListeners();
  }

  /// The display moved to another COM: a POS on the old one loses it, as
  /// when a cable is moved.
  void onPortChanged(String _) {
    for (final c in List.of(clients)) {
      if (c.accepted && c.port?.toUpperCase() != displayPort.toUpperCase()) {
        addLog(LogDirection.info,
            'الشاشة انتقلت إلى $displayPort، قُطع اتصال الكاشير على ${c.port}');
        c.socket.destroy();
      }
    }
    notifyListeners();
  }

  void clearDisplay() {
    parser.reset();
    notifyListeners();
  }

  Future<void> start() async {
    if (isRunning) return;
    error = null;
    try {
      final server =
          await ServerSocket.bind(InternetAddress.anyIPv4, bridgePort);
      if (isDisposed) {
        await server.close();
        return;
      }
      _server = server;
      isRunning = true;
      addLog(LogDirection.info,
          'جسر الشاشة يعمل على 127.0.0.1:${server.port}، والشاشة على $displayPort');
      server.listen(_onClient);
    } catch (e) {
      error = 'تعذر تشغيل الجسر على $bridgePort: $e';
      addLog(LogDirection.error, error!);
    }
    notifyListeners();
  }

  Future<void> stop() async {
    for (final c in List.of(clients)) {
      c.socket.destroy();
    }
    clients.clear();
    await _server?.close();
    _server = null;
    if (isRunning) addLog(LogDirection.info, 'تم إيقاف الجسر');
    isRunning = false;
    notifyListeners();
  }

  /// Same as pos-desktop «اختبار الشاشة» (VfdBytes.test): "DAL SEEN POS" /
  /// "VFD TEST OK", or "1234.56" on a one-line display — without a POS.
  Future<void> testVfd() async {
    final frames = vfdSampleFrames(
      epson: epson,
      line1: lines == 1 ? '1234.56' : brand,
      line2: lines == 1 ? '' : 'VFD TEST OK',
      columns: columns,
      lines: lines,
    );
    for (final frame in frames) {
      _onBytes(frame, 'اختبار الشاشة');
      await Future.delayed(const Duration(milliseconds: 50));
    }
  }

  // ---------------------------------------------------------------------------

  void _onClient(Socket socket) {
    final client = VfdBridgeClient(socket);
    clients.add(client);
    socket.listen(
      (data) => _onData(client, data),
      onDone: () => _onClosed(client),
      onError: (_) => _onClosed(client),
      cancelOnError: true,
    );
  }

  void _onClosed(VfdBridgeClient client) {
    if (!clients.remove(client)) return;
    if (client.accepted) {
      addLog(LogDirection.info, 'أغلق الكاشير ${client.port}');
    }
    notifyListeners();
  }

  void _onData(VfdBridgeClient client, List<int> data) {
    if (client.accepted) {
      _onBytes(data, 'الكاشير (${client.port})');
      return;
    }
    client.handshake.addAll(data);
    final end = client.handshake.indexOf(0x0A);
    if (end < 0) {
      if (client.handshake.length > 4096) _refuse(client, 'Bad request');
      return;
    }
    final line = utf8.decode(client.handshake.sublist(0, end),
        allowMalformed: true);
    final rest = client.handshake.sublist(end + 1);
    client.handshake.clear();
    _handshake(client, line);
    if (client.accepted && rest.isNotEmpty) {
      _onBytes(rest, 'الكاشير (${client.port})');
    }
  }

  void _handshake(VfdBridgeClient client, String line) {
    Map<String, dynamic>? hello;
    try {
      final decoded = jsonDecode(line);
      if (decoded is Map<String, dynamic> && decoded['vfd_bridge'] != null) {
        hello = decoded;
      }
    } catch (_) {}
    if (hello == null) {
      addLog(LogDirection.error, 'اتصال من ${client.address} ليس من الكاشير',
          body: line);
      _refuse(client, 'Bad request');
      return;
    }
    final asked = '${hello['port'] ?? ''}';
    addLog(LogDirection.incoming, 'الكاشير يفتح $asked',
        body: const JsonEncoder.withIndent('  ').convert(hello));
    if (asked.toUpperCase() != displayPort.toUpperCase()) {
      addLog(LogDirection.error,
          'الكاشير طلب $asked والشاشة على $displayPort، فرُفض (مثل منفذ غير موجود)');
      _refuse(client, "Could not find '$asked'");
      return;
    }
    client
      ..accepted = true
      ..port = asked;
    client.socket.write('OK\n');
    lastHello = hello;
    addLog(LogDirection.outgoing, 'OK: الشاشة على $asked');
    for (final m in mismatches) {
      addLog(LogDirection.error, '⚠ $m. على جهاز حقيقي يظهر نص خاطئ أو مقطوع.');
    }
    notifyListeners();
  }

  void _refuse(VfdBridgeClient client, String reason) {
    try {
      client.socket.write('ERR $reason\n');
      client.socket.flush().whenComplete(client.socket.destroy);
    } catch (_) {
      client.socket.destroy();
    }
  }

  /// Which protocol a chunk of bytes was written in, if it says so.
  static VfdProtocol? detectProtocol(List<int> data) {
    for (var i = 0; i < data.length; i++) {
      if (data[i] == 0x1B &&
          i + 1 < data.length &&
          (data[i + 1] == 0x40 || data[i + 1] == 0x51)) {
        return VfdProtocol.epsonEscQ;
      }
    }
    if (data.contains(0x0C) || data.contains(0x0A)) return VfdProtocol.genericLf;
    return null;
  }

  void _onBytes(List<int> data, String origin) {
    totalBytes += data.length;
    final events = parser.feed(data);
    final seen = detectProtocol(data);
    if (seen != null && seen != protocol) {
      events.add('⚠ وصل بـ «${seen.label}» والشاشة هنا «${protocol.label}». '
          'طابق مفتاح «بروتوكول Epson» في الطرفين.');
    }
    final hasWarning = events.any((e) => e.startsWith('⚠'));
    addLog(
      hasWarning ? LogDirection.error : LogDirection.incoming,
      '${data.length} بايت من $origin',
      body: 'HEX: ${hexDump(data)}\n\n${events.join('\n')}',
    );
  }

  @override
  void dispose() {
    for (final c in clients) {
      c.socket.destroy();
    }
    _server?.close();
    portController.dispose();
    super.dispose();
  }
}
