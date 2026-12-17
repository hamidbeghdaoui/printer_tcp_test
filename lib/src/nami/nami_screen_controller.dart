import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../common/sim_log.dart';
import 'nami_protocol.dart';

class NamiClient {
  NamiClient(this.socket)
      : address = '${socket.remoteAddress.address}:${socket.remotePort}';

  final Socket socket;
  final String address;
  final List<int> buffer = [];
  String? cashRegisterNumber;
}

class NamiPendingTxn {
  NamiPendingTxn({
    required this.client,
    required this.data,
    required this.cashRegisterNo,
    required this.terminalIdReceived,
    required this.terminalIdMatches,
    required this.signatureValid,
  }) : receivedAt = DateTime.now();

  final NamiClient client;
  final NamiPurchaseData data;
  final String cashRegisterNo;
  final String terminalIdReceived;
  final bool terminalIdMatches;
  final bool signatureValid;
  final DateTime receivedAt;
}

/// Simulates a Nami terminal on TCP, the way `ecrlib`'s `TcpConnect` talks
/// to it: register (17), health check (25), then an encrypted purchase.
class NamiScreenController extends ChangeNotifier with SimLogMixin {
  NamiScreenController({bool autoStart = true}) {
    _init(autoStart);
  }

  static const int _maxBuffer = 64 * 1024;
  static const Duration autoReplyDelay = Duration(milliseconds: 1500);
  static const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

  final portController = TextEditingController(text: '6666');
  final terminalIdController = TextEditingController(text: '80012345');
  final serialNoController = TextEditingController(text: 'NAMI-SIM-0001');
  final merchantIdController = TextEditingController(text: '800150400566');

  ServerSocket? _server;
  final List<NamiClient> clients = [];
  bool isRunning = false;
  String? error;
  List<String> localIps = [];
  ResponseMode mode = ResponseMode.manual;
  bool payAppActive = true;
  DeclineReason declineReason = DeclineReason.all.first;
  NamiPendingTxn? pending;
  int _stan = 1;
  Timer? _autoTimer;

  int get port => int.tryParse(portController.text.trim()) ?? 6666;
  String get terminalId => terminalIdController.text.trim();
  int? get boundPort => _server?.port;

  Future<void> _init(bool autoStart) async {
    localIps = await localIpv4Addresses();
    notifyListeners();
    if (autoStart) await start();
  }

  Future<void> start() async {
    if (isRunning) return;
    error = null;
    try {
      final server = await ServerSocket.bind(InternetAddress.anyIPv4, port);
      if (isDisposed) {
        await server.close();
        return;
      }
      _server = server;
      isRunning = true;
      addLog(LogDirection.info, 'جهاز Nami يستمع على المنفذ ${server.port}');
      server.listen(
        _onClient,
        onError: (e) => addLog(LogDirection.error, 'خطأ في السيرفر: $e'),
      );
    } catch (e) {
      error = 'تعذر تشغيل المنفذ $port: $e';
      addLog(LogDirection.error, error!);
    }
    notifyListeners();
  }

  Future<void> stop() async {
    _autoTimer?.cancel();
    await _server?.close();
    _server = null;
    for (final c in List.of(clients)) {
      c.socket.destroy();
    }
    clients.clear();
    pending = null;
    if (isRunning) addLog(LogDirection.info, 'تم إيقاف جهاز Nami');
    isRunning = false;
    notifyListeners();
  }

  void setMode(ResponseMode value) {
    mode = value;
    notifyListeners();
  }

  void setPayAppActive(bool value) {
    payAppActive = value;
    notifyListeners();
  }

  void setDeclineReason(DeclineReason? value) {
    if (value == null) return;
    declineReason = value;
    notifyListeners();
  }

  void approve() => _respond('000', 'APPROVED');

  void decline() => _respond(declineReason.code, declineReason.english);

  // ---------------------------------------------------------------------------

