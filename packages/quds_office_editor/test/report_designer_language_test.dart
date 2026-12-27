import 'dart:io';

import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:quds_office_editor/quds_office_editor.dart';

final _slot = RegExp(r'\{\d(:[tme])?\}');

void main() {
  const german = ReportDesignerStrings.german;
  const arabic = ReportDesignerStrings.arabic;

  test('German and Arabic have the same texts', () {
    expect(
      german.translated.toSet().difference(arabic.translated.toSet()),
      isEmpty,
    );
    expect(
      arabic.translated.toSet().difference(german.translated.toSet()),
      isEmpty,
    );
    for (final strings in [german, arabic]) {
      for (final key in strings.translated) {
        final text = strings.t(key);
        expect(text.trim(), isNotEmpty, reason: key);
        expect(
          _slot.allMatches(text).map((m) => m[0]).toSet(),
          _slot.allMatches(key).map((m) => m[0]).toSet(),
          reason: key,
        );
      }
    }
  });

  test('the language of the device', () {
    expect(
      ReportDesignerStrings.forLocale(const Locale('de', 'AT')),
      same(german),
    );
    expect(
      ReportDesignerStrings.forLocale(const Locale('fr')),
      same(ReportDesignerStrings.fr),
    );
  });

  test('counts', () {
    expect(german.count(1, 'row'), '1 Zeile');
    expect(german.count(3, 'image'), '3 Bilder');
    expect(german.count(0, 'warning'), '0 Warnungen');
  });

  test('problems with values in them', () {
    for (final (english, inGerman, inArabic) in [
      (
        'Unknown function X() in "{{X(1)}}"',
        'Unbekannte Funktion X() in "{{X(1)}}"',
        'دالة غير معروفة X() في "{{X(1)}}"',
      ),
      (
        'Expected ")" but found "end" in "SUM(a" at 5',
        '„)“ fehlt am Ende in "SUM(a" bei Zeichen 5',
        null,
      ),
      (
        'Variable total: Unknown function X()',
        'Variable total: Unbekannte Funktion X()',
        'المتغير total: دالة غير معروفة X()',
      ),
      (
        'Image Image "logo": source "logo.png" not found',
        'Bild "logo": Das Bild „logo.png“ fehlt',
        null,
      ),
      ('Duplicate Detail band', 'Dieses Band gibt es doppelt: Detail', null),
      (
        'Invalid size="big" (expected a, b)',
        'Ungültig: size="big" (möglich: a, b)',
        null,
      ),
      ('Invalid length width="x"', 'Ungültige Länge: width="x"', null),
      ('Something new "x"', 'Something new "x"', 'Something new "x"'),
    ]) {
      expect(german.diagnostic(english), inGerman);
      if (inArabic != null) expect(arabic.diagnostic(english), inArabic);
      expect(ReportDesignerStrings.english.diagnostic(english), english);
    }
    expect(
      german.message('1 warning: Missing subreport "terms"'),
      '1 Warnung: Der Unterbericht „terms“ fehlt',
    );
    expect(
      german.message('Could not embed Noto: Not a TrueType font'),
      'Noto ließ sich nicht einbetten: Keine TrueType-Schrift',
    );
  });

  test('every problem of a broken report is translated', () {
    const xml = '''
<QudsReport pageSize="Huge" foo="1">
  <Settings><Margins top="wide"/></Settings>
  <Variables><Var name="a.b" type="odd"/><Var name="a"/><Var/></Variables>
  <Bands>
    <Detail height="20"><Element type="Text" name="t" color="zzz">{{X(1)}}</Element></Detail>
    <Detail height="20"><Element type="Odd"/><Strange/></Detail>
    <Other/>
  </Bands>
</QudsReport>''';
    final problems = QudsReportXmlParser().parse(xml).diagnostics;
    expect(problems, isNotEmpty);
    for (final strings in [german, arabic]) {
      expect([
        for (final problem in problems)
          if (strings.diagnostic(problem.summary) == problem.summary)
            problem.summary,
      ], isEmpty);
    }
  });

  test('names of elements and bands', () {
    expect(german.element('Text "title"'), 'Text "title"');
    expect(german.element('Table "items"'), 'Tabelle "items"');
    final band = ReportBand(kind: ReportBandKind.detail, dataSet: 'items');
    expect(RenderReportDesigner.captionOf(band), 'Detail  ·  data: items');
    expect(
      RenderReportDesigner.captionOf(band, strings: german),
      'Detail  ·  Daten: items',
    );
  });

  test('messages with values', () {
    expect(german.message('Page 2 of 5'), 'Seite 2 von 5');
    expect(
      german.message('Page 1 of 1  ·  2 warnings: x'),
      'Seite 1 von 1  ·  2 Warnungen: x',
    );
    expect(
      german.message('A column named "Name" already exists'),
      'Den Namen „Name“ gibt es schon (Spalte)',
    );
    expect(
      german.message('"abc" is not a valid number'),
      '„abc“ ist kein gültiger Wert (Zahl)',
    );
    expect(
      german.message(r'Could not embed A $1: "b"'),
      r'A $1 ließ sich nicht einbetten: "b"',
    );
    expect(german.message('Something else'), 'Something else');
    const english = 'Imported 3 rows into items';
    expect(ReportDesignerStrings.english.message(english), english);
    expect(arabic.message(english), contains('items'));
  });

  test('every property of every element has German and Arabic texts', () {
    final known = german.translated.toSet();
    final missing = <String>{};
    void check(String text) {
      if (known.contains(text) || !text.contains(RegExp('[A-Za-z]{2}'))) return;
      // `Column 2` and `Table · items`.
      final head = text.split(' · ').first.replaceFirst(RegExp(r' \d+$'), '');
      if (!known.contains(head)) missing.add(text);
    }

    final templates = [
      for (final file in Directory('templates').listSync().whereType<File>())
        if (file.path.endsWith('.qrep'))
          ReportTemplateInfo.decode(file.readAsBytesSync()),
    ];
    expect(templates, isNotEmpty);
    for (final info in templates) {
      check(info.familyTitle);
      check(info.description);
      check(info.category.title);
      final c = ReportDesignerController(template: ReportTemplate());
      c.loadTemplate(info);
      final band = c.template.bands.first;
      for (final tool in ReportDesignTool.values) {
        c.addElement(tool, band.kind, const ReportRect(10, 10, 40, 20));
      }
      final ids = <String?>{
        null,
        for (final (_, e) in c.template.allElements) e.id,
      };
      for (final id in ids) {
        c.select(id);
        for (final p in c.properties) {
          // The names of the colors belong to the report.
          if (p.group != 'Palette') check(p.label);
          check(p.group);
          if (p.kind != ReportPropertyKind.choice) continue;
          for (final option in p.options) {
            // Others are fields, codes and sizes of paper.
            if (!RegExp(r'^[a-z][a-zA-Z]*$').hasMatch(option)) continue;
            if (known.contains(option.toUpperCase())) continue;
            if (option == 'students' || known.contains(option)) continue;
            check(ReportDesignerStrings.english.option(option));
          }
        }
      }
      c.dispose();
    }
    expect(missing.join(' | '), isEmpty);
  });
}
