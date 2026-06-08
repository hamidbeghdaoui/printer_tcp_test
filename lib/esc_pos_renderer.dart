import 'dart:typed_data';
import 'package:flutter/material.dart';
import 'package:image/image.dart' as img;

class EscPosRenderer extends StatelessWidget {
  final List<int> bytes;
  final ScrollController? scrollController;

  const EscPosRenderer({
    super.key,
    required this.bytes,
    this.scrollController,
  });

  @override
  Widget build(BuildContext context) {
    try {
      final parser = EscPosParser(bytes);
      final widgets = parser.parse();

      return Container(
        color: Colors.white,
        width: double.infinity,
        padding: const EdgeInsets.all(16.0),
        child: ListView(
          controller: scrollController,
          children: [
            ...widgets,
            const SizedBox(height: 50), // Paper cut simulation
          ],
        ),
      );
    } catch (e, stack) {
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              const Icon(Icons.error_outline, color: Colors.red, size: 48),
              const SizedBox(height: 16),
              const Text('Error parsing receipt preview:',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 8),
              Text(e.toString(),
                  textAlign: TextAlign.center,
                  style: const TextStyle(color: Colors.red)),
              if (bytes.isNotEmpty) ...[
                const SizedBox(height: 8),
                Text('Data length: ${bytes.length} bytes'),
              ],
            ],
          ),
        ),
      );
    }
  }
}

class EscPosParser {
  final List<int> _bytes;
  int _pos = 0;

  // Current state
  TextStyle _currentStyle = const TextStyle(
    fontFamily: 'Courier',
    color: Colors.black,
    fontSize: 16,
    height: 1.2,
  );
  TextAlign _currentAlign = TextAlign.start;
  final StringBuffer _buffer = StringBuffer();
  final List<Widget> _output = [];

  EscPosParser(this._bytes);

  List<Widget> parse() {
    _output.clear();
    _resetState();

    while (_pos < _bytes.length) {
      int b = _bytes[_pos++];

      if (b == 0x1B) {
        // ESC
        _handleEsc();
      } else if (b == 0x1D) {
        // GS
        _handleGs();
      } else if (b == 0x0A) {
        // LF (Line Feed)
        _flushBuffer();
        // Sometimes LF is just a line break, sometimes it prints text.
        // For existing buffer, we already flushed.
        // We might want to add a small vertical space if buffer was empty?
      } else if (b == 0x0D) {
        // CR (Carriage Return)
        // Usually ignored in favor of LF
      } else {
        // Printable char (simplified - assumes Latin/ASCII)
        // TODO: extensive charset support
        if (b >= 32 && b <= 126) {
          _buffer.writeCharCode(b);
        } else if (b >= 128) {
          // Extended ASCII - pass through for now, might need CP437 decoding
          _buffer.writeCharCode(b);
        }
      }
    }
    _flushBuffer();
    return _output;
  }

  void _resetState() {
    _pos = 0;
    _resetStyles();
  }

  void _resetStyles() {
    _buffer.clear();
    _currentStyle = const TextStyle(
      fontFamily: 'Courier',
      color: Colors.black,
      fontSize: 16,
      height: 1.2,
    );
    _currentAlign = TextAlign.start;
  }

  void _flushBuffer() {
    if (_buffer.isNotEmpty) {
      _output.add(
        Text(
          _buffer.toString(),
          style: _currentStyle,
          textAlign: _currentAlign,
        ),
      );
      _buffer.clear();
    }
  }