  void _onClient(Socket socket) {
    final client = NamiClient(socket);
    clients.add(client);
    addLog(LogDirection.info, 'اتصل الكاشير من ${client.address}');
    socket.listen(
      (data) => _onData(client, data),
      onDone: () => _onClientClosed(client),
      onError: (e) {
        addLog(LogDirection.error, 'خطأ في اتصال ${client.address}: $e');
        _onClientClosed(client);
      },
      cancelOnError: true,
    );
  }

  void _onClientClosed(NamiClient client) {
    if (!clients.remove(client)) return;
    if (pending?.client == client) {
      _autoTimer?.cancel();
      pending = null;
      addLog(LogDirection.info,
          'انقطع الكاشير ${client.address} قبل الرد، أُلغيت العملية المعلقة');
    } else {
      addLog(LogDirection.info, 'انقطع اتصال ${client.address}');
    }
  }

  /// ecrlib sends frames without length or delimiter, so bytes are buffered
  /// until a whole frame can be read: plain JSON starts with `{`, an
  /// encrypted frame is anything else.
  void _onData(NamiClient client, List<int> data) {
    client.buffer.addAll(data);
    while (client.buffer.isNotEmpty) {
      if (client.buffer.first <= 0x20) {
        client.buffer.removeAt(0);
        continue;
      }
      final text = String.fromCharCodes(client.buffer);
      if (client.buffer.first == 0x7B) {
        final length = NamiProtocol.plainJsonLength(text);
        if (length == null) break;
        final frame = utf8.decode(client.buffer.sublist(0, length),
            allowMalformed: true);
        client.buffer.removeRange(0, length);
        _handlePlain(client, frame);
        continue;
      }
      try {
        final json = NamiProtocol.decodeEncryptedFrame(text);
        if (json == null) break;
        client.buffer.clear();
        _handleTransaction(client, json);
      } on FormatException catch (e) {
        addLog(LogDirection.error,
            'بيانات غير مفهومة من ${client.address}: ${e.message}',
            body: hexDump(client.buffer));
        client.buffer.clear();
      }
    }
    if (client.buffer.length > _maxBuffer) {
      addLog(LogDirection.error, 'بيانات ناقصة تجاوزت الحد، تم تجاهلها');
      client.buffer.clear();
    }
  }

  void _handlePlain(NamiClient client, String frame) {
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(frame) as Map<String, dynamic>;
    } catch (e) {
      addLog(LogDirection.error, 'JSON غير صالح من ${client.address}',
          body: frame);
      return;
    }
    final type = json['trxnType'];
    final crn = '${json['cashRegisterNumber'] ?? client.cashRegisterNumber ?? ''}';

