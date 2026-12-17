import 'package:flutter/material.dart';

import '../common/sim_log.dart';
import '../common/sim_widgets.dart';
import 'geidea_screen_controller.dart';

class GeideaScreen extends StatelessWidget {
  const GeideaScreen({super.key, required this.con});

  final GeideaScreenController con;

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
                    children: [
                      _PendingCard(con: con),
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

class _Settings extends StatelessWidget {
  const _Settings({required this.con});

  final GeideaScreenController con;

  @override
  Widget build(BuildContext context) {
    final ip = con.localIps.isEmpty ? '—' : con.localIps.join('  /  ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'إعدادات جيديا في الكاشير',
          icon: Icons.contactless,
          trailing: con.isRunning
              ? const StatusBadge(label: 'يعمل', color: Colors.green)
              : const StatusBadge(label: 'متوقف', color: Colors.grey),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (con.error != null) ...[
                ErrorBox(message: con.error!),
                const SizedBox(height: 12),
              ],
              ReadOnlyField(
                label: 'آيبي (IP)',
                value: ip,
                helper: 'اكتبه في حقل «آيبي» في الكاشير',
              ),
              const SizedBox(height: 16),
              TextField(
                controller: con.comPortController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                  labelText: 'منفذ (Port)',
                  helperText: 'نفس قيمة «منفذ» في الكاشير (اسم COM مثل COM1). '
                      'إن اختلفت يرد الجهاز: Could not find file',
                  helperMaxLines: 3,
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 16),
              FilledButton.icon(
                onPressed: con.isRunning ? con.stop : con.start,
                icon: Icon(con.isRunning ? Icons.stop : Icons.play_arrow),
                label: Text(con.isRunning ? 'إيقاف' : 'تشغيل'),
              ),
              const SizedBox(height: 12),
              InfoNote(con.notice ??
                  'الكاشير يتصل على ws://IP:${con.wsPort}/messages '
                      '(${con.wsPort} ثابت في التطبيق)'),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionCard(
          title: 'سلوك الجهاز',
          icon: Icons.tune,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<GeideaScenario>(
                initialValue: con.scenario,
                isExpanded: true,
                decoration: InputDecoration(
                  labelText: 'السيناريو',
                  helperText: con.scenario.description,
                  helperMaxLines: 3,
                  border: const OutlineInputBorder(),
                ),
                items: [
                  for (final s in GeideaScenario.values)
                    DropdownMenuItem(value: s, child: Text(s.label)),
                ],
                onChanged: con.setScenario,
              ),
              const SizedBox(height: 12),
              const Text('الرد على عملية الدفع:'),
              const SizedBox(height: 6),
              ResponseModeSelector(value: con.mode, onChanged: con.setMode),
              const SizedBox(height: 12),
              DropdownButtonFormField<DeclineReason>(
                initialValue: con.declineReason,
                isExpanded: true,
                decoration: const InputDecoration(
                    labelText: 'سبب الرفض', border: OutlineInputBorder()),
                items: [
                  for (final r in DeclineReason.all)
                    DropdownMenuItem(
                        value: r, child: Text('${r.code} — ${r.arabic}')),
                ],
                onChanged: con.setDeclineReason,
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionCard(
          title: 'بيانات الإيصال (في الرد فقط)',
          icon: Icons.badge_outlined,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              TextField(
                controller: con.terminalIdController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                    labelText: 'رقم الجهاز TID', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: con.merchantNameController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                    labelText: 'اسم التاجر', border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        _Clients(con: con),
      ],
    );
  }
}

class _Clients extends StatelessWidget {
  const _Clients({required this.con});

  final GeideaScreenController con;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: 'الكاشير المتصل (${con.clients.length})',
      icon: Icons.computer,
      child: con.clients.isEmpty
          ? const Text('لا يوجد', style: TextStyle(color: Colors.black54))
          : Column(
              children: [
                for (final c in con.clients)
                  ListTile(
                    dense: true,
                    contentPadding: EdgeInsets.zero,
                    title: Text(c.address, textDirection: TextDirection.ltr),
                    subtitle: Text(c.comName == null
                        ? 'لم يرسل CONNECT بعد'
                        : 'طلب المنفذ ${c.comName}'),
                  ),
              ],
            ),
    );
  }
}

class _PendingCard extends StatelessWidget {
  const _PendingCard({required this.con});

  final GeideaScreenController con;

  @override
  Widget build(BuildContext context) {
    final txn = con.pending;
    if (txn == null) {
      return const SectionCard(
        title: 'عملية الدفع الحالية',
        icon: Icons.credit_card,
        child: Padding(
          padding: EdgeInsets.symmetric(vertical: 24),
          child: Center(
            child: Text('بانتظار طلب دفع من الكاشير…',
                style: TextStyle(color: Colors.black54)),
          ),
        ),
      );
    }
    final busy = txn.processing;
    Widget action(String label, IconData icon, Color color, VoidCallback onTap) {
      return SizedBox(
        width: 190,
        height: 44,
        child: FilledButton.icon(
          style: FilledButton.styleFrom(backgroundColor: color),
          onPressed: busy ? null : onTap,
          icon: Icon(icon),
          label: Text(label),
        ),
      );
    }

    return SectionCard(
      title: 'عملية الدفع الحالية',
      icon: Icons.credit_card,
      child: Row(
        children: [
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  txn.amount == null
                      ? 'بدون مبلغ'
                      : '${txn.amount!.toStringAsFixed(2)} ر.س',
                  style: const TextStyle(
                      fontSize: 32, fontWeight: FontWeight.bold),
                ),
                const SizedBox(height: 8),
                Text('ECR: ${txn.ecrNumber}'),
                const SizedBox(height: 8),
                Row(
                  children: [
                    if (busy)
                      const SizedBox(
                        width: 14,
                        height: 14,
                        child: CircularProgressIndicator(strokeWidth: 2),
                      ),
                    if (busy) const SizedBox(width: 8),
                    Text('حالة الجهاز: ${txn.stage ?? '-'}'),
                  ],
                ),
              ],
            ),
          ),
          Wrap(
            direction: Axis.vertical,
            spacing: 8,
            children: [
              action('قبول', Icons.check, Colors.green, con.approve),
              action('رفض', Icons.close, Colors.red, con.decline),
              action('العميل ألغى / مهلة', Icons.timer_off, Colors.orange,
                  con.cancelByCustomer),
              action('خروج من الرقم السري', Icons.pin, Colors.blueGrey,
                  con.pinQuit),
            ],
          ),
        ],
      ),
    );
  }
}
