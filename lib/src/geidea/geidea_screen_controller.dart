import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';

import '../common/sim_log.dart';

/// What the simulated Geidea bridge answers to CONNECT / PURCHASE. Each
/// error is one the POS (`GeideaPaymentService.listenForResponses`) handles
/// in its own way. "COM not found" needs no scenario: it is sent whenever
/// the POS asks for a COM other than [GeideaScreenController.comPortController].
enum GeideaScenario {
  normal('طبيعي',
      'يقبل الاتصال وينتظر منك «قبول» أو «رفض» (أو يرد تلقائياً حسب اختيارك).'),
  portAlreadyOpen('منفذ COM مفتوح مسبقاً',
      'يرفض الاتصال بخطأ أن المنفذ مفتوح. الكاشير يعرض: افصل الجهاز وأعد توصيله.'),
  accessDenied('رفض الوصول للمنفذ',
      'يرفض الاتصال بخطأ رفض الوصول. الكاشير يتجاهل هذا الخطأ، فتبقى نافذة الدفع تنتظر.'),
  terminalBusy('الجهاز مشغول BUSY',
      'يقبل الاتصال ثم يرد على الدفع بأن الجهاز مشغول. الكاشير يعرض: أغلق شاشة الطباعة أو ألغِ العملية.');

  const GeideaScenario(this.label, this.description);
  final String label;

  /// What the simulator answers and what the POS should show.
  final String description;
}

class GeideaClient {
  GeideaClient(this.socket, this.address);

  final WebSocket socket;
  final String address;
  String? comName;
}

class GeideaPendingTxn {
  GeideaPendingTxn({
    required this.client,
    required this.amount,
    required this.ecrNumber,
  }) : receivedAt = DateTime.now();

  final GeideaClient client;
  final double? amount;
  final String ecrNumber;
  final DateTime receivedAt;
  bool processing = false;
  String? stage;
}

/// Simulates the Geidea ECR bridge: a WebSocket server on
/// `ws://<ip>:5000/messages` speaking the JSON events of
/// `GeideaPaymentService` in the POS.
class GeideaScreenController extends ChangeNotifier with SimLogMixin {
  GeideaScreenController({
    bool autoStart = true,
    this.stepDelay = const Duration(milliseconds: 700),
    this.wsPort = 5000,
  }) {
    _init(autoStart);
  }

  /// Delay between terminal actions (card inserted, PIN, ...).
  final Duration stepDelay;

  /// Fixed in the POS: `GeideaPaymentService` always opens
  /// `ws://<ip>:5000/messages`. Only tests pass another value.
  final int wsPort;
  static const JsonEncoder _pretty = JsonEncoder.withIndent('  ');

  /// The COM the simulated terminal sits on. Same as the "Port" field of
  /// the POS Geidea settings (which holds a COM name, default COM1).
  final comPortController = TextEditingController(text: 'COM1');
  final terminalIdController = TextEditingController(text: '0100012345');
  final merchantNameController =
      TextEditingController(text: 'GEIDEA SIMULATOR');

  final List<HttpServer> _servers = [];
  final List<GeideaClient> clients = [];
  bool isRunning = false;
  String? error;
  String? notice;
  List<String> localIps = [];
  List<String> listeningOn = [];
  ResponseMode mode = ResponseMode.manual;
  GeideaScenario scenario = GeideaScenario.normal;
  DeclineReason declineReason = DeclineReason.all.first;
  GeideaPendingTxn? pending;
  int _stan = 1;
  Timer? _autoTimer;

  int? get boundPort => _servers.isEmpty ? null : _servers.first.port;

  Future<void> _init(bool autoStart) async {
    localIps = await localIpv4Addresses();
    notifyListeners();
    if (autoStart) await start();
  }

