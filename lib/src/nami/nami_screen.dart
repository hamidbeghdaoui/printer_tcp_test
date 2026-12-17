import 'package:flutter/material.dart';

import '../common/sim_log.dart';
import '../common/sim_widgets.dart';
import 'nami_screen_controller.dart';

class NamiScreen extends StatelessWidget {
  const NamiScreen({super.key, required this.con});

  final NamiScreenController con;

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

  final NamiScreenController con;

  @override
  Widget build(BuildContext context) {
    final ip = con.localIps.isEmpty ? '—' : con.localIps.join('  /  ');
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'إعدادات نامي في الكاشير',
          icon: Icons.point_of_sale,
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
                controller: con.portController,
                enabled: !con.isRunning,
                textDirection: TextDirection.ltr,
                keyboardType: TextInputType.number,
                decoration: const InputDecoration(
                  labelText: 'منفذ (Port)',
                  helperText: 'نفس قيمة «منفذ» في الكاشير (الافتراضي 6666)',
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
              const InfoNote('طريقة الربط في الكاشير: TCP'),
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
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('تطبيق الدفع يعمل (رد فحص الحالة)'),
                value: con.payAppActive,
                onChanged: con.setPayAppActive,
              ),
              const SizedBox(height: 8),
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
          title: 'بيانات الجهاز (يرسلها في التسجيل والرد)',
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
                controller: con.serialNoController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                    labelText: 'الرقم التسلسلي', border: OutlineInputBorder()),
              ),
              const SizedBox(height: 12),
              TextField(
                controller: con.merchantIdController,
                textDirection: TextDirection.ltr,
                decoration: const InputDecoration(
                    labelText: 'رقم التاجر MID', border: OutlineInputBorder()),
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionCard(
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
                        title:
                            Text(c.address, textDirection: TextDirection.ltr),
                        subtitle: Text(c.cashRegisterNumber == null
                            ? 'لم يسجّل بعد'
                            : 'رقم الصندوق ${c.cashRegisterNumber}'),
                      ),
                  ],
                ),
        ),
      ],
    );
  }
}

class _PendingCard extends StatelessWidget {
  const _PendingCard({required this.con});

  final NamiScreenController con;

  @override
  Widget build(BuildContext context) {
    final txn = con.pending;
    return SectionCard(
      title: 'عملية الدفع الحالية',
      icon: Icons.credit_card,
      child: txn == null
          ? const Padding(
              padding: EdgeInsets.symmetric(vertical: 24),
              child: Center(
                child: Text('بانتظار طلب دفع من الكاشير…',
                    style: TextStyle(color: Colors.black54)),
              ),
            )
          : Row(
              children: [
                Expanded(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '${txn.data.amount.toStringAsFixed(2)} ر.س',
                        style: const TextStyle(
                            fontSize: 32, fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Text('ECR: ${txn.data.ecrRef}'),
                      Text('رقم الصندوق: ${txn.cashRegisterNo}'),
                      Text('طباعة: ${txn.data.printPref == '1' ? 'نعم' : 'لا'}'),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        children: [
                          _Check(
                            ok: txn.terminalIdMatches,
                            label: 'TID: ${txn.terminalIdReceived.isEmpty ? 'فارغ' : txn.terminalIdReceived}',
                          ),
                          _Check(ok: txn.signatureValid, label: 'التوقيع'),
                        ],
                      ),
                    ],
                  ),
                ),
                Column(
                  children: [
                    SizedBox(
                      width: 160,
                      height: 48,
                      child: FilledButton.icon(
                        style: FilledButton.styleFrom(
                            backgroundColor: Colors.green),
                        onPressed: con.approve,
                        icon: const Icon(Icons.check),
                        label: const Text('قبول'),
                      ),
                    ),
                    const SizedBox(height: 8),
                    SizedBox(
                      width: 160,
                      height: 48,
                      child: FilledButton.icon(
                        style:
                            FilledButton.styleFrom(backgroundColor: Colors.red),
                        onPressed: con.decline,
                        icon: const Icon(Icons.close),
                        label: const Text('رفض'),
                      ),
                    ),
                  ],
                ),
              ],
            ),
    );
  }
}

class _Check extends StatelessWidget {
  const _Check({required this.ok, required this.label});

  final bool ok;
  final String label;

  @override
  Widget build(BuildContext context) {
    return StatusBadge(
      label: '$label ${ok ? '✓' : '✗'}',
      color: ok ? Colors.green : Colors.red,
    );
  }
}
