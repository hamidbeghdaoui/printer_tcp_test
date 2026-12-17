import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../common/sim_log.dart';

/// A running app a scan can be typed into.
class ScannerTarget {
  const ScannerTarget(this.name, this.bundleId);

  final String name;
  final String bundleId;

  /// Every POS flavour's bundle id starts so (sa.dalseen.dine, sa.dalseen.pos,
  /// sa.dalseen.restaurant.pos.desktop).
  bool get isPos => bundleId.startsWith('sa.dalseen');
}

/// A barcode from the production seed account, ready to scan.
class SampleCode {
  const SampleCode(this.label, this.code);

  final String label;
  final String code;
}

/// How fast the simulated scanner types. The POS takes keys at most 300ms
/// apart for one scan (BarcodeScanService.maxGap); slower is a person typing.
enum ScanSpeed {
  fast(15, 'سريع'),
  normal(60, 'عادي'),
  slow(350, 'بطيء (يدوي)');

  const ScanSpeed(this.gapMs, this.label);

  final int gapMs;
  final String label;
}

/// The barcode scanner simulator: acts as a USB scanner (a keyboard). The
/// code typed here is pressed key by key into the POS window, then Return,
/// so the POS hears a real scan and nothing in it changes.
class ScannerScreenController extends ChangeNotifier with SimLogMixin {
  ScannerScreenController({MethodChannel? channel})
      : _channel = channel ?? const MethodChannel('sim/barcode') {
    _start();
  }

  final MethodChannel _channel;

  final TextEditingController codeField = TextEditingController();
  final FocusNode codeFocus = FocusNode();

  /// Whether macOS lets this app press keys in another (Accessibility).
  bool trusted = false;
  List<ScannerTarget> targets = [];
  String? targetId;
  ScanSpeed speed = ScanSpeed.fast;

  /// Bring the simulator back to the front after each scan, ready for the
  /// next code.
  bool comeBack = true;
  bool sending = false;
  String? error;

  /// The latest scanned codes, newest first.
  final List<String> recent = [];
  static const int _maxRecent = 8;

  static const List<SampleCode> samples = [
    SampleCode('تيشيرت قطني S', '2000000060026'),
    SampleCode('تيشيرت قطني M', '2000000060033'),
    SampleCode('تيشيرت (المنتج نفسه)', '2000000060019'),
    SampleCode('بنطال جينز 32', '2000000060125'),
    SampleCode('ثوب سعودي 54', '2000000060217'),
    SampleCode('عباءة كلاسيكية M', '2000000060293'),
    SampleCode('حذاء رياضي 42', '2000000060507'),
    SampleCode('عطر عود ملكي 100ml', '2000000060712'),
    SampleCode('مياه معدنية 330ml', '2000000060910'),
    SampleCode('تمر سكري 1kg', '2000000061054'),
    SampleCode('عسل سدر 500g', '2000000061153'),
    SampleCode('ساعة يد أسود', '2000000061184'),
    SampleCode('كود غير موجود', '1234567890128'),
  ];

  ScannerTarget? get target {
    for (final t in targets) {
      if (t.bundleId == targetId) return t;
    }
    return null;
  }

  bool get canScan => trusted && target != null && !sending;

  Future<void> _start() async {
    await checkPermission();
    await refreshTargets();
  }

  /// [prompt]: let macOS show its own «allow» dialog when not allowed yet.
  Future<void> checkPermission({bool prompt = false}) async {
    try {
      trusted = await _channel
              .invokeMethod<bool>('isTrusted', {'prompt': prompt}) ??
          false;
      if (trusted && error == _notTrusted) error = null;
    } on MissingPluginException {
      trusted = false;
      error = 'محاكي الماسح يعمل على الماك فقط';
    }
    notifyListeners();
  }

  Future<void> openSettings() async {
    await checkPermission(prompt: true);
    if (!trusted) await _channel.invokeMethod<void>('openSettings');
  }

  Future<void> refreshTargets() async {
    try {
      final raw = await _channel.invokeListMethod<Map>('targets') ?? [];
      targets = [
        for (final app in raw)
          ScannerTarget('${app['name']}', '${app['bundleId']}'),
      ]..sort((a, b) {
          if (a.isPos != b.isPos) return a.isPos ? -1 : 1;
          return a.name.toLowerCase().compareTo(b.name.toLowerCase());
        });
    } on MissingPluginException {
      targets = [];
    }
    if (target == null) {
      targetId = null;
      for (final t in targets) {
        if (t.isPos) {
          targetId = t.bundleId;
          break;
        }
      }
    }
    notifyListeners();
  }

  void selectTarget(String? bundleId) {
    targetId = bundleId;
    notifyListeners();
  }

  void selectSpeed(ScanSpeed value) {
    speed = value;
    notifyListeners();
  }

  void setComeBack(bool value) {
    comeBack = value;
    notifyListeners();
  }

  /// Scans [code], or what is in the field.
  Future<void> scan([String? code]) async {
    final text = (code ?? codeField.text).trim();
    if (text.isEmpty || sending) return;
    if (!trusted) await checkPermission();
    if (!trusted) {
      error = _notTrusted;
      notifyListeners();
      return;
    }
    final to = target;
    if (to == null) {
      error = 'شغّل نقطة البيع ثم اضغط «تحديث» واخترها';
      notifyListeners();
      return;
    }
    sending = true;
    error = null;
    notifyListeners();
    try {
      await _channel.invokeMethod<bool>('type', {
        'bundleId': to.bundleId,
        'text': text,
        'gapMs': speed.gapMs,
        'comeBack': comeBack,
      });
      addLog(
        LogDirection.outgoing,
        'مسح $text',
        body: 'إلى ${to.name} — ${speed.label}، ${text.length} حرف ثم Enter',
      );
      recent
        ..remove(text)
        ..insert(0, text);
      if (recent.length > _maxRecent) recent.removeLast();
      if (code == null) codeField.clear();
    } on PlatformException catch (e) {
      error = switch (e.code) {
        'not_trusted' => _notTrusted,
        'not_running' => '${to.name} لم يعد يعمل — اضغط «تحديث»',
        _ => e.message ?? e.code,
      };
      if (e.code == 'not_trusted') trusted = false;
      addLog(LogDirection.error, 'لم يتم المسح $text', body: error);
    } finally {
      sending = false;
      notifyListeners();
      if (!isDisposed) codeFocus.requestFocus();
    }
  }

  static const String _notTrusted =
      'اسمح للمحاكي بالتحكم في لوحة المفاتيح: إعدادات النظام ← الخصوصية والأمان ← تسهيلات الاستخدام (Accessibility) ← فعّل sel_printer';

  @override
  void dispose() {
    codeField.dispose();
    codeFocus.dispose();
    super.dispose();
  }
}
