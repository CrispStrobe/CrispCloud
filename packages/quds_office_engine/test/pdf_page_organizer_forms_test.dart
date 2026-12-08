import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:quds_office_engine/pdf_file.dart';
import 'package:test/test.dart';

void main() {
  test('resolves inherited form defaults and field labels', () {
    final file = PdfFile.open(
      _form(
        parentExtra: '/DV (Original)',
        fieldExtra: '/TU (Full name)',
        agreeValue: '',
      ),
    );
    final name = file.form.field('Person.Name')!;
    expect(name.label, 'Full name');
    expect(name.resetValue, 'Original');
    expect(file.form.field('Agree')!.value, 'Off');
    expect(file.form.field('Agree')!.resetValue, 'Off');
    expect(file.form.field('Radio')!.resetValue, 'A');
    expect(file.form.field('Person.Choice')!.resetValue, isNull);
    name.value = name.resetValue!;
    final reopened = PdfFile.open(
      PdfIncrementalSave.write(originalBytes: file.originalBytes, file: file),
    );
    expect(reopened.form.field('Person.Name')!.value, 'Original');
    expect(reopened.displayList(1).plainText, contains('Original'));
  });

  test('refuses ambiguous and unnamed field addresses', () {
    final file = PdfFile.open(_form(agreeName: 'Radio'));
    expect(
      file.form.fields.where((field) => field.name == 'Radio'),
      hasLength(2),
    );
    expect(file.form.field('Radio'), isNull);
    expect(file.form.namedFields, isNot(contains('Radio')));
    expect(
      PdfXfdf.importXml(
        file,
        '<xfdf><field name="Radio"><value>B</value></field></xfdf>',
      ),
      isFalse,
    );
    expect(file.isDirty, isFalse);
    expect(PdfXfdf.exportXml(file), isNot(contains('name="Radio"')));
    final unnamed = PdfAcroForm(
      fields: [PdfFormField(name: '', type: 'Tx')],
    );
    expect(unnamed.field(''), isNull);
    expect(unnamed.namedFields, isEmpty);
  });

  test(
    'reads nested namespaced XFDF, entities, CDATA and explicit empties',
    () {
      final file = PdfFile.open(_form());
      expect(
        PdfXfdf.importXml(file, """
<x:xfdf xmlns:x='http://ns.adobe.com/xfdf/' xmlns:y='urn:ignore'>
  <x:fields>
    <x:field name='Person'>
      <x:field name='Name'><x:value><![CDATA[ A < B ]]>&#x26; &#233;</x:value></x:field>
      <x:field name='Choice'><x:value /></x:field>
    </x:field>
    <y:field name='Radio'><y:value>B</y:value></y:field>
  </x:fields>
</x:xfdf>
"""),
        isTrue,
      );
      expect(file.form.field('Person.Name')!.value, ' A < B & é');
      expect(file.form.field('Person.Choice')!.value, isEmpty);
      expect(file.form.field('Radio')!.value, 'A');
      expect(file.dirtyPages, isEmpty);
      expect(file.displayList(1).plainText, contains('A < B'));
    },
  );

  test('rejects broken XFDF before applying any changes', () {
    final file = PdfFile.open(_form());
    const edit = '<field name="Radio"><value>B</value></field>';
    for (final xml in [
      '<xfdf>$edit',
      '<xfdf>$edit</xfdf><xfdf/>',
      '<xfdf>$edit<field name="Person.Name"><value>&missing;</value></field></xfdf>',
      '<!DOCTYPE xfdf><xfdf>$edit</xfdf>',
      '<xfdf xmlns="urn:other">$edit</xfdf>',
      '<xfdf>$edit<wrong></xfdf>',
      '<xfdf>$edit</xfdf>trailing',
    ]) {
      expect(PdfXfdf.importXml(file, xml), isFalse, reason: xml);
    }
    expect(file.form.field('Radio')!.value, 'A');
    expect(file.isDirty, isFalse);
  });

  test('keeps form passwords out of XFDF exchange', () {
    final file = PdfFile.open(_form(fieldExtra: '/Ff 8192'));
    expect(file.form.field('Person.Name')!.isPassword, isTrue);
    expect(PdfXfdf.exportXml(file), isNot(contains('name="Person.Name"')));
    expect(
      PdfXfdf.importXml(file, """
<xfdf><fields><field name='Person.Name'><value>Replace</value></field></fields></xfdf>
"""),
      isFalse,
    );
    expect(file.form.field('Person.Name')!.value, 'Ada');
  });

  test('exchanges additional markup and rejects zero-area annotations', () {
    final file = PdfFile.open(_form());
    expect(
      PdfXfdf.importXml(file, """
<xfdf><annots>
  <underline rect='40,55,10,20' page='0' color='#335599'><contents>  A &amp; B  </contents></underline>
  <strikeout page='0' rect='20,20,60,30'/>
  <squiggly page='0' rect='20,20,60,30'/>
  <text page='0' rect='20,30,20,70'/>
  <text page='-1' rect='20,20,40,40'/>
</annots></xfdf>
"""),
      isTrue,
    );
    final copy = PdfFile.open(_form());
    expect(PdfXfdf.importXml(copy, PdfXfdf.exportXml(file)), isTrue);
    final markup = copy.annotsOn(0).where((annot) => annot.subtype != 'Widget');
    expect(markup.map((annot) => annot.subtype), [
      'Underline',
      'StrikeOut',
      'Squiggly',
    ]);
    expect(markup.first.contents, '  A & B  ');
    expect(markup.first.color, 0xff335599);
    expect(markup.first.rect.width, 30);
  });

  test('extract retains editable shared fields and prunes missing widgets', () {
    final input = _form();
    final source = PdfFile.open(input);
    final organized = PdfToolbox.organize([
      PdfOrganizedPage(source, 1, rotation: 90),
      PdfOrganizedPage(source, 0),
      PdfOrganizedPage(source, 0),
    ]);
    final output = PdfFile.open(organized);
    expect(output.pageCount, 3);
    expect(output.pageAt(0).rotate, 90);
    final name = output.form.field('Person.Name')!;
    expect(name.type, 'Tx');
    expect(name.value, 'Ada');
    expect(name.multiline, isTrue);
    expect(name.maxLength, 30);
    expect(name.widgets.map((widget) => widget.pageIndex), [0, 1, 2]);
    expect(name.widgets.map((widget) => widget.objectId).toSet().length, 3);
    for (final widget in name.widgets) {
      final dict = output.store.asDict(PdfCosRef(widget.objectId!))!;
      expect(dict['Parent'], PdfCosRef(name.objectId!));
      expect(dict['P'], PdfCosRef(output.pageRec(widget.pageIndex).objectId!));
      expect(_appearance(output, widget.objectId!), contains('Ada'));
    }
    expect(output.form.field('Person.Drop'), isNull);
    expect(latin1.decode(organized), isNot(contains('Removed source page')));
    final choice = output.form.field('Person.Choice')!;
    expect(choice.isCombo, isTrue);
    expect(choice.options, ['French', 'German']);
    expect(choice.optionValues, ['FR', 'DE']);
    expect(choice.value, 'FR');
    expect(choice.acceptsValue('German'), isFalse);
    expect(choice.acceptsValue('DE'), isTrue);
    final radio = output.form.field('Radio')!;
    expect(radio.isRadio, isTrue);
    expect(radio.buttonValues, ['B', 'A']);
    expect(radio.fieldFlags & (1 << 25), isNot(0));
    expect(radio.acceptsValue('Missing'), isFalse);
    final radioDictionary = output.store.asDict(PdfCosRef(radio.objectId!))!;
    expect(
      output.store.asArray(radioDictionary['Opt'])!.items.map(pdfCosText),
      ['beta', 'alpha', 'alpha'],
    );

    expect(output.displayList(0).plainText, contains('Ada'));
    name.value = 'Grace';
    expect(output.displayList(0).plainText, contains('Grace'));
    expect(output.displayList(0).plainText, isNot(contains('Ada')));
    expect(source.displayList(1).plainText, contains('Ada'));
    choice.value = 'DE';
    radio.value = 'B';
    output.form.field('Agree')!.value = 'Off';
    expect(output.isDirty, isTrue);
    final filled = PdfIncrementalSave.write(
      originalBytes: organized,
      file: output,
    );
    final reopened = PdfFile.open(filled);
    expect(reopened.isDirty, isFalse);
    expect(reopened.form.field('Person.Name')!.value, 'Grace');
    expect(reopened.form.field('Person.Choice')!.value, 'DE');
    expect(_states(reopened, 'Radio'), ['B', 'Off', 'Off']);
    expect(_states(reopened, 'Agree'), ['Off', 'Off']);
    expect(
      reopened.form
          .field('Person.Name')!
          .widgets
          .map((widget) => _appearance(reopened, widget.objectId!)),
      everyElement(contains('4772616365')),
    );
    expect(
      _appearance(
        reopened,
        reopened.form.field('Person.Choice')!.widgets.first.objectId!,
      ),
      contains('4765726d616e'),
    );

    final copy = reopened.form.field('Radio')!..value = 'A';
    expect(copy.isDirty, isTrue);
    final reset = PdfFile.open(
      PdfIncrementalSave.write(originalBytes: filled, file: reopened),
    );
    expect(_states(reset, 'Radio'), ['Off', 'A', 'A']);
    expect(source.form.field('Person.Name')!.value, 'Ada');
    final native = Platform.environment['CRISP_PDF_FORM_FIXTURES'];
    if (native != null) {
      Directory(native).createSync(recursive: true);
      File('$native/source.pdf').writeAsBytesSync(input);
      File('$native/organized.pdf').writeAsBytesSync(organized);
      File('$native/filled.pdf').writeAsBytesSync(filled);
    }
  });

  test(
    'forms from multiple files have independent names and default fonts',
    () {
      final one = PdfFile.open(_form());
      final two = PdfFile.open(_form(font: 'Times-Roman', name: 'Bea'));
      final output = PdfFile.open(
        PdfToolbox.organize([
          PdfOrganizedPage(one, 0),
          PdfOrganizedPage(two, 0),
        ]),
      );
      expect(output.form.field('Person.Name')!.value, 'Ada');
      expect(output.form.field('Person_2.Name')!.value, 'Bea');
      final catalog = output.store.asDict(output.store.xref.trailer['Root'])!;
      final form = output.store.asDict(catalog['AcroForm'])!;
      final defaults = output.store.asDict(form['DR'])!;
      final fonts = output.store.asDict(defaults['Font'])!;
      expect(
        pdfCosName(output.store.asDict(fonts['F0'])!['BaseFont']),
        'Helvetica',
      );
      expect(
        pdfCosName(output.store.asDict(fonts['F0_2'])!['BaseFont']),
        'Times-Roman',
      );
      final fields = output.store.asArray(form['Fields'])!.items;
      final person = output.store.asDict(fields.first)!;
      final personTwo = output.store.asDict(fields[3])!;
      expect(pdfCosText(person['DA']), '/F0 11 Tf 0 g');
      expect(pdfCosText(personTwo['DA']), '/F0_2 11 Tf 0 g');
    },
  );

  test('dropping the selected radio widget resets its orphan value', () {
    final source = PdfFile.open(_form());
    final copy = PdfFile.open(
      PdfToolbox.organize([PdfOrganizedPage(source, 1)]),
    );
    expect(copy.form.field('Radio')!.value, 'Off');
    expect(_states(copy, 'Radio'), ['Off']);
    expect(copy.form.field('Agree'), isNull);
  });

  test('rejects actions, rich values, unknown fields, and cyclic forms', () {
    for (final extra in [
      '/AA << /V << /S /JavaScript /JS (example) >> >>',
      '/RV (Rich value)',
      '/FT /Unknown',
    ]) {
      final input = PdfFile.open(_form(fieldExtra: extra));
      expect(
        () => PdfToolbox.organize([PdfOrganizedPage(input, 0)]),
        throwsUnsupportedError,
      );
    }
    final cycle = PdfFile.open(_form(fieldExtra: '/Kids [5 0 R]'));
    expect(() => PdfToolbox.checkOrganizable(cycle), throwsUnsupportedError);
  });

  test('marks plain forms dirty and protects unsupported text or choices', () {
    final doc = PdfFile.open(_form(fieldExtra: '/Ff 8192'));
    final name = doc.form.field('Person.Name')!;
    expect(name.isPassword, isTrue);
    expect(name.acceptsValue('A' * 31), isFalse);
    expect(name.acceptsValue('a\x00b'), isFalse);
    name.value = 'secret';
    final output = PdfFile.open(
      PdfIncrementalSave.write(originalBytes: doc.originalBytes, file: doc),
    );
    final reopened = output.form.field('Person.Name')!;
    expect(reopened.value, 'secret');
    for (final widget in reopened.widgets) {
      final appearance = _appearance(output, widget.objectId!);
      expect(appearance, contains('2a2a2a2a2a2a'));
      expect(appearance, isNot(contains('736563726574')));
    }
  });
}

