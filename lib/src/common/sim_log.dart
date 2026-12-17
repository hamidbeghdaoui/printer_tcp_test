import 'dart:io';

import 'package:flutter/foundation.dart';

enum LogDirection { incoming, outgoing, info, error }

class LogEntry {
  LogEntry(this.direction, this.title, {this.body}) : time = DateTime.now();

  final DateTime time;
  final LogDirection direction;
  final String title;
  final String? body;
}

/// How a simulated payment terminal answers a purchase request.
enum ResponseMode { manual, autoApprove, autoDecline }

/// A decline the simulated terminal can answer with.
class DeclineReason {
  const DeclineReason(this.code, this.english, this.arabic);

  final String code;
  final String english;
  final String arabic;

  static const List<DeclineReason> all = [
    DeclineReason('116', 'INSUFFICIENT FUNDS', 'رصيد غير كافٍ'),
    DeclineReason('117', 'INCORRECT PIN', 'رقم سري خاطئ'),
    DeclineReason('100', 'DO NOT HONOR', 'مرفوضة من البنك'),
    DeclineReason('190', 'CANCELLED BY USER', 'ألغاها العميل'),
  ];
}

/// Shared log list for every simulator controller, plus a guard so socket
/// callbacks that fire after dispose do not notify a dead notifier.
mixin SimLogMixin on ChangeNotifier {
  static const int _maxEntries = 300;

  final List<LogEntry> logs = [];
  bool isDisposed = false;

  @override
  void notifyListeners() {
    if (!isDisposed) super.notifyListeners();
  }

  @override
  void dispose() {
    isDisposed = true;
    super.dispose();
  }

  void addLog(LogDirection direction, String title, {String? body}) {
    logs.insert(0, LogEntry(direction, title, body: body));
    if (logs.length > _maxEntries) logs.removeLast();
    notifyListeners();
  }

  void clearLogs() {
    logs.clear();
    notifyListeners();
  }
}

/// IPv4 addresses of this machine, to show what to type in the POS settings.
Future<List<String>> localIpv4Addresses() async {
  try {
    final interfaces = await NetworkInterface.list(
      type: InternetAddressType.IPv4,
      includeLoopback: false,
    );
    return [
      for (final i in interfaces)
        for (final a in i.addresses) a.address,
    ];
  } catch (_) {
    return [];
  }
}

String hexDump(List<int> bytes, {int max = 512}) {
  final shown = bytes.length > max ? bytes.sublist(0, max) : bytes;
  final hex = shown
      .map((b) => b.toRadixString(16).padLeft(2, '0').toUpperCase())
      .join(' ');
  return bytes.length > max ? '$hex …(+${bytes.length - max})' : hex;
}
