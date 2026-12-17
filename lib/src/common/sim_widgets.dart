import 'package:flutter/material.dart';

import 'sim_log.dart';

class SectionCard extends StatelessWidget {
  const SectionCard({
    super.key,
    required this.title,
    required this.icon,
    required this.child,
    this.trailing,
    this.expand = false,
  });

  final String title;
  final IconData icon;
  final Widget child;
  final Widget? trailing;
  final bool expand;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    return Card(
      clipBehavior: Clip.antiAlias,
      margin: EdgeInsets.zero,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        mainAxisSize: expand ? MainAxisSize.max : MainAxisSize.min,
        children: [
          Container(
            color: scheme.primary.withValues(alpha: 0.08),
            padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
            child: Row(
              children: [
                Icon(icon, size: 20),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    title,
                    style: const TextStyle(fontWeight: FontWeight.bold),
                  ),
                ),
                if (trailing != null) trailing!,
              ],
            ),
          ),
          if (expand)
            Expanded(child: child)
          else
            Padding(padding: const EdgeInsets.all(12), child: child),
        ],
      ),
    );
  }
}

class StatusBadge extends StatelessWidget {
  const StatusBadge({super.key, required this.label, required this.color});

  final String label;
  final Color color;

  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: color.withValues(alpha: 0.5)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          CircleAvatar(radius: 4, backgroundColor: color),
          const SizedBox(width: 6),
          Text(label, style: TextStyle(color: color, fontSize: 12)),
        ],
      ),
    );
  }
}

/// A value the user copies into the POS settings, shown like a field.
class ReadOnlyField extends StatelessWidget {
  const ReadOnlyField({
    super.key,
    required this.label,
    required this.value,
    this.helper,
  });

  final String label;
  final String value;
  final String? helper;

  @override
  Widget build(BuildContext context) {
    return InputDecorator(
      decoration: InputDecoration(
        labelText: label,
        helperText: helper,
        helperMaxLines: 3,
        border: const OutlineInputBorder(),
        filled: true,
        fillColor: Colors.amber.shade50,
      ),
      child: Directionality(
        textDirection: TextDirection.ltr,
        child: SelectableText(
          value,
          style: const TextStyle(fontFamily: 'Menlo', fontSize: 15),
        ),
      ),
    );
  }
}

class InfoNote extends StatelessWidget {
  const InfoNote(this.text, {super.key});

  final String text;

  @override
  Widget build(BuildContext context) {
    return Row(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        const Icon(Icons.info_outline, size: 16, color: Colors.blueGrey),
        const SizedBox(width: 6),
        Expanded(
          child: Text(text,
              style: const TextStyle(fontSize: 12, color: Colors.black54)),
        ),
      ],
    );
  }
}

class ErrorBox extends StatelessWidget {
  const ErrorBox({super.key, required this.message});

  final String message;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.all(10),
      decoration: BoxDecoration(
        color: Colors.red.shade50,
        borderRadius: BorderRadius.circular(8),
        border: Border.all(color: Colors.red.shade200),
      ),
      child: SelectableText(
        message,
        style: TextStyle(color: Colors.red.shade900, fontSize: 12),
      ),
    );
  }
}

class ResponseModeSelector extends StatelessWidget {
  const ResponseModeSelector({
    super.key,
    required this.value,
    required this.onChanged,
  });

  final ResponseMode value;
  final ValueChanged<ResponseMode> onChanged;

  @override
  Widget build(BuildContext context) {
    return SegmentedButton<ResponseMode>(
      showSelectedIcon: false,
      segments: const [
        ButtonSegment(value: ResponseMode.manual, label: Text('يدوي')),
        ButtonSegment(value: ResponseMode.autoApprove, label: Text('قبول تلقائي')),
        ButtonSegment(value: ResponseMode.autoDecline, label: Text('رفض تلقائي')),
      ],
      selected: {value},
      onSelectionChanged: (s) => onChanged(s.first),
    );
  }
}

class LogPanel extends StatelessWidget {
  const LogPanel({super.key, required this.entries, required this.onClear});

  final List<LogEntry> entries;
  final VoidCallback onClear;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: 'السجل (${entries.length})',
      icon: Icons.receipt_long,
      expand: true,
      trailing: IconButton(
        tooltip: 'مسح السجل',
        icon: const Icon(Icons.delete_sweep, color: Colors.red),
        onPressed: entries.isEmpty ? null : onClear,
      ),
      child: entries.isEmpty
          ? const Center(child: Text('لا يوجد شيء بعد'))
          : ListView.separated(
              itemCount: entries.length,
              separatorBuilder: (_, __) => const Divider(height: 1),
              itemBuilder: (context, index) => _LogTile(entry: entries[index]),
            ),
    );
  }
}

class _LogTile extends StatelessWidget {
  const _LogTile({required this.entry});

  final LogEntry entry;

  static String _time(DateTime t) {
    String two(int v) => v.toString().padLeft(2, '0');
    return '${two(t.hour)}:${two(t.minute)}:${two(t.second)}.'
        '${t.millisecond.toString().padLeft(3, '0')}';
  }

  (IconData, Color) get _style => switch (entry.direction) {
        LogDirection.incoming => (Icons.south_west, Colors.blue),
        LogDirection.outgoing => (Icons.north_east, Colors.green),
        LogDirection.info => (Icons.info_outline, Colors.blueGrey),
        LogDirection.error => (Icons.error_outline, Colors.red),
      };

  @override
  Widget build(BuildContext context) {
    final (icon, color) = _style;
    final header = Row(
      children: [
        Icon(icon, size: 16, color: color),
        const SizedBox(width: 8),
        Text(
          _time(entry.time),
          style: const TextStyle(
              fontFamily: 'Menlo', fontSize: 11, color: Colors.black54),
        ),
        const SizedBox(width: 8),
        Expanded(
          child: Text(entry.title,
              style: TextStyle(fontSize: 13, color: color.shade800OrSelf)),
        ),
      ],
    );
    if (entry.body == null || entry.body!.isEmpty) {
      return Padding(
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        child: header,
      );
    }
    return ExpansionTile(
      dense: true,
      tilePadding: const EdgeInsets.symmetric(horizontal: 12),
      childrenPadding: const EdgeInsets.fromLTRB(12, 0, 36, 12),
      title: header,
      expandedAlignment: Alignment.centerLeft,
      children: [
        Directionality(
          textDirection: TextDirection.ltr,
          child: SelectableText(
            entry.body!,
            style: const TextStyle(fontFamily: 'Menlo', fontSize: 11),
          ),
        ),
      ],
    );
  }
}

extension on Color {
  Color get shade800OrSelf => this is MaterialColor
      ? (this as MaterialColor).shade800
      : this;
}
