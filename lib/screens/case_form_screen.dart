import 'package:flutter/material.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../models/questionnaire.dart';
import '../services/assessment_store.dart';

/// 建立傷口檔案：基本資料＋急症檢查。也用來補填舊檔案缺少的資料。
class CaseFormScreen extends StatefulWidget {
  final AssessmentStore store;
  final WoundCase? existing;

  const CaseFormScreen({super.key, required this.store, this.existing});

  @override
  State<CaseFormScreen> createState() => _CaseFormScreenState();
}

class _CaseFormScreenState extends State<CaseFormScreen> {
  late final _label = TextEditingController(text: widget.existing?.label);
  late DateTime? _injuredOn = widget.existing?.injuredOn;
  late WoundType? _type = widget.existing?.type;
  final Set<EmergencySign> _signs = {};
  bool _noneOfAbove = false;
  bool _saving = false;

  bool get _complete =>
      _label.text.trim().isNotEmpty &&
      _injuredOn != null &&
      _type != null &&
      _noneOfAbove &&
      !_saving;

  @override
  void dispose() {
    _label.dispose();
    super.dispose();
  }

  Future<void> _pickDate() async {
    final now = DateTime.now();
    final date = await showDatePicker(
      context: context,
      initialDate: _injuredOn ?? now,
      firstDate: DateTime(now.year - 1),
      lastDate: now,
      helpText: '受傷日期',
    );
    if (date != null && mounted) setState(() => _injuredOn = date);
  }

  Future<void> _save() async {
    setState(() => _saving = true);
    final now = DateTime.now();
    final base = widget.existing;
    final result = WoundCase(
      id: base?.id ?? now.microsecondsSinceEpoch.toString(),
      label: _label.text.trim(),
      createdAt: base?.createdAt ?? now,
      injuredOn: _injuredOn,
      type: _type,
      baselineSkin: base?.baselineSkin,
      baselineForced: base?.baselineForced ?? false,
    );
    try {
      await widget.store.saveCase(result);
      if (mounted) Navigator.pop(context, result);
    } catch (e) {
      if (!mounted) return;
      setState(() => _saving = false);
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text('儲存失敗：$e')));
    }
  }

  @override
  Widget build(BuildContext context) {
    final date = _injuredOn;
    return Scaffold(
      appBar: AppBar(
          title: Text(widget.existing == null ? '新增傷口檔案' : '補填傷口資料')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          TextField(
            controller: _label,
            onChanged: (_) => setState(() {}),
            decoration: const InputDecoration(
              labelText: '名稱',
              hintText: '例如：左膝擦傷',
              border: OutlineInputBorder(),
            ),
          ),
          const SizedBox(height: 16),
          OutlinedButton.icon(
            onPressed: _pickDate,
            icon: const Icon(Icons.event),
            label: Text(date == null
                ? '選擇受傷日期'
                : '受傷日期：${date.year}/${date.month}/${date.day}'),
          ),
          const SizedBox(height: 16),
          Wrap(
            spacing: 8,
            children: [
              for (final t in WoundType.values)
                ChoiceChip(
                  label: Text(t.label),
                  selected: _type == t,
                  onSelected: (_) => setState(() => _type = t),
                ),
            ],
          ),
          const SizedBox(height: 24),
          const Text('有沒有以下情況？',
              style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
          for (final s in EmergencySign.values)
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: Text(s.label),
              value: _signs.contains(s),
              onChanged: (on) => setState(() {
                on! ? _signs.add(s) : _signs.remove(s);
                if (on) _noneOfAbove = false;
              }),
            ),
          CheckboxListTile(
            contentPadding: EdgeInsets.zero,
            controlAffinity: ListTileControlAffinity.leading,
            title: const Text('以上都沒有'),
            value: _noneOfAbove,
            onChanged: (on) => setState(() {
              _noneOfAbove = on!;
              if (on) _signs.clear();
            }),
          ),
          if (_signs.isNotEmpty) const _EmergencyNotice(),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: _complete ? _save : null,
            child: const Text('下一步：拍健康皮膚'),
          ),
        ],
      ),
    );
  }
}

class _EmergencyNotice extends StatelessWidget {
  const _EmergencyNotice();

  @override
  Widget build(BuildContext context) => Container(
        margin: const EdgeInsets.only(top: 8),
        padding: const EdgeInsets.all(14),
        decoration: BoxDecoration(
          color: AppTheme.badBg,
          borderRadius: BorderRadius.circular(12),
        ),
        child: const Text(
          '🚨 請先就醫，不要等拍照結果。\n情況緊急時請撥打 119。',
          style: TextStyle(
              color: AppTheme.bad, fontWeight: FontWeight.w700, height: 1.6),
        ),
      );
}