  Future<void> start() async {
    if (isRunning) return;
    error = null;
    notice = null;
    listeningOn = [];
    try {
      await _bind(InternetAddress.anyIPv4.address);
    } on SocketException catch (e) {
      // On macOS, AirPlay Receiver holds *:5000. A bind on one address still
      // works next to it, and connections to that address reach us first.
      localIps = await localIpv4Addresses();
      for (final address in [...localIps, '127.0.0.1']) {
        try {
          await _bind(address);
        } catch (_) {}
      }
      if (_servers.isEmpty) {
        error = 'تعذر تشغيل المنفذ $wsPort: ${e.osError?.message ?? e.message}';
      } else {
        notice = 'المنفذ $wsPort العام مشغول (على الماك يستخدمه AirPlay '
            'Receiver)، فالمحاكي يستمع على عناوين الجهاز مباشرة. '
            'لا تحتاج تطفئ AirPlay.';
      }
    } catch (e) {
      error = 'تعذر تشغيل المنفذ $wsPort: $e';
    }
    if (isDisposed) {
      for (final s in _servers) {
        await s.close(force: true);
      }
      return;
    }
    if (_servers.isNotEmpty) {
      isRunning = true;
      addLog(LogDirection.info,
          'جسر Geidea يستمع على ${listeningOn.map((a) => 'ws://$a:$wsPort/messages').join('  و  ')}');
    }
    if (error != null) addLog(LogDirection.error, error!);
    notifyListeners();
  }

  Future<void> _bind(String address) async {
    final server = await HttpServer.bind(address, wsPort);
    _servers.add(server);
    listeningOn.add(address);
    server.listen(
      _onRequest,
      onError: (e) => addLog(LogDirection.error, 'خطأ في السيرفر: $e'),
    );
  }

  Future<void> stop() async {
    _autoTimer?.cancel();
    // Not awaited: a POS that never answers the close frame must not stall
    // the stop button.
    for (final c in List.of(clients)) {
      c.socket.close();
    }
    clients.clear();
    for (final s in _servers) {
      await s.close(force: true);
    }
    _servers.clear();
    listeningOn = [];
    notice = null;
    pending = null;
    if (isRunning) addLog(LogDirection.info, 'تم إيقاف جسر Geidea');
    isRunning = false;
    notifyListeners();
  }

  void setMode(ResponseMode value) {
    mode = value;
    notifyListeners();
  }

  void setScenario(GeideaScenario? value) {
    if (value == null) return;
    scenario = value;
    notifyListeners();
  }

  void setDeclineReason(DeclineReason? value) {
    if (value == null) return;
    declineReason = value;
    notifyListeners();
  }

  Future<void> approve() => _finish(approved: true);

  Future<void> decline() => _finish(approved: false);

  /// The customer cancels on the terminal, or the terminal times out.
  void cancelByCustomer() {
    final txn = pending;
    if (txn == null) return;
    _autoTimer?.cancel();
    pending = null;
    _sendAction(txn.client, 'USER_CANCELLED_AND_TIMEOUT');
  }

  /// The customer leaves the PIN screen.
  Future<void> pinQuit() async {
    final txn = pending;
    if (txn == null || txn.processing) return;
    _autoTimer?.cancel();
    txn.processing = true;
    for (final action in ['CARD_INSERTED', 'PIN_ENTRY']) {
      if (!_stillPending(txn)) return;
      txn.stage = action;
      _sendAction(txn.client, action);
      await Future.delayed(stepDelay);
    }
    if (!_stillPending(txn)) return;
    pending = null;
    _sendAction(txn.client, 'PIN_QUIT');
  }

  // ---------------------------------------------------------------------------

  Future<void> _onRequest(HttpRequest request) async {
    if (request.uri.path != '/messages' ||
        !WebSocketTransformer.isUpgradeRequest(request)) {
      addLog(LogDirection.info,
          'طلب HTTP غير متوقع: ${request.method} ${request.uri}');
      request.response
        ..statusCode = HttpStatus.notFound
        ..write('Geidea simulator: connect to ws://<ip>:$wsPort/messages');
      await request.response.close();
      return;
    }
    final address =
        request.connectionInfo?.remoteAddress.address ?? 'غير معروف';
    final WebSocket socket;
    try {
      socket = await WebSocketTransformer.upgrade(request);
    } catch (e) {
      addLog(LogDirection.error, 'فشل فتح WebSocket من $address: $e');
      return;
    }
    final client = GeideaClient(socket, address);
    clients.add(client);
    addLog(LogDirection.info, 'اتصل الكاشير من $address');
    socket.listen(
      (message) => _onMessage(client, message),
      onDone: () => _onClosed(client),
      onError: (e) {
        addLog(LogDirection.error, 'خطأ في اتصال $address: $e');
        _onClosed(client);
      },
      cancelOnError: true,
    );
  }

  void _onClosed(GeideaClient client) {
    if (!clients.remove(client)) return;
    if (pending?.client == client) {
      _autoTimer?.cancel();
      pending = null;
      addLog(LogDirection.info,
          'أغلق الكاشير الاتصال قبل الرد، أُلغيت العملية المعلقة');
    } else {
      addLog(LogDirection.info, 'انقطع اتصال ${client.address}');
    }
  }

  void _onMessage(GeideaClient client, dynamic message) {
    final text = message is String
        ? message
        : utf8.decode(message as List<int>, allowMalformed: true);
    final Map<String, dynamic> json;
    try {
      json = jsonDecode(text) as Map<String, dynamic>;
    } catch (_) {
      addLog(LogDirection.error, 'رسالة ليست JSON من ${client.address}',
          body: text);
      return;
    }
    final event = json['Event'];
    final operation = json['Operation'];
    addLog(LogDirection.incoming, '$event / $operation',
        body: _pretty.convert(json));

    if (event == 'CONNECTION' && operation == 'CONNECT') {
      _onConnect(client, '${json['ComName'] ?? ''}');
    } else if (event == 'CONNECTION' && operation == 'DISCONNECT') {
      // The bridge closes its COM port; nothing is sent back.
    } else if (event == 'TRANSACTION' && operation == 'PURCHASE') {
      _onPurchase(client, json);
    } else {
      addLog(LogDirection.info, 'عملية غير مدعومة في المحاكي: $operation');
    }
  }

  void _onConnect(GeideaClient client, String comName) {
    client.comName = comName;
    final terminalCom = comPortController.text.trim();
    if (comName.toUpperCase() != terminalCom.toUpperCase()) {
      // What the real bridge answers when the COM does not exist.
      addLog(LogDirection.info,
          'الكاشير طلب $comName والجهاز موصول على $terminalCom');
      _sendError(client, "Could not find file '$comName'.");
      return;
    }
    switch (scenario) {
      case GeideaScenario.portAlreadyOpen:
        _sendError(client, "'PortName' cannot be set while the port is open.");
      case GeideaScenario.accessDenied:
        _sendError(client, "Access to the path '$comName' is denied.");
      case GeideaScenario.normal:
      case GeideaScenario.terminalBusy:
        _send(client, {'Event': 'OnConnect', 'Message': 'Connected to $comName'},
            'OnConnect');
    }
  }

  void _onPurchase(GeideaClient client, Map<String, dynamic> json) {
    if (scenario == GeideaScenario.terminalBusy) {
      _send(
        client,
        {
          'Event': 'OnTerminalStatus',
          'TerminalStatus': 'BUSY',
          'Message': 'Terminal is busy',
        },
        'OnTerminalStatus: BUSY',
      );
      return;
    }
    if (pending != null) {
      addLog(LogDirection.info, 'كانت هناك عملية معلقة، استُبدلت بالجديدة');
    }
    _autoTimer?.cancel();
    final txn = GeideaPendingTxn(
      client: client,
      amount: (json['Amount'] as num?)?.toDouble(),
      ecrNumber: '${json['ECRNumber'] ?? ''}',
    );
    pending = txn;
    txn.stage = 'SWIPE_OR_INSERT';
    _sendAction(client, 'SWIPE_OR_INSERT');

    if (mode != ResponseMode.manual) {
      _autoTimer = Timer(stepDelay,
          mode == ResponseMode.autoApprove ? approve : decline);
    }
  }

  bool _stillPending(GeideaPendingTxn txn) =>
      pending == txn && clients.contains(txn.client);

  Future<void> _finish({required bool approved}) async {
    final txn = pending;
    if (txn == null || txn.processing) return;
    _autoTimer?.cancel();
    txn.processing = true;
    notifyListeners();

    for (final action in [
      'CARD_INSERTED',
      'PIN_ENTRY',
      'SENDING_REQUEST',
      'WAITING_RESPONSE',
    ]) {
      if (!_stillPending(txn)) return;
      txn.stage = action;
      _sendAction(txn.client, action);
      await Future.delayed(stepDelay);
    }
    if (!_stillPending(txn)) return;
    pending = null;

    final result = _transactionResult(txn, approved);
    _send(
      txn.client,
      {
        'Event': 'OnDataReceive',
        'Message': approved ? 'Transaction approved' : 'Transaction declined',
        'JsonResult': jsonEncode(result),
      },
      approved
          ? 'OnDataReceive: APPROVED'
          : 'OnDataReceive: DECLINED (${declineReason.english})',
      body: _pretty.convert(result),
    );
  }

  /// Every value is a String: `GeideaTransactionModel` declares all its
  /// fields as `String?`.
  Map<String, String> _transactionResult(GeideaPendingTxn txn, bool approved) {
    final now = DateTime.now();
    String two(int v) => v.toString().padLeft(2, '0');
    final stamp = '${two(now.year % 100)}${two(now.month)}${two(now.day)}'
        '${two(now.hour)}${two(now.minute)}${two(now.second)}';
    final stan = (_stan++).toString().padLeft(6, '0');
    return {
      'PaymentStatus': approved ? 'APPROVED' : 'DECLINED',
      'ECRReferenceNumber': txn.ecrNumber,
      'TransactionAmount': (txn.amount ?? 0).toStringAsFixed(2),
      'TransactionResponse': approved ? '000' : declineReason.code,
      'TransactionResponseEnglish': approved ? 'APPROVED' : declineReason.english,
      'TransactionResponseArabic': approved ? 'مقبولة' : declineReason.arabic,
      'ResponseCodeDescription': approved ? 'Approved' : declineReason.english,
      'PrimaryAccountNumber': '484783******1234',
      'TransactionSTAN': stan,
      'RetrievalReferenceNumber': '${now.millisecondsSinceEpoch}'.substring(1),
      'TransactionDateTime': stamp,
      'CardExpiryDate': '2812',
      'CardAcceptorTerminalId': terminalIdController.text.trim(),
      'CardScheme': 'mada',
      'TransactionType': '00',
      'TransactionTypeAsReadable': 'PURCHASE',
      'POSEntryMode': 'CONTACTLESS',
      'AID': 'A0000002281010',
      'MerchantNameEnglish': merchantNameController.text.trim(),
      'MerchantNameArabic': 'محاكي جيديا',
      'TerminalVersion': 'SIM-1.0',
    };
  }

  void _sendAction(GeideaClient client, String action) {
    _send(
      client,
      {
        'Event': 'OnTerminalAction',
        'TerminalAction': action,
        'Message': action,
      },
      'OnTerminalAction: $action',
    );
  }

  void _sendError(GeideaClient client, String message) {
    _send(client, {'Event': 'OnError', 'Message': message}, 'OnError: $message');
  }

  void _send(GeideaClient client, Map<String, dynamic> json, String title,
      {String? body}) {
    try {
      client.socket.add(jsonEncode(json));
      addLog(LogDirection.outgoing, title, body: body ?? _pretty.convert(json));
    } catch (e) {
      addLog(LogDirection.error, 'تعذر الإرسال إلى ${client.address}: $e');
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _autoTimer?.cancel();
    for (final c in clients) {
      c.socket.close();
    }
    for (final s in _servers) {
      s.close(force: true);
    }
    comPortController.dispose();
    terminalIdController.dispose();
    merchantNameController.dispose();
    super.dispose();
  }
}
