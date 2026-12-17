import 'dart:convert';
import 'dart:io';

import 'package:flutter/material.dart';
import 'package:path_provider/path_provider.dart';
import 'package:sel_printer/esc_pos_renderer.dart';
import 'package:sel_printer/src/shell/shell_screen.dart';
import 'package:sel_printer/src/vfd/vfd_screen_controller.dart';

void main() {
  runApp(const SelPrinterApp());
}

class SelPrinterApp extends StatelessWidget {
  const SelPrinterApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'SEL Device Simulator',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.indigo),
        useMaterial3: true,
      ),
      home: const ShellScreen(printerPage: TcpServerPage()),
    );
  }
}

class TcpServerPage extends StatefulWidget {
  const TcpServerPage({super.key});

  @override
  State<TcpServerPage> createState() => _TcpServerPageState();
}

class _TcpServerPageState extends State<TcpServerPage> {
  final List<VirtualPrinter> _printers = [];
  List<int> _liveBytes = [];
  final List<PrintJob> _jobs = [];
  int? _selectedJobIndex;

  final TextEditingController _newPortController = TextEditingController();
  final TextEditingController _printerIpController = TextEditingController();

  @override
  void initState() {
    super.initState();
    // Default printer
    _addPrinter(9100);
  }

  @override
  void dispose() {
    for (var printer in _printers) {
      printer.server?.close();
    }
    _newPortController.dispose();
    _printerIpController.dispose();
    super.dispose();
  }

  void _addPrinter(int port) {
    if (port == VfdScreenController.defaultBridgePort) {
      _showMessage('المنفذ $port محجوز لجسر شاشة VFD، اختر منفذاً آخر.');
      return;
    }
    if (_printers.any((p) => p.port == port)) {
      _showMessage('المنفذ $port موجود بالفعل.');
      return;
    }
    setState(() {
      _printers.add(VirtualPrinter(port: port));
    });
    _startListeningFor(port);
  }

  void _removePrinter(int port) async {
    final printerIndex = _printers.indexWhere((p) => p.port == port);
    if (printerIndex == -1) return;

    final printer = _printers[printerIndex];
    await printer.server?.close();

    setState(() {
      _printers.removeAt(printerIndex);
    });
  }

  Future<void> _startListeningFor(int port) async {
    final printerIndex = _printers.indexWhere((p) => p.port == port);
    if (printerIndex == -1) return;

    final printer = _printers[printerIndex];
    if (printer.isListening) return;

    try {
      final server = await ServerSocket.bind(
        InternetAddress.anyIPv4,
        port,
        shared: true,
      );

      setState(() {
        printer.server = server;
        printer.isListening = true;
        printer.status = 'Listening';
      });

      server.listen(
        (socket) => _handleSocket(socket, port),
        onError: (error) {
          _showMessage('خطأ في منفذ $port: $error');
          setState(() {
            printer.status = 'Error';
            printer.isListening = false;
          });
        },
        onDone: () {
          setState(() {
            printer.isListening = false;
            printer.status = 'Stopped';
          });
        },
      );
    } catch (e) {
      _showMessage('تعذر تشغيل منفذ $port: $e');
      setState(() {
        printer.status = 'Error';
      });
    }
  }

  Future<void> _stopListeningFor(int port) async {
    final printerIndex = _printers.indexWhere((p) => p.port == port);
    if (printerIndex == -1) return;

    final printer = _printers[printerIndex];
    await printer.server?.close();
    setState(() {
      printer.server = null;
      printer.isListening = false;
      printer.status = 'Stopped';
      printer.activeConnections = 0;
    });
  }

