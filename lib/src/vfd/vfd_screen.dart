import 'package:flutter/material.dart';

import '../common/sim_widgets.dart';
import 'vfd_screen_controller.dart';

class VfdScreen extends StatelessWidget {
  const VfdScreen({super.key, required this.con});

  final VfdScreenController con;

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.rtl,
      child: ListenableBuilder(
        listenable: con,
        builder: (context, _) {
          return Padding(
            padding: const EdgeInsets.all(16),
            child: Row(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                SizedBox(
                  width: 380,
                  child: SingleChildScrollView(child: _Settings(con: con)),
                ),
                const SizedBox(width: 16),
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      SectionCard(
                        title: 'شاشة العميل ${con.columns}×${con.lines}',
                        icon: Icons.tv,
                        trailing: Row(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            Text('${con.totalBytes} بايت',
                                style: const TextStyle(fontSize: 12)),
                            IconButton(
                              tooltip: 'مسح الشاشة',
                              icon:
                                  const Icon(Icons.cleaning_services_outlined),
                              onPressed: con.clearDisplay,
                            ),
                          ],
                        ),
                        child: VfdDisplay(rows: con.rows, columns: con.columns),
                      ),
                      if (con.mismatches.isNotEmpty) ...[
                        const SizedBox(height: 12),
                        ErrorBox(
                          message: 'إعدادات الكاشير تختلف عن الشاشة، وعلى جهاز '
                              'حقيقي يظهر نص خاطئ أو مقطوع:\n'
                              '${con.mismatches.map((m) => '• $m').join('\n')}',
                        ),
                      ],
                      const SizedBox(height: 16),
                      Expanded(
                        child: LogPanel(
                            entries: con.logs, onClear: con.clearLogs),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          );
        },
      ),
    );
  }
}

/// Dot-matrix style customer display: every cell is drawn, lit or not.
class VfdDisplay extends StatelessWidget {
  const VfdDisplay({super.key, required this.rows, required this.columns});

  final List<String> rows;
  final int columns;

  static const Color _lit = Color(0xFF3CFFD0);
  static const Color _unlit = Color(0xFF0E2A24);

  @override
  Widget build(BuildContext context) {
    return Directionality(
      textDirection: TextDirection.ltr,
      child: Container(
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: const Color(0xFF1B1F1E),
          borderRadius: BorderRadius.circular(12),
          border: Border.all(color: Colors.black, width: 3),
        ),
        child: Container(
          padding: const EdgeInsets.all(12),
          decoration: BoxDecoration(
            color: const Color(0xFF020807),
            borderRadius: BorderRadius.circular(6),
          ),
          child: FittedBox(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (final row in rows)
                  Padding(
                    padding: const EdgeInsets.symmetric(vertical: 3),
                    child: Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        for (var i = 0; i < columns; i++)
                          _cell(i < row.length ? row[i] : ' '),
                      ],
                    ),
                  ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _cell(String char) {
    return Container(
      width: 30,
      height: 46,
      margin: const EdgeInsets.symmetric(horizontal: 1.5),
      alignment: Alignment.center,
      color: _unlit.withValues(alpha: 0.35),
      child: Text(
        char,
        style: const TextStyle(
          fontFamily: 'Menlo',
          fontSize: 34,
          height: 1,
          color: _lit,
          shadows: [Shadow(color: _lit, blurRadius: 8)],
        ),
      ),
    );
  }
}

class _Settings extends StatelessWidget {
  const _Settings({required this.con});

  final VfdScreenController con;

  @override
  Widget build(BuildContext context) {
    final connected = con.connected;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'شاشة عرض السعر (VFD)',
          icon: Icons.tv,
          trailing: con.isRunning
              ? const StatusBadge(label: 'الجسر يعمل', color: Colors.green)
              : const StatusBadge(label: 'متوقف', color: Colors.grey),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (con.error != null) ...[
                ErrorBox(message: con.error!),
                const SizedBox(height: 12),
              ],
              TextField(
                controller: con.portController,
                textDirection: TextDirection.ltr,
                onChanged: con.onPortChanged,
                decoration: const InputDecoration(
                  labelText: 'المنفذ',
                  hintText: 'COM3',
                  helperText: 'نفس «المنفذ» في الكاشير. إن اختلف يرفض الجسر، '
                      'والكاشير يعرض «تعذّر الوصول إلى الشاشة».',
                  helperMaxLines: 3,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 12),
              _CycleRow(
                title: 'السرعة',
                value: '${con.baudRate}',
                onTap: con.nextBaud,
              ),
              _CycleRow(
                title: 'الأعمدة',
                value: '${con.columns}',
                onTap: con.nextColumns,
              ),
              _CycleRow(
                title: 'الأسطر',
                value: '${con.lines}',
                onTap: con.nextLines,
              ),
              SwitchListTile(
                contentPadding: const EdgeInsets.symmetric(horizontal: 4),
                title: const Text('بروتوكول Epson',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                subtitle: const Text('أوقفه للشاشات العامة'),
                value: con.epson,
                onChanged: con.setEpson,
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: con.testVfd,
                icon: const Icon(Icons.desktop_windows_outlined),
                label: const Text('اختبار الشاشة'),
              ),
              const SizedBox(height: 8),
              FilledButton.icon(
                onPressed: con.isRunning ? con.stop : con.start,
                icon: Icon(con.isRunning ? Icons.stop : Icons.play_arrow),
                label: Text(con.isRunning ? 'إيقاف الجسر' : 'تشغيل الجسر'),
              ),
              const SizedBox(height: 12),
              Text(
                connected.isEmpty
                    ? 'الكاشير غير متصل'
                    : 'الكاشير متصل على ${connected.map((c) => c.port).join('، ')}',
                style: TextStyle(
                  fontWeight: FontWeight.bold,
                  color: connected.isEmpty ? Colors.black54 : Colors.green,
                ),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        const InfoNote(
            'مثل جسر جيديا: الكاشير (نسخة debug) يرسل أي منفذ غير موجود في '
            'الجهاز، مثل COM3 على الماك، إلى هذا الجسر على 127.0.0.1:7700. '
            'الجسر يقبل إذا كان نفس «المنفذ» هنا، ثم يعرض النص، وينبهك إذا '
            'اختلفت السرعة أو الأعمدة أو الأسطر أو Epson.'),
      ],
    );
  }
}

/// A setting row that moves to the next choice on tap, like the rows of
/// the pos-desktop customer display pane.
class _CycleRow extends StatelessWidget {
  const _CycleRow({required this.title, required this.value, this.onTap});

  final String title;
  final String value;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    return Card(
      margin: const EdgeInsets.only(bottom: 8),
      elevation: 0,
      color: Theme.of(context).colorScheme.surfaceContainerLow,
      child: ListTile(
        onTap: onTap,
        enabled: onTap != null,
        title: Text(title, style: const TextStyle(fontWeight: FontWeight.bold)),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            Text(value, style: const TextStyle(fontSize: 15)),
            const SizedBox(width: 4),
            const Icon(Icons.chevron_left),
          ],
        ),
      ),
    );
  }
}
