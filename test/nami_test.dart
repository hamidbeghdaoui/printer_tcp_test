import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:crypto/crypto.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sel_printer/src/common/sim_log.dart';
import 'package:sel_printer/src/nami/nami_protocol.dart';
import 'package:sel_printer/src/nami/nami_screen_controller.dart';

/// Independent copy of what ecrlib (package_nami) does on the POS side, so
/// the simulator is checked against the client and not against itself.
class EcrlibClient {
  static const _key = 'F293A091D0104091BFD51F24CD02E4C6';

  static String encryptDecrypt(String input) {
    final keyBytes = _key.codeUnits;
    return String.fromCharCodes(List.generate(
        input.length, (i) => input.codeUnitAt(i) ^ keyBytes[i % keyBytes.length]));
  }

  static String stringToHex(String input) => utf8
      .encode(input)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  static String hexToString(String hex) {
    final bytes = <int>[];
    for (var i = 0; i < hex.length; i += 2) {
      bytes.add(int.parse(hex.substring(i, i + 2), radix: 16));
    }
    return String.fromCharCodes(bytes);
  }

  static List<int> encodeTransaction(Map<String, dynamic> json) =>
      encryptDecrypt(stringToHex(jsonEncode(json))).codeUnits;

  /// Mirrors TcpConnect._setupSocketListeners.
  static Object decode(List<int> data) {
    final utf8String = utf8.decode(data);
    final xored = encryptDecrypt(utf8String);
    if (xored.contains('responseBody')) {
      final decoded = jsonDecode(xored);
      return hexToString(decoded['responseBody']).replaceAll('ï¿½', ';');
    }
    return jsonDecode(utf8String) as Map<String, dynamic>;
  }

  static String signature(String uniqueNo, String terminalId) =>
      sha256.convert(utf8.encode(uniqueNo + terminalId)).toString();
}

Map<String, dynamic> purchaseRequest({
  required String terminalId,
  String cashRegister = '00000007',
  String uniqueNo = '123456',
  int amountMinor = 1050,
}) {
  final ecrRef = '$cashRegister$uniqueNo';
  final reqData =
      '291126120000;${amountMinor.toString().padLeft(12, '0')};1!;$ecrRef!;';
  return {
    'cashRegisterNo': cashRegister,
    'reqData': EcrlibClient.stringToHex(reqData),
    'trxnType': 0,
    'terminalID': terminalId,
    'isDemoMode': true,
    'szSignature': EcrlibClient.signature(uniqueNo, terminalId),
  };
}

void main() {
  group('NamiProtocol', () {
    test('decodes a transaction frame encoded like ecrlib', () {
      final req = purchaseRequest(terminalId: '80012345');
      final bytes = EcrlibClient.encodeTransaction(req);
      final decoded =
          NamiProtocol.decodeEncryptedFrame(String.fromCharCodes(bytes));
      expect(decoded, req);

      final data = NamiPurchaseData.parse(decoded!['reqData']);
      expect(data.amountMinor, 1050);
      expect(data.amount, 10.5);
      expect(data.ecrRef, '00000007123456');
      expect(data.printPref, '1');
    });

    test('waits on a partial frame and rejects garbage', () {
      final bytes =
          EcrlibClient.encodeTransaction(purchaseRequest(terminalId: 'T1'));
      final half = String.fromCharCodes(bytes.sublist(0, bytes.length ~/ 2));
      expect(NamiProtocol.decodeEncryptedFrame(half), isNull);
      expect(() => NamiProtocol.decodeEncryptedFrame('zz!!'),
          throwsFormatException);
    });

    test('signature matches EncryptionUtil.getSha256Hash', () {
      expect(NamiProtocol.signature('00000007123456', '80012345'),
          EcrlibClient.signature('123456', '80012345'));
    });

    test('response is read by ecrlib the way the POS expects', () {
      final body = buildNamiResponseBody(
        responseCode: '000',
        responseMessage: 'APPROVED',
        amountMinor: 1050,
        ecrRef: '00000007123456',
        terminalId: '80012345',
        merchantId: 'M1',
        stan: 3,
        at: DateTime(2026, 11, 29, 12),
      );
      final bytes = NamiProtocol.encodeTransactionResponse({
        'responseBody': NamiProtocol.toHex(body),
        'cashRegisterNumber': '00000007',
        'isDemoMode': true,
        'pType': 1,
        'trxnType': 0,
      });
      final text = EcrlibClient.decode(bytes) as String;
      final resp = text.split(';');
      // NamiPaymentService.handleSuccess reads these indexes.
      expect(resp[1], 'A1');
      expect(resp[2], '000');
      expect(resp[3], 'APPROVED');
      // 36 labels in Transactionlabels, starting at index 1.
      expect(resp.length, 37);
      expect(resp[35], '00000007123456');
    });
  });

  group('NamiScreenController over TCP', () {
    late NamiScreenController con;
    late Socket socket;
    late StreamIterator<List<int>> incoming;

    setUp(() async {
      con = NamiScreenController(autoStart: false);
      con.portController.text = '0';
      await con.start();
      socket = await Socket.connect('127.0.0.1', con.boundPort!);
      incoming = StreamIterator(socket);
    });

    tearDown(() async {
      socket.destroy();
      await con.stop();
      con.dispose();
    });

    Future<Object> next() async {
      final ok = await incoming.moveNext().timeout(const Duration(seconds: 5));
      expect(ok, isTrue);
      return EcrlibClient.decode(incoming.current);
    }

    test('register, health check, purchase and approve', () async {
      socket.add(utf8.encode(
          jsonEncode({'cashRegisterNumber': '00000007', 'trxnType': 17})));
      final register = await next() as Map<String, dynamic>;
      expect(register['trxnType'], 17);
      expect(register['terminalId'], '80012345');
      expect(register['cashRegisterNumber'], '00000007');

      socket.add(utf8.encode(jsonEncode({
        'cashRegisterNumber': '00000007',
        'terminalId': '80012345',
        'terminalSlno': 'x',
        'trxnType': 25,
        'isDemoMode': true,
      })));
      final health = await next() as Map<String, dynamic>;
      expect(health['trxnType'], 25);
      expect(health['isPayAppActive'], true);

      final bytes = EcrlibClient.encodeTransaction(
          purchaseRequest(terminalId: '80012345'));
      // Split in two writes to check the server buffers the frame.
      socket.add(bytes.sublist(0, 40));
      await socket.flush();
      await Future.delayed(const Duration(milliseconds: 50));
      socket.add(bytes.sublist(40));

      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (con.pending == null && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
      expect(con.pending, isNotNull);
      expect(con.pending!.data.amount, 10.5);
      expect(con.pending!.terminalIdMatches, isTrue);
      expect(con.pending!.signatureValid, isTrue);

      con.approve();
      final resp = (await next() as String).split(';');
      expect(resp[1], 'A1');
      expect(resp[2], '000');
      expect(con.pending, isNull);
    });

    test('decline answers with the chosen reason', () async {
      con.setDeclineReason(DeclineReason.all[1]);
      socket.add(EcrlibClient.encodeTransaction(
          purchaseRequest(terminalId: 'wrong')));
      final deadline = DateTime.now().add(const Duration(seconds: 5));
      while (con.pending == null && DateTime.now().isBefore(deadline)) {
        await Future.delayed(const Duration(milliseconds: 20));
      }
      expect(con.pending!.terminalIdMatches, isFalse);

      con.decline();
      final resp = (await next() as String).split(';');
      expect(resp[2], DeclineReason.all[1].code);
      expect(resp[3], DeclineReason.all[1].english);
    });
  });
}