  void _handleSocket(Socket socket, int port) {
    final printer = _printers.firstWhere((p) => p.port == port);

    if (printer.activeConnections >= 1) {
      // Reject concurrent connection
      socket.destroy();
      return;
    }

    printer.activeConnections += 1;
    // Force rebuild to show active count
    setState(() {});

    final jobBytes = <int>[];
    final remoteAddress = socket.remoteAddress.address;

    socket.listen(
      (data) {
        jobBytes.addAll(data);
        setState(() {
          _liveBytes = List<int>.from(jobBytes);
        });
      },
      onDone: () async {
        printer.activeConnections -= 1;
        await _persistJob(jobBytes, remoteAddress, port);
        // Update status for this printer
        if (printer.activeConnections == 0) {
          setState(() {/* update ui */});
        }
      },
      onError: (error) {
        _showMessage('خطأ في الاتصال (منفذ $port): $error');
      },
      cancelOnError: true,
    );
  }

  Future<void> _persistJob(List<int> bytes, String remote, int port) async {
    if (bytes.isEmpty) {
      return;
    }

    final receivedAt = DateTime.now();
    final fileName =
        'receipt_${_formatTimestamp(receivedAt, forFile: true)}_p$port.txt';
    final appDir = await getApplicationSupportDirectory();
    final receiptsDir = Directory('${appDir.path}/receipts');
    if (!await receiptsDir.exists()) {
      await receiptsDir.create(recursive: true);
    }
    final filePath = '${receiptsDir.path}/$fileName';
    final file = File(filePath);

    final buffer = StringBuffer()
      ..writeln('Received at: ${_formatTimestamp(receivedAt)}')
      ..writeln('Port: $port')
      ..writeln('Source: $remote')
      ..writeln('Bytes: ${bytes.length}')
      ..writeln('')
      ..writeln('--- TEXT (READABLE) ---')
      ..writeln(_readableText(bytes))
      ..writeln('')
      ..writeln('--- HEX ---')
      ..writeln(_hexView(bytes));

    await file.writeAsString(buffer.toString());

    setState(() {
      _jobs.insert(
        0,
        PrintJob(
          receivedAt: receivedAt,
          bytes: List<int>.from(bytes),
          filePath: filePath,
          source: remote,
          port: port,
        ),
      );
      // Auto select only if it's the first job or user isn't inspecting another deep in history?
      // For now just select new job for visibility
      _selectedJobIndex = 0;
    });
  }

  List<int> get _currentBytes {
    // If we have active connections on any printer, show that active stream?
    // Or just show selected job.

    // For simplicity, let's say "Live View" shows the last active data from any port
    // But currently _liveBytes is global. That's fine for single user scenario.

    if (_printers.any((p) => p.activeConnections > 0)) {
      return _liveBytes;
    }
    if (_selectedJobIndex != null && _selectedJobIndex! < _jobs.length) {
      return _jobs[_selectedJobIndex!].bytes;
    }
    return const [];
  }

  void _clearAllJobs() {
    setState(() {
      _jobs.clear();
      _selectedJobIndex = null;
    });
  }

