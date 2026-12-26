import 'dart:io';
import 'package:fl_chart/fl_chart.dart';
import 'package:flutter/material.dart';
import '../imaging/area_estimation.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../services/assessment_store.dart';
import 'result_screen.dart';

/// 面積趨勢圖與歷史紀錄。
class HistoryScreen extends StatelessWidget {
  final WoundCase wound;
  final AssessmentStore store;
  const HistoryScreen({super.key, required this.wound, required this.store});

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: Text('${wound.label} — 趨勢')),
        body: FutureBuilder<List<Assessment>>(
          future: store.getAssessments(wound.id),
          builder: (context, snapshot) {
            if (snapshot.hasError) {
              return Center(child: Text('讀取失敗：${snapshot.error}'));
            }
            final all = snapshot.data;
            if (all == null) {
              return const Center(child: CircularProgressIndicator());
            }
            if (all.isEmpty) {
              return const Center(child: Text('尚無紀錄，先去拍照吧'));
            }
            return HistoryList(assessments: all);
          },
        ),
      );
}

class HistoryList extends StatelessWidget {
  /// 由舊到新。
  final List<Assessment> assessments;
  const HistoryList({super.key, required this.assessments});

  @override
  Widget build(BuildContext context) {
    // 不同計算方式的面積不能畫在同一條線上，只畫最近使用的那一種。
    final all = [for (final a in assessments) a.measurement];
    final method = all.last.trendMethod(all.sublist(0, all.length - 1));
    final points = [
      for (final m in all)
        if (m.areaBy(method) != null) m,
    ];
    double value(Measurement m) => method == AreaMethod.pixels
        ? m.area.pixels / points.first.area.pixels * 100
        : m.areaBy(method)!;
    final unit = switch (method) {
      AreaMethod.depth => 'cm²（AR 量測）',
      AreaMethod.distance => 'cm²',
      AreaMethod.pixels => '%（第一次＝100）',
    };

    return ListView(
      padding: const EdgeInsets.all(16),
      children: [
        Text('面積變化：$unit',
            style: const TextStyle(fontWeight: FontWeight.w700)),
        const SizedBox(height: 12),
        SizedBox(
          height: 220,
          child: LineChart(
            LineChartData(
              minY: 0,
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: const AxisTitles(
                    sideTitles:
                        SideTitles(showTitles: true, reservedSize: 44)),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 28,
                    interval: (points.length / 6).ceilToDouble(),
                    getTitlesWidget: (x, _) {
                      if (x != x.roundToDouble() || x >= points.length) {
                        return const SizedBox.shrink();
                      }
                      final d = points[x.toInt()].capturedAt;
                      return Padding(
                        padding: const EdgeInsets.only(top: 6),
                        child: Text('${d.month}/${d.day}',
                            style: const TextStyle(fontSize: 10)),
                      );
                    },
                  ),
                ),
              ),
              lineBarsData: [
                LineChartBarData(
                  color: AppTheme.blue,
                  spots: [
                    for (final (i, m) in points.indexed)
                      FlSpot(i.toDouble(), value(m)),
                  ],
                ),
              ],
            ),
          ),
        ),
        const SizedBox(height: 16),
        for (final a in assessments.reversed) _row(context, a),
      ],
    );
  }

  Widget _row(BuildContext context, Assessment a) {
    final style = StatusStyle.of(a.status);
    final date = a.measurement.capturedAt.toString().split('.').first;
    return Card(
      child: ListTile(
        leading: Text(style.emoji, style: const TextStyle(fontSize: 24)),
        title: Text(formatArea(a.measurement)),
        subtitle: Text('$date\n${a.reasons.join('、')}'),
        isThreeLine: true,
        trailing: SizedBox.square(
          dimension: 48,
          child: Image.file(
            File(a.photoPath),
            fit: BoxFit.cover,
            cacheWidth: 144,
            errorBuilder: (_, _, _) => const Icon(Icons.broken_image_outlined),
          ),
        ),
        onTap: () => Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => ResultScreen(assessment: a)),
        ),
      ),
    );
  }
}
