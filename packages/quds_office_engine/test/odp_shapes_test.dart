import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:test/test.dart';

PmlShape _shape(
  String name, {
  PmlShapePreset preset = PmlShapePreset.rect,
  List<PmlTextParagraph>? lines,
}) => PmlShape(
  id: 2,
  name: name,
  preset: preset,
  fillColor: 'FFEECC',
  strokeColor: '0000AA',
  text: [
    for (final line in lines ?? const <PmlTextParagraph>[])
      [for (final run in line.runs) run.text].join(),
  ].join('\n'),
  richText: lines ?? [],
  transform: const PmlTransform(x: 914400, y: 914400, cx: 914400, cy: 914400),
);

PmlTextParagraph _line(
  String text, {
  PmlNumbering? numbering,
  String? bullet,
  int level = 0,
  bool rtl = false,
}) => PmlTextParagraph(
  runs: [PmlTextRun(text: text)],
  numbering: numbering,
  bullet: bullet,
  level: level,
  rightToLeft: rtl,
  marginLeftPt: rtl ? 0 : 36,
  marginRightPt: rtl ? 36 : 0,
  indentPt: -18,
);

(String, String) _saved(List<PmlSlide> slides) {
  final package = OpcPackage.openBytes(
    OdpPresentationWriter.writeBytes(PmlPresentation(slides: slides)),
  );
  return (
    package.getPart('/content.xml')!.readText(),
    package.getPart('/styles.xml')!.readText(),
  );
}

String _textOf(List<PmlTextParagraph> lines) {
  final content = _saved([
    PmlSlide(id: 1, shapes: [_shape('List', lines: lines)]),
  ]).$1;
  return RegExp('<draw:text-box>(.*)</draw:text-box>')
      .firstMatch(content)![1]!
      .replaceAll(RegExp(r' text:style-name="\w+"|</?text:span[^>]*>'), '');
}

void main() {
  test('shapes and arrows of slides keep their outlines', () {
    final arrow = _shape('Arrow', preset: PmlShapePreset.connector)
      ..lineEnd = PmlLineEnd.triangle
      ..strokeDashes.addAll([4, 3]);
    final (content, styles) = _saved([
      PmlSlide(
        id: 1,
        shapes: [
          _shape('Hexagon', preset: PmlShapePreset.hexagon),
          _shape('Box'),
          arrow,
        ],
      ),
    ]);
    expect(content, contains('draw:enhanced-path'));
    expect(content, contains('draw:name="Hexagon"'));
    expect(RegExp('<draw:frame').allMatches(content), hasLength(1));
    expect(content, contains('draw:marker-end="Arrow"'));
    expect(content, contains('draw:stroke="dash"'));
    expect(styles, contains('<draw:marker draw:name="Arrow"'));
    expect(styles, contains('<draw:stroke-dash draw:name="s'));
  });

  test('lists of slides are lists, with their numbers going on', () {
    const digits = PmlNumbering('arabicPeriod', startAt: 3);
    final content = _saved([
      PmlSlide(
        id: 1,
        shapes: [
          _shape(
            'List',
            lines: [
              _line('Dot', bullet: '•'),
              _line('Three', numbering: digits),
              _line('واحد', numbering: digits, rtl: true),
            ],
          ),
        ],
      ),
    ]).$1;
    expect(content, contains('text:bullet-char="•"'));
    expect(content, contains('style:num-suffix="." style:num-format="1"'));
    expect(content, contains('text:space-before="0.2500in"'));
    expect(content, contains('text:min-label-width="0.2500in"'));

    expect(
      _textOf([
        _line('Three', numbering: digits),
        _line('Four', numbering: digits),
        _line('Deep', numbering: digits, level: 1),
        _line('Five', numbering: digits),
        PmlTextParagraph(runs: [PmlTextRun(text: 'Plain')]),
        _line('Again', numbering: digits),
      ]),
      '<text:list><text:list-item text:start-value="3"><text:p>Three</text:p>'
      '</text:list-item><text:list-item><text:p>Four</text:p></text:list-item>'
      '</text:list>'
      '<text:list><text:list-item><text:list>'
      '<text:list-item text:start-value="3"><text:p>Deep</text:p>'
      '</text:list-item></text:list></text:list-item></text:list>'
      '<text:list><text:list-item text:start-value="5"><text:p>Five</text:p>'
      '</text:list-item></text:list><text:p>Plain</text:p>'
      '<text:list><text:list-item text:start-value="3"><text:p>Again</text:p>'
      '</text:list-item></text:list>',
    );
  });

  test('backgrounds and what lies on them are on master pages', () {
    PmlSlide slide(int id, String color) => PmlSlide(
      id: id,
      background: color,
      backgroundShapes: [_shape('Logo', preset: PmlShapePreset.hexagon)],
      backgroundShapesResolved: true,
      shapes: [_shape('Own $id')],
    );
    final (content, styles) = _saved([
      slide(1, 'E6F0FF'),
      slide(2, 'E6F0FF'),
      slide(3, '102030')..hidden = true,
    ]);
    expect(content, isNot(contains('"Logo"')));
    expect(RegExp('draw:name="Logo"').allMatches(styles), hasLength(2));
    expect(styles, contains('draw:fill-color="#e6f0ff"'));
    expect(styles, contains('draw:fill-color="#102030"'));
    expect(
      [
        for (final match in RegExp(
          'draw:master-page-name="(.*?)"',
        ).allMatches(content))
          match[1],
      ],
      ['mp1', 'mp1', 'mp2'],
    );
    expect(
      RegExp('presentation:visibility="hidden"').allMatches(content),
      hasLength(1),
    );
  });
}
