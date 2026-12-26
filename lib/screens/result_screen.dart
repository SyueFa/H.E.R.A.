import 'package:flutter/material.dart';
import '../imaging/tissue_analysis.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../models/healing_status.dart';

const tissueLabels = {
  TissueClass.red: ('鮮紅', Color(0xFFD0362E)),
  TissueClass.pink: ('粉紅', Color(0xFFF2A6A0)),
  TissueClass.yellow: ('黃色', Color(0xFFE5B93C)),
  TissueClass.pale: ('偏白', Color(0xFFD9D4C7)),
  TissueClass.dark: ('深色', Color(0xFF4A3028)),
};

/// 沒有距離資料時只顯示像素數，不換算成 cm²。
String formatArea(Measurement m) => m.area.cm2 != null
    ? '${m.area.cm2!.toStringAsFixed(2)} cm²'
    : '${m.area.pixels} 像素';

class ResultScreen extends StatelessWidget {
  final Assessment assessment;
  const ResultScreen({super.key, required this.assessment});

  static const _advice = {
    HealingStatus.good: '傷口正在好轉，維持目前的照護並繼續追蹤。',
    HealingStatus.stagnant: '目前沒有明顯警訊，請繼續觀察並定期拍照。',
    HealingStatus.deteriorating: '建議就醫，請專業醫療人員評估。',
  };

  @override
  Widget build(BuildContext context) {
    final a = assessment;
    final style = StatusStyle.of(a.status);
    return Scaffold(
      appBar: AppBar(title: const Text('判讀結果')),
      body: ListView(
        padding: const EdgeInsets.all(16),
        children: [
          Container(
            padding: const EdgeInsets.all(20),
            decoration: BoxDecoration(
                color: style.bg, borderRadius: BorderRadius.circular(16)),
            child: Column(
              children: [
                Text(style.emoji, style: const TextStyle(fontSize: 44)),
                const SizedBox(height: 8),
                Text(style.label,
                    style: TextStyle(
                        fontSize: 20,
                        fontWeight: FontWeight.w700,
                        color: style.color)),
                const SizedBox(height: 8),
                Text(_advice[a.status]!, textAlign: TextAlign.center),
              ],
            ),
          ),
          _section('為什麼是這個結果'),
          for (final r in a.reasons) Text('• $r'),
          _section('面積'),
          Text(formatArea(a.measurement), style: AppTheme.mono(fontSize: 18)),
          _section('傷口表面顏色'),
          ClipRRect(
            borderRadius: BorderRadius.circular(6),
            child: SizedBox(
              height: 18,
              child: Row(
                children: [
                  for (final e in tissueLabels.entries)
                    if ((a.measurement.ratio(e.key) * 1000).round() > 0)
                      Expanded(
                        flex: (a.measurement.ratio(e.key) * 1000).round(),
                        child: ColoredBox(
                            color: e.value.$2, child: const SizedBox.expand()),
                      ),
                ],
              ),
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 14,
            runSpacing: 4,
            children: [
              for (final e in tissueLabels.entries)
                Text('${e.value.$1} '
                    '${(a.measurement.ratio(e.key) * 100).round()}%'),
            ],
          ),
          if (a.caveats.isNotEmpty) ...[
            _section('這次結果的限制'),
            for (final c in a.caveats) Text('• ${c.message}'),
          ],
          const SizedBox(height: 24),
          const Text(
            '本結果只供觀察參考，不是醫療診斷。如果覺得不對勁，請直接就醫。',
            style: TextStyle(fontSize: 12, color: AppTheme.inkSoft),
          ),
          const SizedBox(height: 16),
          FilledButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('完成'),
          ),
        ],
      ),
    );
  }

  Widget _section(String title) => Padding(
        padding: const EdgeInsets.only(top: 20, bottom: 6),
        child: Text(title, style: const TextStyle(fontWeight: FontWeight.w700)),
      );
}
