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