    if (type == NamiProtocol.trxnRegister) {
      addLog(LogDirection.incoming, 'تسجيل الكاشير (17) رقم الصندوق $crn',
          body: _pretty.convert(json));
      client.cashRegisterNumber = crn;
      _send(
        client,
        NamiProtocol.encodePlain({
          'terminalSlNo': serialNoController.text.trim(),
          'terminalId': terminalId,
          'cashRegisterNumber': crn,
          'isDemoMode': true,
          'pType': 1,
          'trxnType': NamiProtocol.trxnRegister,
        }),
        'رد التسجيل: TID $terminalId',
      );
    } else if (type == NamiProtocol.trxnHealthCheck) {
      addLog(LogDirection.incoming, 'فحص الحالة (25)',
          body: _pretty.convert(json));
      _send(
        client,
        NamiProtocol.encodePlain({
          'cashRegisterNumber': crn,
          'terminalId': terminalId,
          'terminalSlNo': serialNoController.text.trim(),
          'trxnType': NamiProtocol.trxnHealthCheck,
          'isDemoMode': true,
          'isPayAppActive': payAppActive,
          'pType': 1,
        }),
        'رد فحص الحالة: ${payAppActive ? 'تطبيق الدفع يعمل' : 'تطبيق الدفع متوقف'}',
      );
    } else {
      addLog(LogDirection.incoming, 'رسالة بنوع غير معروف ($type)',
          body: _pretty.convert(json));
    }
  }

  void _handleTransaction(NamiClient client, Map<String, dynamic> json) {
    final NamiPurchaseData data;
    try {
      data = NamiPurchaseData.parse('${json['reqData'] ?? ''}');
    } catch (e) {
      addLog(LogDirection.error, 'تعذرت قراءة reqData: $e',
          body: _pretty.convert(json));
      return;
    }

    final receivedTid = '${json['terminalID'] ?? ''}';
    final expectedSignature = NamiProtocol.signature(data.ecrRef, terminalId);
    final txn = NamiPendingTxn(
      client: client,
      data: data,
      cashRegisterNo:
          '${json['cashRegisterNo'] ?? client.cashRegisterNumber ?? ''}',
      terminalIdReceived: receivedTid,
      terminalIdMatches: receivedTid == terminalId,
      signatureValid: json['szSignature'] == expectedSignature,
    );

    addLog(
      LogDirection.incoming,
      'طلب دفع ${data.amount.toStringAsFixed(2)} ر.س — ECR ${data.ecrRef}',
      body: '${_pretty.convert(json)}\n\nreqData:\n${data.raw}\n\n'
          'التوقيع المتوقع: $expectedSignature',
    );
    if (!txn.terminalIdMatches) {
      addLog(LogDirection.error,
          'رقم الجهاز في الطلب "$receivedTid" لا يطابق "$terminalId" (هل وصل رد التسجيل؟)');
    }
    if (!txn.signatureValid) {
      addLog(LogDirection.error, 'التوقيع لا يطابق sha256(آخر 6 أرقام من ECR + TID)');
    }
    if (pending != null) {
      addLog(LogDirection.info, 'كانت هناك عملية معلقة، استُبدلت بالجديدة');
    }

    _autoTimer?.cancel();
    pending = txn;
    notifyListeners();

    if (mode != ResponseMode.manual) {
      _autoTimer = Timer(autoReplyDelay,
          mode == ResponseMode.autoApprove ? approve : decline);
    }
  }

  void _respond(String code, String message) {
    final txn = pending;
    if (txn == null) return;
    _autoTimer?.cancel();
    pending = null;

    final body = buildNamiResponseBody(
      responseCode: code,
      responseMessage: message,
      amountMinor: txn.data.amountMinor,
      ecrRef: txn.data.ecrRef,
      terminalId: terminalId,
      merchantId: merchantIdController.text.trim(),
      stan: _stan++,
      at: DateTime.now(),
    );
    final fields = body.split(';');
    _send(
      txn.client,
      NamiProtocol.encodeTransactionResponse({
        'responseBody': NamiProtocol.toHex(body),
        'cashRegisterNumber': txn.cashRegisterNo,
        'isDemoMode': true,
        'pType': 1,
        'trxnType': NamiProtocol.trxnPurchase,
      }),
      code == '000' ? 'رد: مقبولة' : 'رد: مرفوضة ($code $message)',
      body: [for (var i = 0; i < fields.length; i++) '[$i] ${fields[i]}']
          .join('\n'),
    );
  }

  void _send(NamiClient client, List<int> bytes, String title, {String? body}) {
    try {
      client.socket.add(bytes);
      addLog(LogDirection.outgoing, title,
          body: body ?? utf8.decode(bytes, allowMalformed: true));
    } catch (e) {
      addLog(LogDirection.error, 'تعذر الإرسال إلى ${client.address}: $e');
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    _server?.close();
    for (final c in clients) {
      c.socket.destroy();
    }
    portController.dispose();
    terminalIdController.dispose();
    serialNoController.dispose();
    merchantIdController.dispose();
    super.dispose();
  }
}