  void _showMessage(String message) {
    if (!mounted) {
      return;
    }
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(content: Text(message)),
    );
  }

  String _formatTimestamp(DateTime dt, {bool forFile = false}) {
    String two(int value) => value.toString().padLeft(2, '0');
    String three(int value) => value.toString().padLeft(3, '0');
    if (forFile) {
      return '${dt.year}${two(dt.month)}${two(dt.day)}_${two(dt.hour)}${two(dt.minute)}${two(dt.second)}_${three(dt.millisecond)}';
    }
    return '${dt.year}-${two(dt.month)}-${two(dt.day)} ${two(dt.hour)}:${two(dt.minute)}:${two(dt.second)}.${three(dt.millisecond)}';
  }

  String _readableText(List<int> bytes) {
    final decoded = utf8.decode(bytes, allowMalformed: true);
    final buffer = StringBuffer();
    for (final codeUnit in decoded.runes) {
      // Keep NewLine (10), Return (13), Tab (9)
      if (codeUnit == 0x0A || codeUnit == 0x0D || codeUnit == 0x09) {
        buffer.writeCharCode(codeUnit);
      }
      // Printable ASCII
      else if (codeUnit >= 32 && codeUnit <= 126) {
        buffer.writeCharCode(codeUnit);
      }
      // Arabic and other unicode blocks (basic plane)
      else if (codeUnit >= 128 && codeUnit != 65533) {
        buffer.writeCharCode(codeUnit);
      }
      // Ignore Control Chars (<32) and Replacement Char (65533/0xFFFD)
    }
    return buffer.toString();
  }

  String _hexView(List<int> bytes) {
    final buffer = StringBuffer();
    for (var i = 0; i < bytes.length; i += 16) {
      final chunk =
          bytes.sublist(i, i + 16 > bytes.length ? bytes.length : i + 16);
      final offset = i.toString().padLeft(6, '0');
      buffer.write('$offset: ');
      for (final b in chunk) {
        buffer.write('${b.toRadixString(16).padLeft(2, '0').toUpperCase()} ');
      }
      buffer.writeln();
    }
    return buffer.toString();
  }

  List<String> _detectEscPosCommands(List<int> bytes) {
    final commands = <String>[];
    for (var i = 0; i < bytes.length - 1; i++) {
      final current = bytes[i];
      final next = bytes[i + 1];

      if (current == 0x1D && next == 0x56) {
        commands.add('Cut paper (GS V)');
      }
      if (current == 0x1B && next == 0x70) {
        // ESC p m t1 t2
        commands.add('Open cash drawer (ESC p)');
      }

      if (current == 0x1D && next == 0x21 && i + 2 < bytes.length) {
        final n = bytes[i + 2];
        final width = ((n >> 4) & 0x0F) + 1;
        final height = (n & 0x0F) + 1;
        commands.add('Font size (GS ! n): ${width}x$height');
      }
    }
    return commands.toSet().toList();
  }

  Color _printerStatusColor(VirtualPrinter p) {
    if (p.activeConnections > 0) return Colors.green;
    if (p.isListening) return Colors.blue;
    if (p.status == 'Error') return Colors.red;
    return Colors.grey;
  }

  @override
  Widget build(BuildContext context) {
    final bytes = _currentBytes;
    final commands = _detectEscPosCommands(bytes);
    final isLive = _printers.any((p) => p.activeConnections > 0);

    return Scaffold(
      body: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          // Left Sidebar
          SizedBox(
            width: 400,
            child: Card(
              margin: const EdgeInsets.fromLTRB(16, 16, 8, 16),
              child: Column(
                children: [
                  Container(
                    padding: const EdgeInsets.all(12),
                    decoration: BoxDecoration(
                        color: Theme.of(context).primaryColor.withOpacity(0.1),
                        borderRadius: const BorderRadius.vertical(
                            top: Radius.circular(12))),
                    child: Row(
                      children: [
                        Icon(Icons.print_outlined),
                        SizedBox(width: 8),
                        Text('الطابعات (المنافذ)',
                            style: TextStyle(fontWeight: FontWeight.bold)),
                        Spacer(),
                        Chip(
                            avatar: Icon(Icons.history, size: 16),
                            label: Text('${_jobs.length} Jobs')),
                      ],
                    ),
                  ),
                  Expanded(
                    child: _printers.isEmpty
                        ? const Center(
                            child: Text('لا توجد طابعات.\nأضف منفذ للبدء.',
                                textAlign: TextAlign.center))
                        : ListView.separated(
                            itemCount: _printers.length,
                            separatorBuilder: (_, __) =>
                                const Divider(height: 1),
                            itemBuilder: (context, index) {
                              final p = _printers[index];
                              return ListTile(
                                leading: CircleAvatar(
                                  radius: 6,
                                  backgroundColor: _printerStatusColor(p),
                                ),
                                title: Text('Port ${p.port}',
                                    style: const TextStyle(
                                        fontWeight: FontWeight.bold)),
                                subtitle: Text(
                                    p.activeConnections > 0
                                        ? 'Connected (${p.activeConnections})'
                                        : (p.isListening
                                            ? 'Listening'
                                            : p.status),
                                    style: TextStyle(
                                        fontSize: 12,
                                        color: _printerStatusColor(p))),
                                trailing: IconButton(
                                  icon: const Icon(Icons.delete_outline,
                                      size: 20),
                                  onPressed: () => _removePrinter(p.port),
                                ),
                                onTap: () {
                                  if (p.isListening)
                                    _stopListeningFor(p.port);
                                  else
                                    _startListeningFor(p.port);
                                },
                              );
                            },
                          ),
                  ),
                  Padding(
                    padding: const EdgeInsets.all(12.0),
                    child: Row(
                      children: [
                        Expanded(
                          child: SizedBox(
                            height: 48,
                            child: TextField(
                              controller: _newPortController,
                              keyboardType: TextInputType.number,
                              decoration: const InputDecoration(
                                labelText: 'Port',
                                hintText: '9100',
                                border: OutlineInputBorder(),
                                contentPadding:
                                    EdgeInsets.symmetric(horizontal: 12),
                              ),
                            ),
                          ),
                        ),
                        const SizedBox(width: 8),
                        FilledButton.icon(
                          onPressed: () {
                            final p = int.tryParse(_newPortController.text);
                            if (p != null) {
                              _addPrinter(p);
                              _newPortController.clear();
                            }
                          },
                          icon: const Icon(Icons.add),
                          label: const Text('إضافة'),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),

          // Main Content
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(0, 16, 16, 16),
              child: Column(
                children: [
                  // Split View
                  Expanded(
                    child: Row(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        // Jobs List
                        SizedBox(
                          width: 300,
                          child: Card(
                            clipBehavior: Clip.antiAlias,
                            child: Column(
                              children: [
                                ListTile(
                                  title: const Text('سجل الطباعة',
                                      style: TextStyle(
                                          fontWeight: FontWeight.bold)),
                                  trailing: IconButton(
                                    icon: const Icon(Icons.delete_sweep,
                                        color: Colors.red),
                                    onPressed:
                                        _jobs.isNotEmpty ? _clearAllJobs : null,
                                    tooltip: 'مسح السجل',
                                  ),
                                ),
                                const Divider(height: 1),
                                Expanded(
                                  child: ListView.separated(
                                    itemCount: _jobs.length,
                                    separatorBuilder: (_, __) =>
                                        const Divider(height: 1),
                                    itemBuilder: (context, index) {
                                      final job = _jobs[index];
                                      final selected =
                                          _selectedJobIndex == index;
                                      return ListTile(
                                        selected: selected,
                                        selectedTileColor: Theme.of(context)
                                            .colorScheme
                                            .primaryContainer,
                                        leading: CircleAvatar(
                                          radius: 24,
                                          backgroundColor: Theme.of(context)
                                              .colorScheme
                                              .primary,
                                          child: Text(
                                            '${job.port}',
                                            style: TextStyle(
                                                color: Theme.of(context)
                                                    .colorScheme
                                                    .onPrimary,
                                                fontWeight: FontWeight.bold,
                                                fontSize: 14),
                                          ),
                                        ),
                                        title: Text(
                                          _formatTimestamp(job.receivedAt),
                                          style: const TextStyle(
                                              fontSize: 13,
                                              fontWeight: FontWeight.bold),
                                        ),
                                        subtitle: Text(
                                          'IP: ${job.source}\nSize: ${job.bytes.length} bytes',
                                          style: const TextStyle(fontSize: 11),
                                          maxLines: 2,
                                        ),
                                        isThreeLine: true,
                                        onTap: () {
                                          setState(() {
                                            _selectedJobIndex = index;
                                          });
                                        },
                                      );
                                    },
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                        const SizedBox(width: 12),

                        // Preview / Details
                        Expanded(
                          child: DefaultTabController(
                            length: 2,
                            child: Card(
                              clipBehavior: Clip.antiAlias,
                              child: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  Container(
                                    color: Colors.grey.shade50,
                                    padding: const EdgeInsets.symmetric(
                                        horizontal: 16, vertical: 12),
                                    child: Column(
                                      children: [
                                        Row(
                                          children: [
                                            Icon(
                                                isLive
                                                    ? Icons.wifi_tethering
                                                    : Icons.data_object,
                                                color: isLive
                                                    ? Colors.green
                                                    : Colors.grey),
                                            const SizedBox(width: 8),
                                            Text(
                                              isLive
                                                  ? 'Live Stream'
                                                  : 'Job Details',
                                              style: const TextStyle(
                                                  fontWeight: FontWeight.bold),
                                            ),
                                            const Spacer(),
                                            Container(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                      horizontal: 8,
                                                      vertical: 2),
                                              decoration: BoxDecoration(
                                                color: Colors.black12,
                                                borderRadius:
                                                    BorderRadius.circular(4),
                                              ),
                                              child: Text(
                                                  '${bytes.length} Bytes',
                                                  style: const TextStyle(
                                                      fontFamily: 'monospace')),
                                            ),
                                          ],
                                        ),
                                        if (commands.isNotEmpty) ...[
                                          const SizedBox(height: 8),
                                          Wrap(
                                            spacing: 8,
                                            runSpacing: 4,
                                            children: commands
                                                .map((c) => Chip(
                                                      label: Text(c,
                                                          style:
                                                              const TextStyle(
                                                                  fontSize:
                                                                      11)),
                                                      visualDensity:
                                                          VisualDensity.compact,
                                                      padding: EdgeInsets.zero,
                                                      backgroundColor:
                                                          Colors.amber.shade100,
                                                    ))
                                                .toList(),
                                          )
                                        ]
                                      ],
                                    ),
                                  ),
                                  const Divider(height: 1),
                                  const TabBar(
                                    tabs: [
                                      Tab(
                                          icon: Icon(Icons.receipt_long),
                                          text: 'معاينة'),
                                      Tab(
                                          icon: Icon(Icons.code),
                                          text: 'تحليل (HEX)'),
                                    ],
                                  ),
                                  Expanded(
                                    child: TabBarView(
                                      children: [
                                        // Preview
                                        Container(
                                          color: Colors.grey.shade200,
                                          alignment: Alignment.topCenter,
                                          child: Center(
                                            child: Container(
                                              width: 380, // 80mm
                                              margin:
                                                  const EdgeInsets.symmetric(
                                                      vertical: 16),
                                              decoration: BoxDecoration(
                                                color: Colors.white,
                                                boxShadow: [
                                                  BoxShadow(
                                                    color: Colors.black
                                                        .withOpacity(0.1),
                                                    blurRadius: 10,
                                                    spreadRadius: 2,
                                                  ),
                                                ],
                                              ),
                                              child:
                                                  EscPosRenderer(bytes: bytes),
                                            ),
                                          ),
                                        ),

                                        // Hex View
                                        Column(
                                          children: [
                                            Expanded(
                                              child: SingleChildScrollView(
                                                padding:
                                                    const EdgeInsets.all(16),
                                                child: SelectableText(
                                                  _hexView(bytes),
                                                  style: const TextStyle(
                                                    fontFamily: 'Menlo',
                                                    fontSize: 12,
                                                  ),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ],
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
                  ),
                ],
              ),
            ),
          ),
        ],
      ),
    );
  }
}

class VirtualPrinter {
  final int port;
  ServerSocket? server;
  bool isListening = false;
  int activeConnections = 0;
  String status = 'Stopped';

  VirtualPrinter({required this.port});
}

class PrintJob {
  PrintJob({
    required this.receivedAt,
    required this.bytes,
    required this.filePath,
    required this.source,
    required this.port,
  });

  final DateTime receivedAt;
  final List<int> bytes;
  final String filePath;
  final String source;
  final int port;
}
