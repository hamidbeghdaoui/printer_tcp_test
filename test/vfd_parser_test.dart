import 'package:flutter_test/flutter_test.dart';
import 'package:sel_printer/src/vfd/vfd_parser.dart';
import 'package:sel_printer/src/vfd/vfd_screen_controller.dart';

void main() {
  String pad(String s) => s.padRight(20);

  test('genericLf frames as the POS writes them', () {
    final p = VfdParser();
    for (final frame in vfdSampleFrames(
        epson: false, line1: 'SAAED POS', line2: 'Total:12.50 SAR', columns: 20)) {
      p.feed(frame);
    }
    expect(p.rows, [pad('SAAED POS'), pad('Total:12.50 SAR')]);
  });

  test('epsonEscQ frames as the POS writes them', () {
    final p = VfdParser();
    for (final frame in vfdSampleFrames(
        epson: true, line1: 'SAAED POS', line2: 'www.dalseen.sa', columns: 20)) {
      p.feed(frame);
    }
    expect(p.rows, [pad('SAAED POS'), pad('www.dalseen.sa')]);
  });

  test('an ESC Q command split across reads', () {
    final p = VfdParser();
    final bytes = [0x1B, 0x51, 0x42, ...'HELLO'.codeUnits, 0x0D];
    for (final b in bytes) {
      p.feed([b]);
    }
    expect(p.rows[1], pad('HELLO'));
  });

  test('a new frame clears the old one', () {
    final p = VfdParser();
    p.feed([0x0C, ...'OLD TEXT'.codeUnits, 0x0A, ...'SECOND'.codeUnits]);
    p.feed([0x0C, ...'NEW'.codeUnits]);
    expect(p.rows, [pad('NEW'), pad('')]);
  });

  test('one-line display with epsonEscQ', () {
    final p = VfdParser(lines: 1);
    p.feed([0x1B, 0x40]);
    p.feed([0x1B, 0x51, 0x41, ...pad('0.00').codeUnits, 0x0D]);
    expect(p.rows, [pad('0.00')]);

    final events = p.feed([0x1B, 0x51, 0x42, ...'X'.codeUnits, 0x0D]);
    expect(events.single, startsWith('⚠'));
  });

  test('text wider than the display is flagged, not wrapped', () {
    final p = VfdParser(columns: 16);
    final events = p.feed([0x0C, ...pad('SAAED POS').codeUnits]);
    expect(p.rows[0], 'SAAED POS       ');
    expect(events.any((e) => e.startsWith('⚠')), isTrue);
  });

  test('cursor move US \$ x y', () {
    final p = VfdParser();
    p.feed([0x0C, 0x1F, 0x24, 5, 2, ...'AB'.codeUnits]);
    expect(p.rows[1], '    AB              ');
  });

  test('one-line frames as the POS writes them, both protocols', () {
    for (final epson in [false, true]) {
      final p = VfdParser(columns: 8, lines: 1);
      for (final frame in vfdSampleFrames(
          epson: epson, line1: '1234.56', line2: '', columns: 8, lines: 1)) {
        p.feed(frame);
      }
      expect(p.rows, ['1234.56 ']);
    }
  });

  test('detects which protocol the POS writes', () {
    expect(VfdScreenController.detectProtocol([0x0C]), VfdProtocol.genericLf);
    expect(VfdScreenController.detectProtocol([0x1B, 0x40]),
        VfdProtocol.epsonEscQ);
    expect(VfdScreenController.detectProtocol('TEXT'.codeUnits), isNull);
  });
}
