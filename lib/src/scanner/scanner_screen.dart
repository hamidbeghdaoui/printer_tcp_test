import 'package:flutter/material.dart';

import '../common/sim_widgets.dart';
import 'scanner_screen_controller.dart';

class ScannerScreen extends StatelessWidget {
  const ScannerScreen({super.key, required this.con});

  final ScannerScreenController con;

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
                      _ScanCard(con: con),
                      const SizedBox(height: 16),
                      Expanded(
                        child: LogPanel(
                          entries: con.logs,
                          onClear: con.clearLogs,
                        ),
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

  final ScannerScreenController con;

  @override
  Widget build(BuildContext context) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        SectionCard(
          title: 'صلاحية لوحة المفاتيح',
          icon: Icons.admin_panel_settings_outlined,
          trailing: StatusBadge(
            label: con.trusted ? 'مسموح' : 'غير مسموح',
            color: con.trusted ? Colors.green : Colors.red,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              const InfoNote(
                'الماسح الحقيقي يكتب كلوحة مفاتيح؛ المحاكي يضغط الأرقام في نافذة نقطة البيع. يحتاج الماك إذناً مرة واحدة: تسهيلات الاستخدام (Accessibility).',
              ),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: FilledButton.tonalIcon(
                      onPressed: con.trusted ? null : con.openSettings,
                      icon: const Icon(Icons.lock_open),
                      label: const Text('اسمح'),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed: con.checkPermission,
                    icon: const Icon(Icons.refresh),
                    label: const Text('أعد الفحص'),
                  ),
                ],
              ),
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionCard(
          title: 'إلى أي تطبيق',
          icon: Icons.point_of_sale,
          trailing: IconButton(
            tooltip: 'تحديث',
            icon: const Icon(Icons.refresh),
            onPressed: con.refreshTargets,
          ),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<String>(
                key: ValueKey(con.targetId),
                initialValue: con.targetId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: 'التطبيق',
                  border: OutlineInputBorder(),
                ),
                hint: const Text('شغّل نقطة البيع ثم اضغط تحديث'),
                items: [
                  for (final t in con.targets)
                    DropdownMenuItem(
                      value: t.bundleId,
                      child: Row(
                        children: [
                          Icon(
                            t.isPos ? Icons.point_of_sale : Icons.apps,
                            size: 18,
                            color: t.isPos ? Colors.teal : Colors.grey,
                          ),
                          const SizedBox(width: 8),
                          Expanded(
                            child: Text(t.name,
                                overflow: TextOverflow.ellipsis),
                          ),
                        ],
                      ),
                    ),
                ],
                onChanged: con.selectTarget,
              ),
              if (con.target != null) ...[
                const SizedBox(height: 6),
                Directionality(
                  textDirection: TextDirection.ltr,
                  child: Text(
                    con.target!.bundleId,
                    style: const TextStyle(
                        fontSize: 11,
                        color: Colors.black54,
                        fontFamily: 'Menlo'),
                  ),
                ),
              ],
            ],
          ),
        ),
        const SizedBox(height: 16),
        SectionCard(
          title: 'طريقة المسح',
          icon: Icons.speed,
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              SegmentedButton<ScanSpeed>(
                showSelectedIcon: false,
                segments: [
                  for (final s in ScanSpeed.values)
                    ButtonSegment(value: s, label: Text(s.label)),
                ],
                selected: {con.speed},
                onSelectionChanged: (s) => con.selectSpeed(s.first),
              ),
              const SizedBox(height: 8),
              InfoNote(
                '${con.speed.gapMs}ms بين كل رقم. نقطة البيع تقبل المسح إذا كانت الفجوة 300ms أو أقل؛ «بطيء» يجرّب أن الكتابة اليدوية لا تُحسب مسحاً.',
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                title: const Text('ارجع للمحاكي بعد كل مسح'),
                value: con.comeBack,
                onChanged: con.setComeBack,
              ),
              const InfoNote(
                'إذا كان حقل نص مفتوحاً في نقطة البيع (مثل البحث) تذهب الأرقام إليه كما يحدث مع الماسح الحقيقي.',
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class _ScanCard extends StatelessWidget {
  const _ScanCard({required this.con});

  final ScannerScreenController con;

  @override
  Widget build(BuildContext context) {
    return SectionCard(
      title: 'امسح باركود',
      icon: Icons.qr_code_scanner,
      trailing: con.sending
          ? const SizedBox(
              width: 18,
              height: 18,
              child: CircularProgressIndicator(strokeWidth: 2),
            )
          : null,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Directionality(
                  textDirection: TextDirection.ltr,
                  child: TextField(
                    controller: con.codeField,
                    focusNode: con.codeFocus,
                    autofocus: true,
                    style: const TextStyle(fontFamily: 'Menlo', fontSize: 22),
                    decoration: const InputDecoration(
                      hintText: 'اكتب الباركود ثم Enter',
                      border: OutlineInputBorder(),
                      prefixIcon: Icon(Icons.qr_code_2),
                    ),
                    onSubmitted: (_) => con.scan(),
                  ),
                ),
              ),
              const SizedBox(width: 12),
              SizedBox(
                height: 56,
                child: FilledButton.icon(
                  onPressed: con.canScan ? con.scan : null,
                  icon: const Icon(Icons.qr_code_scanner),
                  label: const Text('امسح'),
                ),
              ),
            ],
          ),
          if (con.error != null) ...[
            const SizedBox(height: 10),
            ErrorBox(message: con.error!),
          ],
          const SizedBox(height: 14),
          const Text('أكواد حساب البرودكشن',
              style: TextStyle(fontWeight: FontWeight.bold)),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              for (final s in ScannerScreenController.samples)
                ActionChip(
                  avatar: const Icon(Icons.qr_code, size: 16),
                  label: Text(s.label),
                  tooltip: s.code,
                  onPressed: con.canScan ? () => con.scan(s.code) : null,
                ),
            ],
          ),
          if (con.recent.isNotEmpty) ...[
            const SizedBox(height: 14),
            const Text('آخر ما مسحت',
                style: TextStyle(fontWeight: FontWeight.bold)),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 8,
              children: [
                for (final code in con.recent)
                  ActionChip(
                    avatar: const Icon(Icons.replay, size: 16),
                    label: Text(code,
                        style: const TextStyle(fontFamily: 'Menlo')),
                    onPressed: con.canScan ? () => con.scan(code) : null,
                  ),
              ],
            ),
          ],
        ],
      ),
    );
  }
}
