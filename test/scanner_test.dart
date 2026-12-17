import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:sel_printer/src/common/sim_log.dart';
import 'package:sel_printer/src/scanner/scanner_screen_controller.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  const channel = MethodChannel('sim/barcode');
  final messenger =
      TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger;

  late List<MethodCall> calls;
  late bool trusted;
  late String? failWith;

  setUp(() {
    calls = [];
    trusted = true;
    failWith = null;
    messenger.setMockMethodCallHandler(channel, (call) async {
      calls.add(call);
      switch (call.method) {
        case 'isTrusted':
          return trusted;
        case 'targets':
          return [
            {'name': 'TextEdit', 'bundleId': 'com.apple.TextEdit'},
            {'name': 'DS DINE', 'bundleId': 'sa.dalseen.dine'},
          ];
        case 'type':
          if (failWith != null) throw PlatformException(code: failWith!);
          return true;
      }
      return null;
    });
  });
  tearDown(() => messenger.setMockMethodCallHandler(channel, null));

  Future<ScannerScreenController> started() async {
    final con = ScannerScreenController();
    await pumpEventQueue();
    return con;
  }

  test('the POS is listed first and chosen by itself', () async {
    final con = await started();

    expect(con.targets.map((t) => t.name), ['DS DINE', 'TextEdit']);
    expect(con.targetId, 'sa.dalseen.dine');
    expect(con.trusted, isTrue);
  });

  test('a scan types the code into the POS at the chosen speed', () async {
    final con = await started();
    con.codeField.text = ' 2000000060026 ';
    con.selectSpeed(ScanSpeed.slow);

    await con.scan();

    final typed = calls.lastWhere((c) => c.method == 'type');
    expect(typed.arguments, {
      'bundleId': 'sa.dalseen.dine',
      'text': '2000000060026',
      'gapMs': 350,
      'comeBack': true,
    });
    expect(con.codeField.text, isEmpty);
    expect(con.recent, ['2000000060026']);
    expect(con.logs.first.direction, LogDirection.outgoing);
  });

  test('without the Accessibility permission nothing is typed', () async {
    trusted = false;
    final con = await started();

    await con.scan('2000000060026');

    expect(calls.where((c) => c.method == 'type'), isEmpty);
    expect(con.error, contains('Accessibility'));
  });

  test('the POS closed meanwhile: the error says so', () async {
    final con = await started();
    failWith = 'not_running';

    await con.scan('2000000060026');

    expect(con.error, contains('DS DINE'));
    expect(con.logs.first.direction, LogDirection.error);
    expect(con.recent, isEmpty);
  });
}
