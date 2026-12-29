import 'dart:io';
import 'dart:math' as math;

import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

const _p = 'http://schemas.openxmlformats.org/presentationml/2006/main';
const _a = 'http://schemas.openxmlformats.org/drawingml/2006/main';

PmlShape _read(
  String preset, {
  String element = 'sp',
  String transform = '',
  String guides = '',
  String line = '',
}) => parseSlideShapes(
  '<p:sld xmlns:p="$_p" xmlns:a="$_a"><p:cSld><p:spTree>'
  '<p:$element><p:nvSpPr><p:cNvPr id="4" name="It"/></p:nvSpPr><p:spPr>'
  '<a:xfrm $transform><a:off x="0" y="0"/>'
  '<a:ext cx="1270000" cy="635000"/></a:xfrm>'
  '<a:prstGeom prst="$preset"><a:avLst>$guides</a:avLst></a:prstGeom>'
  '<a:ln w="25400"><a:solidFill><a:srgbClr val="C00000"/></a:solidFill>$line'
  '</a:ln></p:spPr></p:$element></p:spTree></p:cSld></p:sld>',
).single;

/// The area within a path, whose lines there and back have none.
double _area(List<PmlPathPoint> path) {
  var sum = 0.0;
  var start = path.first;
  var last = path.first;
  void to(PmlPathPoint point) {
    sum += last.x * point.y - point.x * last.y;
    last = point;
  }

  for (final point in path.skip(1)) {
    if (point.close || point.move) to(start);
    if (point.close) continue;
    if (point.move) start = last = point;
    to(point);
  }
  to(start);
  return (sum / 2).abs();
}

