import 'dart:convert';

import 'package:crypto/crypto.dart';

/// Wire format of a Nami terminal over TCP, as the POS speaks it through
/// `ecrlib` (package_nami, lib/src/services/connection/tcpip.dart):
///
/// * Register (trxnType 17) and health check (trxnType 25) travel as plain
///   JSON in both directions.
/// * A transaction request travels as `xor(hex(json))`.
/// * A transaction response must travel as `xor(json)` and its JSON must hold
///   `responseBody` = hex of the `;`-separated result fields.
class NamiProtocol {
  NamiProtocol._();

  static const String xorKey = 'F293A091D0104091BFD51F24CD02E4C6';
  static const int trxnRegister = 17;
  static const int trxnHealthCheck = 25;
  static const int trxnPurchase = 0;

  static String xor(String input) {
    final key = xorKey.codeUnits;
    return String.fromCharCodes(List.generate(
      input.length,
      (i) => input.codeUnitAt(i) ^ key[i % key.length],
    ));
  }

  static String toHex(String input) => utf8
      .encode(input)
      .map((b) => b.toRadixString(16).padLeft(2, '0'))
      .join();

  static String fromHex(String hex) {
    final bytes = <int>[
      for (var i = 0; i + 1 < hex.length; i += 2)
        int.parse(hex.substring(i, i + 2), radix: 16),
    ];
    return utf8.decode(bytes, allowMalformed: true);
  }

  static final RegExp _hex = RegExp(r'^[0-9a-fA-F]*$');

  /// Length of the first complete plain JSON object at the start of [text],
  /// or null if it is not complete yet.
  static int? plainJsonLength(String text) {
    var depth = 0;
    var inString = false;
    var escaped = false;
    for (var i = 0; i < text.length; i++) {
      final c = text[i];
      if (inString) {
        if (escaped) {
          escaped = false;
        } else if (c == r'\') {
          escaped = true;
        } else if (c == '"') {
          inString = false;
        }
        continue;
      }
      if (c == '"') {
        inString = true;
      } else if (c == '{') {
        depth++;
      } else if (c == '}') {
        depth--;
        if (depth == 0) return i + 1;
      }
    }
    return null;
  }

  /// Decodes an encrypted transaction frame (`xor(hex(json))`).
  /// Returns null while the frame is still incomplete, and throws
  /// [FormatException] when the bytes can never become a valid frame.
  static Map<String, dynamic>? decodeEncryptedFrame(String text) {
    final hex = xor(text);
    if (!_hex.hasMatch(hex)) {
      throw const FormatException('ليست بيانات Hex بعد فك XOR');
    }
    if (hex.length.isOdd) return null;
    final json = fromHex(hex);
    if (json.isNotEmpty && !json.startsWith('{')) {
      throw const FormatException('الطلب بعد فك التشفير ليس JSON');
    }
    if (plainJsonLength(json) != json.length) return null;
    return jsonDecode(json) as Map<String, dynamic>;
  }

  static List<int> encodePlain(Map<String, dynamic> json) =>
      utf8.encode(jsonEncode(json));

  static List<int> encodeTransactionResponse(Map<String, dynamic> json) =>
      xor(jsonEncode(json)).codeUnits;

  static String signature(String ecrRef, String terminalId) {
    final uniqueNo =
        ecrRef.length >= 6 ? ecrRef.substring(ecrRef.length - 6) : ecrRef;
    return sha256.convert(utf8.encode(uniqueNo + terminalId)).toString();
  }

  static String formatDateTime(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.day)}${two(t.month)}${two(t.year % 100)}'
        '${two(t.hour)}${two(t.minute)}${two(t.second)}';
  }
}

/// `reqData` after hex decoding: `ddMMyyHHmmss;000000001025;1!;<ecrRef>!;`
class NamiPurchaseData {
  NamiPurchaseData({
    required this.dateTime,
    required this.amountMinor,
    required this.printPref,
    required this.ecrRef,
    required this.raw,
  });

  final String dateTime;
  final int amountMinor;
  final String printPref;
  final String ecrRef;
  final String raw;

  double get amount => amountMinor / 100;

  static NamiPurchaseData parse(String hexReqData) {
    final raw = NamiProtocol.fromHex(hexReqData);
    final parts = raw.split(';');
    if (parts.length < 4) {
      throw FormatException('reqData غير مكتمل: $raw');
    }
    return NamiPurchaseData(
      dateTime: parts[0],
      amountMinor: int.parse(parts[1]),
      printPref: parts[2].replaceAll('!', ''),
      ecrRef: parts[3].replaceAll('!', ''),
      raw: raw,
    );
  }
}

/// Builds the `;`-separated result the POS splits in
/// `NamiPaymentService.handleSuccess`: index 1 = transaction type (`A1`),
/// index 2 = response code (`000` = approved), index 3 = message, then the
/// rest of `Transactionlabels` in order. The layout follows how the POS reads
/// it; index 0 is not read by the POS.
String buildNamiResponseBody({
  required String responseCode,
  required String responseMessage,
  required int amountMinor,
  required String ecrRef,
  required String terminalId,
  required String merchantId,
  required int stan,
  required DateTime at,
}) {
  final approved = responseCode == '000';
  final stanStr = stan.toString().padLeft(6, '0');
  final fields = <String>[
    '${NamiProtocol.trxnPurchase}', // 0  (not read by the POS)
    'A1', // 1  Transaction type
    responseCode, // 2  Response Code
    responseMessage, // 3  Response Message
    '484783******1234', // 4  PAN Number
    amountMinor.toString().padLeft(12, '0'), // 5  Transaction Amount
    '5999', // 6  Buss Code
    stanStr, // 7  Stan No
    NamiProtocol.formatDateTime(at), // 8  Date & Time
    '2812', // 9  Card Exp Date
    '${at.millisecondsSinceEpoch % 1000000000000}'.padLeft(12, '0'), // 10 RRN
    approved ? stanStr : '', // 11 Auth Code
    terminalId, // 12 TID
    merchantId, // 13 MID
    '000001', // 14 Batch No
    'A0000002281010', // 15 AID (mada)
    '', // 16 Application Cryptogram
    '', // 17 CID
    '', // 18 CVR
    '', // 19 TVR
    '', // 20 TSI
    '', // 21 Kernal ID
    '', // 22 PAR
    '', // 23 Suffix
    'C', // 24 Card Entry Mode (contactless)
    '5999', // 25 Merchant Category Code
    '00', // 26 Terminal Transaction Type
    'mada', // 27 Scheme Label
    '', // 28 Product Info
    'SIM-1.0', // 29 Application Version
    '', // 30 Disclaimer
    'NAMI SIMULATOR', // 31 Merchant Name
    'RIYADH', // 32 Merchant Address
    '', // 33 Merchant Name Arabic Hex Data
    '', // 34 Merchant Address Arabic Hex Data
    ecrRef, // 35 ECR Transaction Reference Number
    '', // 36 Signature
  ];
  return fields.join(';');
}