List<String?> _states(PdfFile file, String name) => [
  for (final widget in file.form.field(name)!.widgets)
    pdfCosName(file.store.asDict(PdfCosRef(widget.objectId!))!['AS']),
];

String _appearance(PdfFile file, int object) {
  final dictionary = file.store.asDict(PdfCosRef(object))!;
  final appearance = file.store.asDict(dictionary['AP'])!;
  return latin1.decode(file.store.streamBytes(appearance['N'])!);
}

Uint8List _form({
  String name = 'Ada',
  String font = 'Helvetica',
  String fieldExtra = '',
  String parentExtra = '',
  String agreeName = 'Agree',
  String agreeValue = '/V /Yes',
}) {
  final widgets = [
    '/Annots [7 0 R 10 0 R 14 0 R 20 0 R]',
    '/Annots [8 0 R 11 0 R]',
    '/Annots [19 0 R]',
  ];
  final content = 'BT /F0 11 Tf 1 0 0 1 3 6 Tm ($name) Tj ET';
  const emptyAppearance = 'q 1 g 0 0 14 14 re f Q';
  const checkedAppearance = 'q 0 g 2 2 10 10 re f Q';
  String stream(String text, String extra) =>
      '<< /Length ${text.length} $extra >>\nstream\n$text\nendstream';
  const annotation = '/Type /Annot /Subtype /Widget';
  const normal = '/AP << /N 13 0 R >>';
  final objects = [
    '<< /Type /Catalog /Pages 2 0 R /AcroForm 15 0 R >>',
    '<< /Type /Pages /Count 3 /Kids [3 0 R 4 0 R 18 0 R] /Resources <<>> >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 16 0 R ${widgets[0]} >>',
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 16 0 R ${widgets[1]} >>',
    '<< /T (Person) /FT /Tx /Ff 4096 $parentExtra /Kids [6 0 R 14 0 R 19 0 R] >>',
    '<< /Parent 5 0 R /T (Name) /V ($name) /MaxLen 30 /Kids [7 0 R 8 0 R] $fieldExtra >>',
    '<< $annotation /Rect [20 340 145 360] /Parent 6 0 R /P 3 0 R /F 4 $normal >>',
    '<< $annotation /Rect [25 300 180 323] /Parent 6 0 R /P 4 0 R /F 4 $normal >>',
    '<< /FT /Btn /Ff 32768 /T (Radio) /V /A /DV /A /Opt [(alpha) (beta)] /Kids [10 0 R 11 0 R] >>',
    '<< $annotation /Rect [20 310 34 324] /Parent 9 0 R /P 3 0 R /F 4 /AS /A /AP << /N << /A 21 0 R /Off 17 0 R >> >> >>',
    '<< $annotation /Rect [20 275 34 289] /Parent 9 0 R /P 4 0 R /F 4 /AS /Off /AP << /N << /B 21 0 R /Off 17 0 R >> >> >>',
    '<< /Type /Font /Subtype /Type1 /BaseFont /$font >>',
    stream(
      content,
      '/Type /XObject /Subtype /Form /BBox [0 0 125 20] /Resources << /Font << /F0 12 0 R >> >>',
    ),
    '<< $annotation /Rect [20 280 130 300] /Parent 5 0 R /P 3 0 R /F 4 /FT /Ch /Ff 131072 /T (Choice) /Opt [[(FR) (French)] [(DE) (German)]] /V (FR) $normal >>',
    '<< /Fields [5 0 R 9 0 R 20 0 R] /DA (/F0 11 Tf 0 g) /DR << /Font << /F0 12 0 R >> >> >>',
    stream('', ''),
    stream(emptyAppearance, '/Type /XObject /Subtype /Form /BBox [0 0 14 14]'),
    '<< /Type /Page /Parent 2 0 R /MediaBox [0 0 300 400] /Contents 16 0 R ${widgets[2]} >>',
    '<< $annotation /Rect [20 250 130 270] /Parent 5 0 R /P 18 0 R /F 4 /T (Drop) /V (Removed source page) $normal >>',
    '<< $annotation /Rect [20 240 34 254] /P 3 0 R /F 4 /FT /Btn /T ($agreeName) $agreeValue /AS /Yes /AP << /N << /Yes 21 0 R /Off 17 0 R >> >> >>',
    stream(
      checkedAppearance,
      '/Type /XObject /Subtype /Form /BBox [0 0 14 14]',
    ),
  ];
  final pdf = StringBuffer('%PDF-1.7\n');
  final offsets = <int>[0];
  for (final (index, object) in objects.indexed) {
    offsets.add(pdf.length);
    pdf.write('${index + 1} 0 obj\n$object\nendobj\n');
  }
  final xref = pdf.length;
  pdf.write('xref\n0 ${offsets.length}\n0000000000 65535 f \n');
  for (final offset in offsets.skip(1)) {
    pdf.write('$offset'.padLeft(10, '0'));
    pdf.write(' 00000 n \n');
  }
  pdf.write(
    'trailer\n<< /Size ${offsets.length} /Root 1 0 R >>\nstartxref\n$xref\n%%EOF\n',
  );
  return Uint8List.fromList(latin1.encode(pdf.toString()));
}
