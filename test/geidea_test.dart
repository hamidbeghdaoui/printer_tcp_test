import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sel_printer/src/geidea/geidea_screen_controller.dart';

void main() {
  late GeideaScreenController con;
  late WebSocket ws;
  late StreamIterator<dynamic> incoming;

  setUp(() async {
    con = GeideaScreenController(
      autoStart: false,
      stepDelay: const Duration(milliseconds: 10),
      wsPort: 0,
    );
    // Same as the "Port" (COM) field of the POS Geidea settings.
    con.comPortController.text = 'COM3';
    await con.start();
    ws = await WebSocket.connect('ws://127.0.0.1:${con.boundPort}/messages');
    incoming = StreamIterator(ws);
  });

  tearDown(() async {
    await ws.close();
    await con.stop();
    con.dispose();
  });

  Future<Map<String, dynamic>> next() async {
    final ok = await incoming.moveNext().timeout(const Duration(seconds: 5));
    expect(ok, isTrue);
    return jsonDecode(incoming.current as String) as Map<String, dynamic>;
  }

  // The same messages GeideaPaymentService sends.
  void sendConnect() => ws.add(jsonEncode({
        'Event': 'CONNECTION',
        'Operation': 'CONNECT',
        'ConnectionMode': 'COM',
        'ComName': 'COM3',
        'BraudRate': 38400,
        'DataBits': 8,
        'Parity': '',
      }));

  void sendPurchase() => ws.add(jsonEncode({
        'Event': 'TRANSACTION',
        'Operation': 'PURCHASE',
        'Amount': 10.5,
        'ECRNumber': '1764400000000123',
        'PrintSettings': 1,
        'AppId': '',
      }));

  test('the COM match ignores case', () async {
    con.comPortController.text = 'com3';
    sendConnect();
    expect((await next())['Event'], 'OnConnect');
  });

  test('connect, purchase, approve', () async {
    sendConnect();
    final connected = await next();
    expect(connected['Event'], 'OnConnect');

    sendPurchase();
    final swipe = await next();
    expect(swipe['Event'], 'OnTerminalAction');
    expect(swipe['TerminalAction'], 'SWIPE_OR_INSERT');

    final approving = con.approve();
    final actions = <String>[];
    Map<String, dynamic> msg;
    while ((msg = await next())['Event'] == 'OnTerminalAction') {
      actions.add(msg['TerminalAction']);
    }
    await approving;
    expect(actions,
        ['CARD_INSERTED', 'PIN_ENTRY', 'SENDING_REQUEST', 'WAITING_RESPONSE']);
    expect(msg['Event'], 'OnDataReceive');

    // GeideaResponseModel decodes JsonResult from a String, and
    // GeideaTransactionModel declares every field as String?.
    expect(msg['JsonResult'], isA<String>());
    final result = jsonDecode(msg['JsonResult']) as Map<String, dynamic>;
    expect(result.values.every((v) => v is String), isTrue);
    expect(result['PaymentStatus'], 'APPROVED');
    expect(result['ECRReferenceNumber'], '1764400000000123');
    expect(result['TransactionAmount'], '10.50');
    expect(con.pending, isNull);
  });

  test('decline sends DECLINED with the Arabic reason', () async {
    sendConnect();
    await next();
    sendPurchase();
    await next();
    unawaited(con.decline());
    Map<String, dynamic> msg;
    while ((msg = await next())['Event'] == 'OnTerminalAction') {}
    final result = jsonDecode(msg['JsonResult']) as Map<String, dynamic>;
    expect(result['PaymentStatus'], 'DECLINED');
    expect(result['TransactionResponseArabic'], con.declineReason.arabic);
  });

  test('a COM other than the terminal one gets the message the POS matches',
      () async {
    con.comPortController.text = 'COM1';
    sendConnect();
    final msg = await next();
    expect(msg['Event'], 'OnError');
    expect(msg['Message'], "Could not find file 'COM3'.");
  });

  test('busy scenario answers the purchase with BUSY', () async {
    con.setScenario(GeideaScenario.terminalBusy);
    sendConnect();
    expect((await next())['Event'], 'OnConnect');
    sendPurchase();
    final msg = await next();
    expect(msg['Event'], 'OnTerminalStatus');
    expect(msg['TerminalStatus'], 'BUSY');
  });

  test('customer cancel sends USER_CANCELLED_AND_TIMEOUT', () async {
    sendConnect();
    await next();
    sendPurchase();
    await next();
    con.cancelByCustomer();
    final msg = await next();
    expect(msg['TerminalAction'], 'USER_CANCELLED_AND_TIMEOUT');
    expect(con.pending, isNull);
  });
}
