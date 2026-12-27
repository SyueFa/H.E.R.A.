import 'package:flutter_test/flutter_test.dart';
import 'package:hera/imaging/pixel_mask.dart';

PixelMask parse(List<String> rows) {
  final m = PixelMask(rows.first.length, rows.length);
  for (var y = 0; y < rows.length; y++) {
    for (var x = 0; x < rows[y].length; x++) {
      m.set(x, y, rows[y][x] == '#');
    }
  }
  return m;
}

List<String> show(PixelMask m) => [
      for (var y = 0; y < m.height; y++)
        [for (var x = 0; x < m.width; x++) m.at(x, y) ? '#' : '.'].join(),
    ];

void main() {
  test('只留靠近中央的區塊，都不符合時保留原樣', () {
    final mask = PixelMask(20, 20);
    for (final (x, y) in [(10, 10), (11, 10), (0, 0), (1, 0)]) {
      mask.set(x, y, true);
    }
    const box = PixelRect(0, 0, 20, 20);
    final kept = mask.keepCentralParts(box, 0.6, 0.1);
    expect((kept.count, kept.at(10, 10), kept.at(0, 0)), (2, true, false));
    final corner = mask.partAt(0, 0);
    expect((corner.count, corner.at(1, 0)), (2, true));
    expect(corner.keepCentralParts(box, 0.6, 0.1).count, 2);
    expect(mask.partAt(5, 5).count, 0);
  });

  test('侵蝕與膨脹', () {
    final m = parse(['.....', '.###.', '.###.', '.###.', '.....']);
    expect(show(m.erode(1)), ['.....', '.....', '..#..', '.....', '.....']);
    expect(show(m.dilate(1)), List.filled(5, '#####'));
    expect(show(m.open(1)), show(m));
  });

  test('貼齊影像邊緣的區域會從邊緣開始侵蝕', () {
    expect(show(parse(['###', '###', '###']).erode(1)), ['...', '.#.', '...']);
  });

  test('只填滿被完全包圍的洞', () {
    expect(show(parse(['.####', '.#..#', '.####', '.#...', '.#.##']).fillHoles()),
        ['.####', '.####', '.####', '.#...', '.#.##']);
  });

  test('去掉零碎區塊，但保留夠大的第二塊，斜角不算相鄰', () {
    final m = parse(['##...', '##...', '..###', '.....', '#....']);
    expect(show(m.keepLargeParts(0.5)),
        ['##...', '##...', '..###', '.....', '.....']);
    expect(show(m.keepLargeParts(1)),
        ['##...', '##...', '.....', '.....', '.....']);
  });

  test('IoU', () {
    final a = parse(['##..']), b = parse(['.##.']);
    expect(a.iou(b), closeTo(1 / 3, 1e-9));
    expect(a.iou(a), 1);
    expect(PixelMask(2, 2).iou(PixelMask(2, 2)), 1);
  });
}