void main() {
  test('stars and other shapes have their outlines', () {
    for (final (name, share) in [
      ('star5', 0.31),
      ('plus', 0.875),
      ('rtTriangle', 0.5),
      ('leftRightArrow', 0.5),
      ('heart', 0.68),
      ('cube', 0.97),
      ('smileyFace', 0.77),
      ('flowChartPredefinedProcess', 1),
      ('bracketPair', 0),
    ]) {
      final path = PresetPaths.of(name, 20000, 10000)!;
      expect(path.first.move, isTrue, reason: name);
      expect(_area(path) / 2e8, closeTo(share, 0.04), reason: name);
    }
    expect(PresetPaths.of('somethingNew', 1, 1), isNull);
    expect(PresetPaths.of('star5', 0, 0), isNull);
  });

  test('arcs end where the next line begins', () {
    // A brace is the same on both sides, and its tip is where it is told.
    final path = PresetPaths.of('rightBrace', 1000, 4000, {'adj2': 25000})!;
    expect((path.first.x, path.first.y), (0, 0));
    expect((path.last.x, path.last.y), (0, 4000));
    expect(path.where((point) => point.x == 1000).map((point) => point.y), [
      1000,
      1000,
    ]);
    final left = PresetPaths.of('leftBrace', 1000, 4000, {'adj2': 25000})!;
    expect(left.map((point) => 1000 - point.x), path.map((point) => point.x));

    // The arcs of a cloud lead back to its start.
    final cloud = PresetPaths.of('cloud', 43200, 43200)!;
    final last = cloud[cloud.length - 2];
    expect(last.x, closeTo(3900, 200));
    expect(last.y, closeTo(14370, 200));
  });

  test('shapes of slides are read with their outlines and arrows', () {
    final star = _read('star5');
    expect(star.preset, PmlShapePreset.freeform);
    expect((star.pathWidth, star.pathHeight), (1270000, 635000));
    final callout = _read(
      'wedgeRectCallout',
      guides:
          '<a:gd name="adj1" fmla="val 0"/>'
          '<a:gd name="adj2" fmla="val 100000"/>',
    );
    expect(callout.path.map((point) => point.y).reduce(math.max), 952500);
    // These have a kind of their own.
    expect(_read('wedgeRoundRectCallout').preset, PmlShapePreset.roundRect);
    expect(_read('flowChartConnector').preset, PmlShapePreset.ellipse);

    final elbow = _read(
      'bentConnector3',
      element: 'cxnSp',
      line: '<a:headEnd type="oval"/><a:tailEnd type="triangle"/>',
    );
    expect(elbow.path, hasLength(4));
    expect(elbow.lineStart, PmlLineEnd.oval);
    expect(elbow.lineEnd, PmlLineEnd.triangle);
    expect(elbow.copy().lineEnd, PmlLineEnd.triangle);
  });

  test('arrows lie at the ends of a line', () {
    final arrow = _read(
      'straightConnector1',
      element: 'cxnSp',
      transform: 'flipH="1"',
      line: '<a:tailEnd type="triangle"/>',
    );
    final (:line, :ends) = endedLine(arrow, 10, 20, 100, 0)!;
    expect(line.first, (110, 20));
    // The line stops within the arrow, whose tip is where the line ends.
    expect(line.last, (13, 20));
    expect(ends.single, [(10.0, 20.0), (16.0, 17.0), (16.0, 23.0)]);
    arrow.lineEnd = PmlLineEnd.none;
    expect(endedLine(arrow, 0, 0, 100, 0), isNull);
    // Areas have no ends.
    final star = _read('star5', line: '<a:tailEnd type="triangle"/>');
    expect(endedLine(star, 0, 0, 100, 100), isNull);
  });

  test('styled words stand on one line, each in the order of its writing', () {
    final fonts = OfficeFontSet(
      primary: SfntFont.parse(
        File(
          '../quds_office_editor/fonts/LiberationSans-Regular.ttf',
        ).readAsBytesSync(),
      ),
    );
    final deck = PmlPresentation(
      slides: [
        PmlSlide(
          id: 256,
          shapes: [
            PmlShape(
              id: 2,
              name: 'Text',
              text: 'big small אב גד end',
              transform: const PmlTransform(cx: 400 * 12700, cy: 100 * 12700),
              richText: [
                PmlTextParagraph(
                  runs: [
                    PmlTextRun(text: 'big', fontSizePt: 30),
                    PmlTextRun(text: ' ', fontSizePt: 30),
                    PmlTextRun(text: 'small', fontSizePt: 10),
                    PmlTextRun(text: ' אב גד ', fontSizePt: 10),
                    PmlTextRun(text: 'end', fontSizePt: 20),
                  ],
                ),
              ],
            ),
          ],
        ),
      ],
    );
    final file = PdfFile.open(OfficePdfExport.presentation(deck, fonts: fonts));
    final runs = [
      for (final run in file.displayList(0).runs)
        if (run.text.trim().isNotEmpty) run,
    ]..sort((a, b) => a.x.compareTo(b.x));
    expect({
      for (final run in runs) (run.y + run.height).round(),
    }, hasLength(1));
    final letters = runs.map((run) => run.text.trim()).join();
    // Each word is read as it is written; the second one is on the left.
    expect(letters, 'bigsmallגדאבend');
  });

  test('suns, waves and others have their outlines', () {
    for (final (name, share) in [
      ('sun', 0.31),
      ('wave', 0.75),
      ('doubleWave', 0.875),
      ('plaque', 0.96),
      ('round2SameRect', 0.99),
      ('stripedRightArrow', 0.48),
    ]) {
      final path = PresetPaths.of(name, 20000, 10000)!;
      expect(path.first.move, isTrue, reason: name);
      expect(_area(path) / 2e8, closeTo(share, 0.03), reason: name);
    }
    for (final name in [
      'irregularSeal1', 'irregularSeal2', 'noSmoking', 'blockArc', //
      'bracePair', 'quadArrow', 'bentUpArrow', 'bentArrow',
    ]) {
      for (final point in PresetPaths.of(name, 20000, 10000)!) {
        expect(point.x, inInclusiveRange(0, 20000), reason: name);
        expect(point.y, inInclusiveRange(0, 10000), reason: name);
      }
    }
  });

  test('corners and tips are as large as the file says', () {
    final arrow = _read(
      'rightArrow',
      guides:
          '<a:gd name="adj1" fmla="val 20000"/>'
          '<a:gd name="adj2" fmla="val 100000"/>',
    );
    expect(arrow.preset, PmlShapePreset.rightArrow);
    expect(arrow.guides, {'adj1': 20000, 'adj2': 100000});
    // 100 by 50 points, with a tip as long as the short side.
    final path = PresetPaths.ofShape(arrow, 100, 50)!;
    expect((path[1].x, path[1].y), (50 * 12700, 20 * 12700));
    expect((path[3].x, path[3].y), (100 * 12700, 25 * 12700));
    // A longer arrow keeps its tip.
    expect(PresetPaths.ofShape(arrow, 300, 50)![1].x, 250 * 12700);

    final again = parseSlideShapes(
      slideToXml(PmlSlide(id: 256, shapes: [arrow.copy()..textSource = null])),
    ).single;
    expect(again.guides, arrow.guides);
    expect(PresetPaths.ofShape(_read('rect'), 100, 50), isNull);
    for (final (name, share) in [
      ('roundRect', 0.99),
      ('triangle', 0.5),
      ('hexagon', 0.875),
      ('homePlate', 0.875),
      ('chevron', 0.75),
      ('parallelogram', 0.875),
      ('trapezoid', 0.875),
      ('leftArrow', 0.5),
      ('downArrow', 0.5),
    ]) {
      expect(
        _area(PresetPaths.of(name, 20000, 10000)!) / 2e8,
        closeTo(share, 0.02),
        reason: name,
      );
    }
  });
}