  void _handleEsc() {
    if (_pos >= _bytes.length) return;
    int cmd = _bytes[_pos++];

    switch (cmd) {
      case 0x40: // ESC @ (Initialize)
        _flushBuffer();
        _resetStyles();
        break;
      case 0x21: // ESC ! n (Select print mode)
        // Master style control
        if (_pos < _bytes.length) {
          int n = _bytes[_pos++];
          // Parse n for Bold (bit 3), Double Height (bit 4), Double Width (bit 5), Underline (bit 7)
          _updateStyleFromMode(n);
        }
        break;
      case 0x61: // ESC a n (Justification)
        if (_pos < _bytes.length) {
          int n = _bytes[_pos++];
          _flushBuffer();
          if (n == 0 || n == 48) _currentAlign = TextAlign.start;
          if (n == 1 || n == 49) _currentAlign = TextAlign.center;
          if (n == 2 || n == 50) _currentAlign = TextAlign.end;
        }
        break;
      case 0x2A: // ESC * m nL nH d1...dk (Bit image)
        _handleEscStar();
        break;
      case 0x70: // ESC p m t1 t2 (Open Drawer)
        if (_pos + 3 <= _bytes.length) {
          _pos += 3; // Consume m, t1, t2
          _flushBuffer();
          _output.add(
            Container(
              margin: const EdgeInsets.symmetric(vertical: 8),
              padding: const EdgeInsets.all(8),
              decoration: BoxDecoration(
                border: Border.all(color: Colors.green),
                borderRadius: BorderRadius.circular(4),
                color: Colors.green.withOpacity(0.1),
              ),
              child: const Row(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.point_of_sale, color: Colors.green),
                  SizedBox(width: 8),
                  Text(
                    'OPEN CASH DRAWER',
                    style: TextStyle(
                      color: Colors.green,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        break;
      case 0x4A: // ESC J n (Print and feed paper)
        if (_pos < _bytes.length) _pos++; // Consume n
        _flushBuffer();
        break;
      case 0x64: // ESC d n (Print and feed n lines)
        if (_pos < _bytes.length) _pos++; // Consume n
        _flushBuffer();
        break;
      case 0x32: // ESC 2 (Select default line spacing)
        break;
      case 0x33: // ESC 3 n (Set line spacing)
        if (_pos < _bytes.length) _pos++; // Consume n
        break;
      case 0x3D: // ESC = n (Select peripheral device)
        if (_pos < _bytes.length) _pos++;
        break;
      case 0x42: // ESC B (Define characters) - simplified skip
      case 0x52: // ESC R (Select international charset)
      case 0x74: // ESC t (Select character code table)
        if (_pos < _bytes.length) _pos++;
        break;
      // Add more ESC commands as needed
    }
  }

  void _handleGs() {
    if (_pos >= _bytes.length) return;
    int cmd = _bytes[_pos++];

    switch (cmd) {
      case 0x56: // GS V
        if (_pos < _bytes.length) {
          int m = _bytes[_pos++];
          bool isFunctionB = (m == 65 || m == 66);
          if (isFunctionB) {
            if (_pos < _bytes.length) _pos++; // Consume n
          }

          _flushBuffer();
          _output.add(
            Container(
              margin: const EdgeInsets.symmetric(vertical: 12),
              child: Row(
                children: [
                  const Icon(Icons.cut, color: Colors.red, size: 20),
                  const SizedBox(width: 8),
                  Expanded(
                    child: CustomPaint(
                      painter: DashedLinePainter(color: Colors.red),
                      size: const Size(double.infinity, 1),
                    ),
                  ),
                  const SizedBox(width: 8),
                  Text(
                    'CUT PAPER',
                    style: TextStyle(
                      color: Colors.red,
                      fontSize: 10,
                      fontWeight: FontWeight.bold,
                    ),
                  ),
                ],
              ),
            ),
          );
        }
        break;
      case 0x21: // GS ! n (Select character size)
        if (_pos < _bytes.length) {
          int n = _bytes[_pos++];
          // double width/height based on n
          // bits 0-3 height, 4-7 width
          _updateSize(n);
        }
        break;
      case 0x76: // GS v 0 m xL xH yL yH d1...dk (Raster bit image)
        if (_pos < _bytes.length) {
          int sub = _bytes[_pos++];
          if (sub == 0x30) {
            // '0'
            _handleGsV0();
          }
        }
        break;
      case 0x57: // GS W nL nH (Set printing area width)
      case 0x50: // GS P x y (Set motion units)
      case 0x4C: // GS L nL nH (Set left margin)
        if (_pos + 1 < _bytes.length) _pos += 2; // Consume 2 bytes
        break;
      // Add more GS commands
    }
  }

  void _updateStyleFromMode(int n) {
    _flushBuffer();
    bool bold = (n & 8) != 0;
    // double height/width logic simplified
    double fontSize = 16.0;
    if ((n & 16) != 0) fontSize *= 2; // Double height
    // Width is handled by transform usually, but let's just use font size for simplicity

    _currentStyle = _currentStyle.copyWith(
      fontWeight: bold ? FontWeight.bold : FontWeight.normal,
      fontSize: fontSize,
      decoration:
          (n & 128) != 0 ? TextDecoration.underline : TextDecoration.none,
    );
  }

  void _updateSize(int n) {
    _flushBuffer();
    // 0-3 vertical expansion, 4-7 horizontal
    // For now simple scaling
    int gsH = (n & 0x0F);
    double scale = 1.0 + gsH;
    _currentStyle = _currentStyle.copyWith(fontSize: 16.0 * scale);
  }

  void _handleEscStar() {
    // ESC * m nL nH d1...dk
    if (_pos + 3 > _bytes.length) return;
    int m = _bytes[_pos++];
    int nL = _bytes[_pos++];
    int nH = _bytes[_pos++];
    int n = nL + nH * 256;

    // Bytes to read? Depends on m
    // m=0: 8-dot single density. k = n.
    // m=1: 8-dot double density. k = n.
    // m=32: 24-dot single density. k = n * 3.
    // m=33: 24-dot double density. k = n * 3.

    int k = n;
    int density = 8;
    if (m == 32 || m == 33) {
      k = n * 3;
      density = 24;
    }

    if (_pos + k > _bytes.length) return;

    List<int> imgData = _bytes.sublist(_pos, _pos + k);
    _pos += k;

    // Rendering "ESC *" is complex because it's column-based (vertical slices).
    // For valid preview we try to create an image or a custom painter.
    // Simplified: Just add a placeholder or try to parse

    _flushBuffer();
    _output.add(Container(
      color: Colors.grey[200],
      padding: const EdgeInsets.all(4),
      child: Text(
          '[Image ESC * mode=$m w=$n density=$density dataLen=${imgData.length}]'),
    ));
    // Implementation of actual rendering would require creating a bitmap from column-format data.
  }

  void _handleGsV0() {
    // GS v 0 m xL xH yL yH d1...dk
    if (_pos + 5 > _bytes.length) return;
    int m = _bytes[_pos++];
    int xL = _bytes[_pos++];
    int xH = _bytes[_pos++];
    int yL = _bytes[_pos++];
    int yH = _bytes[_pos++];

    int widthBytes = xL + xH * 256;
    int heightBits = yL + yH * 256;

    int k = widthBytes * heightBits;

    if (_pos + k > _bytes.length) {
      // Not enough data?
      return;
    }

    Uint8List rasterData = Uint8List.fromList(_bytes.sublist(_pos, _pos + k));
    _pos += k;

    int width = widthBytes * 8;
    int height = heightBits;

    if (width <= 0 || height <= 0) {
      _flushBuffer();
      _output.add(const Text('[Invalid Image Dimensions]'));
      return;
    }

    // Using 'image' package to construct the image
    img.Image image = img.Image(width: width, height: height, numChannels: 4);

    // Initialize standard white background (optional) or transparent
    // ESC/POS is usually black on white paper.
    // Let's assume white paper.
    for (var p in image) {
      p.r = 255;
      p.g = 255;
      p.b = 255;
      p.a = 255; // White
    }

    for (int y = 0; y < height; y++) {
      for (int xByte = 0; xByte < widthBytes; xByte++) {
        int byteIndex = y * widthBytes + xByte;
        if (byteIndex >= rasterData.length) break;
        int b = rasterData[byteIndex];

        for (int bit = 0; bit < 8; bit++) {
          // Bit 7 is leftmost dot within byte
          bool isBlack = ((b >> (7 - bit)) & 1) == 1;
          if (isBlack) {
            int x = xByte * 8 + bit;
            if (x < width) {
              image.setPixelRgba(x, y, 0, 0, 0, 255); // Black
            }
          }
        }
      }
    }

    // Convert to PNG for Flutter display
    List<int> png = img.encodePng(image);

    double scaleX = 1.0;
    double scaleY = 1.0;
    if (m == 1 || m == 49) scaleX = 2.0;
    if (m == 2 || m == 50) scaleY = 2.0;
    if (m == 3 || m == 51) {
      scaleX = 2.0;
      scaleY = 2.0;
    }

    _flushBuffer();
    _output.add(Image.memory(
      Uint8List.fromList(png),
      fit: BoxFit.fill, // Allow stretching for double width/height
      width: width.toDouble() * scaleX,
      height: height.toDouble() * scaleY,
    ));
  }
}

class DashedLinePainter extends CustomPainter {
  final Color color;

  DashedLinePainter({required this.color});

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()
      ..color = color
      ..strokeWidth = 1
      ..style = PaintingStyle.stroke;

    double dashWidth = 5;
    double dashSpace = 3;
    double startX = 0;

    while (startX < size.width) {
      canvas.drawLine(
        Offset(startX, 0),
        Offset(startX + dashWidth, 0),
        paint,
      );
      startX += dashWidth + dashSpace;
    }
  }

  @override
  bool shouldRepaint(covariant CustomPainter oldDelegate) => false;
}
