import 'package:flutter/material.dart';
import '../models/questionnaire.dart';

/// 每次追蹤的症狀問卷。必須明確回答，不能直接跳過。
class SymptomScreen extends StatefulWidget {
  const SymptomScreen({super.key});

  @override
  State<SymptomScreen> createState() => _SymptomScreenState();
}

class _SymptomScreenState extends State<SymptomScreen> {
  final Set<WarningSymptom> _selected = {};
  bool _none = false;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('症狀問卷')),
        body: ListView(
          padding: const EdgeInsets.all(16),
          children: [
            const Text('照片看不出這些情況，請勾選符合的項目。'),
            for (final s in WarningSymptom.values)
              CheckboxListTile(
                contentPadding: EdgeInsets.zero,
                controlAffinity: ListTileControlAffinity.leading,
                title: Text(s.label),
                value: _selected.contains(s),
                onChanged: (on) => setState(() {
                  on! ? _selected.add(s) : _selected.remove(s);
                  if (on) _none = false;
                }),
              ),
            CheckboxListTile(
              contentPadding: EdgeInsets.zero,
              controlAffinity: ListTileControlAffinity.leading,
              title: const Text('以上都沒有'),
              value: _none,
              onChanged: (on) => setState(() {
                _none = on!;
                if (on) _selected.clear();
              }),
            ),
            const SizedBox(height: 16),
            FilledButton(
              onPressed: _none || _selected.isNotEmpty
                  ? () => Navigator.pop(context, _selected)
                  : null,
              child: const Text('看結果'),
            ),
          ],
        ),
      );
}
