import 'package:flutter/material.dart';
import '../body/body_location.dart';
import '../body/body_viewer.dart';
import '../models/app_theme.dart';
import '../models/assessment.dart';
import '../models/healing_status.dart';

/// 在人體模型上點選受傷的位置，回傳 [BodyLocation]。
class BodyPickScreen extends StatefulWidget {
  final BodyLocation? initial;
  const BodyPickScreen({super.key, this.initial});

  @override
  State<BodyPickScreen> createState() => _BodyPickScreenState();
}

class _BodyPickScreenState extends State<BodyPickScreen> {
  late BodyLocation? _location = widget.initial;

  @override
  Widget build(BuildContext context) => Scaffold(
        appBar: AppBar(title: const Text('傷口在哪裡')),
        body: SafeArea(
          child: Column(
            children: [
              const Padding(
                padding: EdgeInsets.all(12),
                child: Text('點一下受傷的位置。單指旋轉，雙指放大。',
                    textAlign: TextAlign.center),
              ),
              Expanded(
                child: BodyViewer(
                  markers: [
                    if (_location != null)
                      (location: _location!, color: AppTheme.blue),
                  ],
                  onPick: (at) => setState(() => _location = at),
                ),
              ),
              Padding(
                padding: const EdgeInsets.all(12),
                child: FilledButton(
                  onPressed: _location == null
                      ? null
                      : () => Navigator.pop(context, _location),
                  child: Text(_location == null
                      ? '還沒選擇'
                      : '確認：${_location!.label}'),
                ),
              ),
            ],
          ),
        ),
      );
}

/// 所有傷口在人體模型上的位置與最新燈號。
class BodyOverviewScreen extends StatelessWidget {
  final List<(WoundCase, HealingStatus?)> cases;
  final void Function(BuildContext context, WoundCase wound) onOpen;

  const BodyOverviewScreen(
      {super.key, required this.cases, required this.onOpen});

  static Color _color(HealingStatus? status) =>
      status == null ? AppTheme.inkSoft : StatusStyle.of(status).color;

  @override
  Widget build(BuildContext context) {
    final placed = [
      for (final (c, status) in cases)
        if (c.location != null) (c, status),
    ];
    final missing = cases.length - placed.length;
    return Scaffold(
      appBar: AppBar(title: const Text('傷口位置')),
      body: SafeArea(
        child: Column(
          children: [
            Expanded(
              child: BodyViewer(
                markers: [
                  for (final (c, status) in placed)
                    (location: c.location!, color: _color(status)),
                ],
                onMarkerTap: (i) => onOpen(context, placed[i].$1),
              ),
            ),
            if (missing > 0)
              Padding(
                padding: const EdgeInsets.all(8),
                child: Text('有 $missing 個傷口還沒標位置，可以在首頁的選單設定。',
                    style: const TextStyle(color: AppTheme.inkSoft)),
              ),
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 180),
              child: ListView(
                shrinkWrap: true,
                children: [
                  for (final (c, status) in placed)
                    ListTile(
                      dense: true,
                      leading: Icon(Icons.circle, color: _color(status)),
                      title: Text(c.label),
                      subtitle: Text([
                        c.location!.label,
                        if (status != null) StatusStyle.of(status).label,
                      ].join('・')),
                      onTap: () => onOpen(context, c),
                    ),
                ],
              ),
            ),
          ],
        ),
      ),
    );
  }
}
