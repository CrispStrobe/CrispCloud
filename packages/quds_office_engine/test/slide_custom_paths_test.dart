import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:quds_office_engine/src/slide/shapes/custom_paths.dart';
import 'package:test/test.dart';

const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';

CustomPath? _read(String paths, {String guides = ''}) => readCustomPath(
  XmlDocument.parse(
    '<a:custGeom xmlns:a="$_a"><a:avLst><a:gd name="adj" fmla="val 25000"/>'
    '</a:avLst><a:gdLst>$guides</a:gdLst><a:pathLst>$paths</a:pathLst>'
    '</a:custGeom>',
  ).root!,
  2000,
  1000,
);

String _to(String name, List<(Object, Object)> points) =>
    '<a:$name>${[for (final (x, y) in points) '<a:pt x="$x" y="$y"/>'].join()}'
    '</a:$name>';

void main() {
  test('lines and curves end where they should', () {
    final path = _read(
      '<a:path w="100" h="50">${_to('moveTo', [(0, 0)])}'
      '${_to('lnTo', [(40, 0)])}'
      '${_to('cubicBezTo', [(60, 0), (100, 20), (100, 50)])}'
      '${_to('quadBezTo', [(50, 50), (0, 0)])}<a:close/></a:path>',
    )!;
    expect((path.width, path.height), (100, 50));
    final points = path.points;
    expect((points.first.move, points.last.close), (true, true));
    expect((points[1].x, points[1].y), (40, 0));
    // The middle of the first curve.
    expect((points[7].x, points[7].y), (78, 14));
    expect((points[13].x, points[13].y), (100, 50));
    expect((points[25].x, points[25].y), (0, 0));
    expect(points, hasLength(27));
  });

  test('an arc goes the way that is seen', () {
    final points = _read(
      '<a:path w="2000" h="1000">${_to('moveTo', [('l', 'vc')])}'
      '<a:arcTo wR="wd2" hR="hd2" stAng="cd2" swAng="cd4"/>'
      '<a:arcTo wR="wd2" hR="hd2" stAng="3cd4" swAng="2700000"/></a:path>',
    )!.points;
    expect(points.any((p) => p.x == 1000 && p.y == 0), isTrue);
    // 45 degrees as seen: as far to the right as up.
    expect(points.last.x - 1000, closeTo(500 - points.last.y, 2));
    expect(points.last.x, closeTo(1447, 2));
  });

  test('formulas give numbers', () {
    final points = _read(
      '<a:path w="2000" h="1000">${_to('moveTo', [('x1', 't')])}'
      '${_to('lnTo', [('x2', 'y2')])}${_to('lnTo', [('x3', 'y3')])}</a:path>',
      guides:
          '<a:gd name="x1" fmla="*/ w adj 100000"/>'
          '<a:gd name="x2" fmla="+- r 0 x1"/>'
          '<a:gd name="y2" fmla="pin 0 x1 300"/>'
          '<a:gd name="x3" fmla="cos w cd2"/>'
          '<a:gd name="y3" fmla="?: x3 b 7"/>',
    )!.points;
    expect(
      [for (final p in points) (p.x, p.y)],
      [(500, 0), (1500, 300), (-2000, 7)],
    );
  });

  test('several outlines are brought to one size', () {
    final path = _read(
      '<a:path w="10" h="10">${_to('moveTo', [(0, 0)])}'
      '${_to('lnTo', [(10, 0)])}${_to('lnTo', [(10, 10)])}<a:close/></a:path>'
      '<a:path w="100" h="100" fill="none">${_to('moveTo', [(0, 50)])}'
      '${_to('lnTo', [(50, 50)])}${_to('lnTo', [(50, 100)])}</a:path>',
    )!;
    expect((path.width, path.height), (2000, 1000));
    expect(
      [for (final p in path.points.skip(4)) (p.x, p.y)],
      [
        (0, 500), (1000, 500), (1000, 1000), //
        (1000, 500), (0, 500),
      ],
    );
  });

  test('what is no outline gives none', () {
    expect(_read(''), isNull);
    expect(_read('<a:path/>'), isNull);
    expect(_read('<a:path>${_to('moveTo', [('nan', 'x9')])}</a:path>'), isNull);
  });
}
