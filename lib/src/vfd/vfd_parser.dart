enum _State { normal, esc, escQ, escQText, us, usMoveX, usMoveY }

/// Streaming interpreter for customer-display (VFD) bytes. Bytes may arrive
/// split across reads, so the state carries over between [feed] calls.
///
/// Covers what the POS `VfdService` sends:
/// * genericLf: `0C` clear, line 1 text, `0A`, line 2 text.
/// * epsonEscQ: `1B 40` init, `1B 51 41 <text> 0D` (upper line),
///   `1B 51 42 <text> 0D` (lower line).
/// Plus the common extras `0D` CR, `0B` home, `08` BS, `09` HT and
/// `1F 24 x y` cursor move.
class VfdParser {
  VfdParser({this.columns = 20, this.lines = 2}) {
    _cells = _blank();
  }

  int columns;
  int lines;
  int row = 0;
  int col = 0;

  late List<List<int>> _cells;
  _State _state = _State.normal;
  int _escQLine = 0;
  final List<int> _escQText = [];
  int _moveX = 0;
  bool _overflowWarned = false;

  List<String> get rows => [for (final r in _cells) String.fromCharCodes(r)];

  List<List<int>> _blank() =>
      List.generate(lines, (_) => List.filled(columns, 0x20));

  void resize({required int columns, required int lines}) {
    this.columns = columns;
    this.lines = lines;
    reset();
  }

  void reset() {
    _cells = _blank();
    row = 0;
    col = 0;
    _state = _State.normal;
    _escQText.clear();
  }

  /// Applies [bytes] to the display and returns a readable line per command.
  List<String> feed(List<int> bytes) {
    final events = <String>[];
    final text = StringBuffer();
    void flushText() {
      if (text.isEmpty) return;
      events.add('نص "${text.toString()}"');
      text.clear();
    }

    for (final b in bytes) {
      switch (_state) {
        case _State.normal:
          if (b >= 0x20 && b <= 0x7E) {
            text.writeCharCode(b);
            _put(b, events);
            continue;
          }
          flushText();
          switch (b) {
            case 0x1B:
              _state = _State.esc;
            case 0x1F:
              _state = _State.us;
            case 0x0C:
              _clear();
              events.add('0C مسح الشاشة');
            case 0x0A:
              _newLine();
              events.add('0A سطر جديد');
            case 0x0D:
              col = 0;
              events.add('0D بداية السطر');
            case 0x0B:
              row = 0;
              col = 0;
              events.add('0B المؤشر للبداية');
            case 0x08:
              if (col > 0) col--;
              events.add('08 رجوع خانة');
            case 0x09:
              if (col < columns) col++;
              events.add('09 تقدم خانة');
            case 0x00:
              break;
            default:
              events.add('⚠ بايت غير مدعوم ${_hex(b)}');
          }
        case _State.esc:
          if (b == 0x40) {
            _clear();
            events.add('1B 40 تهيئة (ESC @)');
            _state = _State.normal;
          } else if (b == 0x51) {
            _state = _State.escQ;
          } else {
            events.add('⚠ أمر ESC غير مدعوم: 1B ${_hex(b)}');
            _state = _State.normal;
          }
        case _State.escQ:
          if (b == 0x41 || b == 0x42) {
            _escQLine = b == 0x41 ? 0 : 1;
            _escQText.clear();
            _state = _State.escQText;
          } else {
            events.add('⚠ أمر ESC Q غير مدعوم: 1B 51 ${_hex(b)}');
            _state = _State.normal;
          }
        case _State.escQText:
          if (b == 0x0D) {
            _setLine(_escQLine, _escQText, events);
            _state = _State.normal;
          } else if (_escQText.length >= 256) {
            events.add('⚠ ESC Q بدون 0D في النهاية، تم تجاهله');
            _escQText.clear();
            _state = _State.normal;
          } else {
            _escQText.add(b);
          }
        case _State.us:
          if (b == 0x24) {
            _state = _State.usMoveX;
          } else {
            events.add('⚠ أمر US غير مدعوم: 1F ${_hex(b)}');
            _state = _State.normal;
          }
        case _State.usMoveX:
          _moveX = b;
          _state = _State.usMoveY;
        case _State.usMoveY:
          col = (_moveX - 1).clamp(0, columns - 1);
          row = (b - 1).clamp(0, lines - 1);
          events.add('1F 24 تحريك المؤشر إلى عمود $_moveX سطر $b');
          _state = _State.normal;
      }
    }
    flushText();
    return events;
  }

  void _put(int b, List<String> events) {
    if (col >= columns) {
      if (!_overflowWarned) {
        events.add('⚠ النص أطول من $columns خانة في السطر ${row + 1}، الزائد لا يظهر');
        _overflowWarned = true;
      }
      return;
    }
    _cells[row][col] = b;
    col++;
  }

  void _clear() {
    _cells = _blank();
    row = 0;
    col = 0;
    _overflowWarned = false;
  }

  /// LF is treated as a new line (row + 1, column 0), which is how the POS
  /// genericLf mode uses it. Past the last row the display scrolls up.
  void _newLine() {
    col = 0;
    _overflowWarned = false;
    if (row + 1 < lines) {
      row++;
    } else {
      _cells
        ..removeAt(0)
        ..add(List.filled(columns, 0x20));
    }
  }

  void _setLine(int line, List<int> bytes, List<String> events) {
    final label = line == 0 ? 'A (السطر العلوي)' : 'B (السطر السفلي)';
    final shown = String.fromCharCodes(bytes);
    if (line >= lines) {
      events.add('⚠ 1B 51 42 لسطر غير موجود (الشاشة سطر واحد): "$shown"');
      return;
    }
    if (bytes.length > columns) {
      events.add('⚠ نص السطر ${line + 1} أطول من $columns خانة');
    }
    final cells = List.filled(columns, 0x20);
    for (var i = 0; i < bytes.length && i < columns; i++) {
      final b = bytes[i];
      cells[i] = b >= 0x20 && b <= 0x7E ? b : 0x3F;
    }
    _cells[line] = cells;
    row = line;
    col = bytes.length.clamp(0, columns);
    events.add('1B 51 ${line == 0 ? '41' : '42'} $label "$shown"');
  }

  static String _hex(int b) => b.toRadixString(16).padLeft(2, '0').toUpperCase();
}

/// The exact writes of the POS `VfdService._writeMessageInternal`, used by
/// the test button so the screen can be checked without a POS.
List<List<int>> vfdSampleFrames({
  required bool epson,
  required String line1,
  required String line2,
  required int columns,
  int lines = 2,
}) {
  List<int> pad(String s) =>
      s.padRight(columns).substring(0, columns).codeUnits;
  if (lines == 1) {
    return epson
        ? [
            [0x1B, 0x40],
            [0x1B, 0x51, 0x41, ...pad(line1), 0x0D],
          ]
        : [
            [0x0C],
            pad(line1),
          ];
  }
  if (epson) {
    return [
      [0x1B, 0x40],
      [0x1B, 0x51, 0x41, ...pad(line1), 0x0D],
      [0x1B, 0x51, 0x42, ...pad(line2), 0x0D],
    ];
  }
  return [
    [0x0C],
    pad(line1),
    [0x0A],
    pad(line2),
  ];
}
