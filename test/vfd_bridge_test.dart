import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:sel_printer/src/vfd/vfd_screen_controller.dart';

/// Talks to the bridge the way dalseen_pos_desktop `SerialVfdPort.
/// _writeBridge` does: one JSON line, wait for `OK` / `ERR …`, then bytes.
void main() {
  late VfdScreenController con;
  late Socket socket;
  late StreamIterator<List<int>> incoming;

  setUp(() async {
    con = VfdScreenController(bridgePort: 0, autoStart: false);
    await con.start();
    socket = await Socket.connect('127.0.0.1', con.boundPort!);
    incoming = StreamIterator(socket);
  });

  tearDown(() async {
    socket.destroy();
    await con.stop();
    con.dispose();
  });

  Map<String, dynamic> hello({
    String port = 'COM3',
    int baud = 2400,
    int columns = 16,
    int lines = 1,
    String protocol = 'epsonEscQ',
  }) =>
      {
        'vfd_bridge': 1,
        'port': port,
        'baud': baud,
        'columns': columns,
        'lines': lines,
        'protocol': protocol,
      };

  Future<String> reply() async {
    final ok = await incoming.moveNext().timeout(const Duration(seconds: 3));
    expect(ok, isTrue);
    return utf8.decode(incoming.current).trim();
  }

  Future<void> waitFor(bool Function() done) async {
    final deadline = DateTime.now().add(const Duration(seconds: 3));
    while (!done() && DateTime.now().isBefore(deadline)) {
      await Future.delayed(const Duration(milliseconds: 20));
    }
  }

  test('same port: OK, then the bytes reach the display', () async {
    socket.write('${jsonEncode(hello())}\n');
    expect(await reply(), 'OK');
    expect(con.mismatches, isEmpty);

    socket.add([0x1B, 0x40]);
    socket.add([0x1B, 0x51, 0x41, ...'1234.56'.padRight(16).codeUnits, 0x0D]);
    await socket.flush();
    await waitFor(() => con.rows.first.startsWith('1234.56'));
    expect(con.rows, ['1234.56'.padRight(16)]);
    expect(con.connected.single.port, 'COM3');
  });

  test('the port match ignores case', () async {
    socket.write('${jsonEncode(hello(port: 'com3'))}\n');
    expect(await reply(), 'OK');
  });

  test('another port is refused, as a missing port', () async {
    socket.write('${jsonEncode(hello(port: 'COM2'))}\n');
    expect(await reply(), startsWith('ERR'));
    expect(con.connected, isEmpty);
  });

  test('different settings are accepted but listed', () async {
    socket.write('${jsonEncode(hello(baud: 9600, columns: 20, lines: 2, protocol: 'genericLf'))}\n');
    expect(await reply(), 'OK');
    expect(con.mismatches.length, 4);
  });

  test('something that is not the POS is refused', () async {
    socket.write('hello\n');
    expect(await reply(), startsWith('ERR'));
  });

  test('moving the display to another port drops the POS', () async {
    socket.write('${jsonEncode(hello())}\n');
    expect(await reply(), 'OK');
    con.portController.text = 'COM4';
    con.onPortChanged('COM4');
    await waitFor(() => con.connected.isEmpty);
    expect(con.connected, isEmpty);
  });
}
