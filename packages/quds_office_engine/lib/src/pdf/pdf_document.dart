import 'dart:convert';
import 'dart:typed_data';

import '../fonts/font_subsetter.dart';
import '../fonts/office_font_set.dart';
import '../fonts/sfnt_parser.dart';
import '../opc/zip/crc32.dart';
import '../sheet/model/sml_workbook.dart';
import '../slide/model/pml_presentation.dart';
import '../word/model/wml_document.dart';
import 'file/io/pdf_appearance.dart';
import 'office_pdf_export.dart';
import 'pdf_canvas.dart';
import 'pdf_font.dart';
import 'pdf_image.dart';
import 'pdf_save_options.dart';
import 'pdf_srgb_profile.dart';
import 'pdf_stream.dart';

/// One embedded CID face written as `/FontFile2`.
class PdfEmbeddedFace {
  /// PdfEmbeddedFace API.
  const PdfEmbeddedFace({
    required this.subset,
    required this.source,
    required this.resourceName,
    this.encoding,
  });

  /// subset API.
  final FontSubset subset;

  /// source API.
  final SfntFont source;

  /// PDF resource name such as `F1` or `F3`.
  final String resourceName;

  /// Optional character encoding. When present, canvas text must use its CIDs.
  /// Null preserves the low-level writer's legacy CID-equals-glyph contract.
  final PdfCidEncoding? encoding;
}

/// Interactive AcroForm field written by `pdf_widgets` when `acroForm: true`.
class PdfAcroField {
  /// PdfAcroField API.
  const PdfAcroField({
    required this.name,
    required this.type,
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    required this.pageIndex,
    this.value = '',
    this.options = const <String>[],
    this.checked = false,
    this.exportOn = 'Yes',
    this.multiline = false,
    this.radio = false,
  });

  /// Fully qualified field name.
  final String name;

  /// `Tx`, `Btn`, or `Ch`.
  final String type;

  /// Top-left X in page space (same as [PdfLinkAnnot]).
  final double x;

  /// Top-left Y in page space.
  final double y;

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// Zero-based page index.
  final int pageIndex;

  /// value API.
  final String value;

  /// Combo / list options.
  final List<String> options;

  /// Checkbox / radio on.
  final bool checked;

  /// Export value when [checked] is true.
  final String exportOn;

  /// multiline API.
  final bool multiline;

  /// Radio button (circle) vs checkbox.
  final bool radio;
}

/// Native PDF 1.7 compiler.
class PdfDocument {
  /// PdfDocument API.
  PdfDocument({
    this.title = 'CrispOffice',
    this.author = '',
    this.subject = '',
    this.keywords = '',
    this.creator = '',
    this.language = '',
  });

  /// title API.
  final String title;

  /// author API.
  final String author;

  /// Description stored as Info /Subject and XMP dc:description.
  final String subject;

  /// Keyword text stored as Info /Keywords and XMP pdf:Keywords.
  final String keywords;

  /// Application that created the original document.
  final String creator;

  /// Default document language tag.
  final String language;

  /// pages API.
  final List<PdfPage> pages = <PdfPage>[];

  /// Document outline bookmarks (PDF `/Outlines`).
  final List<PdfOutlineItem> outlines = <PdfOutlineItem>[];

  /// addPage API.
  void addPage(PdfPage page) => pages.add(page);

  /// addOutline API.
  void addOutline(PdfOutlineItem item) => outlines.add(item);

  /// Lays out [document] and emits a PDF with an optional embedded [font].
  static Uint8List fromWord(
    WmlDocument document, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
  }) => OfficePdfExport.word(
    document,
    font: font,
    fonts: fonts,
    saveOptions: saveOptions,
    title: title,
  );

  /// Landscape page per slide from a PPTX archive.
  static Uint8List fromPptx(
    Uint8List bytes, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
    String? password,
  }) => OfficePdfExport.fromBytes(
    bytes,
    font: font,
    fonts: fonts,
    saveOptions: saveOptions,
    title: title,
    password: password,
  );

  /// Print-layout PDF for every worksheet in [book].
  static Uint8List fromWorkbook(
    SmlWorkbook book, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
  }) => OfficePdfExport.workbook(
    book,
    font: font,
    fonts: fonts,
    saveOptions: saveOptions,
    title: title,
  );

  /// One PDF page per slide from an in-memory deck.
  static Uint8List fromPresentation(
    PmlPresentation deck, {
    SfntFont? font,
    OfficeFontSet? fonts,
    PdfSaveOptions saveOptions = const PdfSaveOptions(),
    String title = 'CrispOffice',
  }) => OfficePdfExport.presentation(
    deck,
    font: font,
    fonts: fonts,
    saveOptions: saveOptions,
    title: title,
  );

  /// save API.
  Uint8List save({
    FontSubset? subset,
    SfntFont? font,
    List<PdfEmbeddedFace> faces = const <PdfEmbeddedFace>[],
    PdfSaveOptions options = const PdfSaveOptions(),
  }) {
    final List<PdfEmbeddedFace> embed = faces.isNotEmpty
        ? faces
        : (subset != null && font != null
              ? <PdfEmbeddedFace>[
                  PdfEmbeddedFace(
                    subset: subset,
                    source: font,
                    resourceName: 'F1',
                  ),
                ]
              : const <PdfEmbeddedFace>[]);
    final List<_PdfObj> objects = <_PdfObj>[];
    int nextId = 1;
    int alloc() => nextId++;

    final int infoId = alloc();
    final int catalogId = alloc();
    final int pagesId = alloc();
    final List<int> pageIds = <int>[for (final _ in pages) alloc()];
    final List<int> contentIds = <int>[for (final _ in pages) alloc()];
    final int helveticaId = alloc();
    final List<
      ({int fontId, int cidId, int descId, int fileId, int toUnicodeId})
    >
    faceIds =
        <({int fontId, int cidId, int descId, int fileId, int toUnicodeId})>[
          for (final _ in embed)
            (
              fontId: alloc(),
              cidId: alloc(),
              descId: alloc(),
              fileId: alloc(),
              toUnicodeId: alloc(),
            ),
        ];
    int? metadataId;
    int? outputIntentId;
    int? outputProfileId;
    int? structTreeId;
    int? markInfoId;
    if (options.pdfA) {
      metadataId = alloc();
      outputIntentId = alloc();
      outputProfileId = alloc();
    }
    if (options.tagged) {
      markInfoId = alloc();
    }
    final List<PdfOutlineItem> taggedOutlines =
        options.tagged && pages.isNotEmpty
        ? outlines.where((item) => item.hasDestination).toList()
        : const [];
    if (taggedOutlines.isNotEmpty) {
      structTreeId = alloc();
    }
    final sharedImageIds = Map<PdfEmbeddedImage, int>.identity();
    final sharedMaskIds = Map<PdfEmbeddedImage, int>.identity();
    final List<List<int>> pageImageIds = <List<int>>[
      for (final PdfPage page in pages)
        <int>[
          for (final PdfEmbeddedImage image in page.images)
            image.reuseAcrossPages
                ? sharedImageIds.putIfAbsent(image, alloc)
                : alloc(),
        ],
    ];
    final List<List<int?>> pageMaskIds = <List<int?>>[
      for (final PdfPage page in pages)
        <int?>[
          for (final PdfEmbeddedImage img in page.images)
            if (img.maskBytes == null)
              null
            else
              img.reuseAcrossPages
                  ? sharedMaskIds.putIfAbsent(img, alloc)
                  : alloc(),
        ],
    ];
    final List<List<int>> pageAnnotIds = <List<int>>[
      for (final PdfPage page in pages)
        <int>[for (final PdfLinkAnnot _ in page.links) alloc()],
    ];

    objects.add(
      _PdfObj(
        infoId,
        '<</Title ${_pdfString(title)}/Author ${_pdfString(author)}'
        '${subject.isEmpty ? '' : '/Subject ${_pdfString(subject)}'}'
        '${keywords.isEmpty ? '' : '/Keywords ${_pdfString(keywords)}'}'
        '${creator.isEmpty ? '' : '/Creator ${_pdfString(creator)}'}'
        '/Producer ${_pdfString('CrispOffice Engine')}>>',
      ),
    );

    final String kids = pageIds.map((int id) => '$id 0 R').join(' ');
    objects.add(
      _PdfObj(pagesId, '<</Type /Pages/Count ${pages.length}/Kids [$kids]>>'),
    );

    int? outlinesId;
    if (outlines.isNotEmpty && pageIds.isNotEmpty) {
      outlinesId = alloc();
      final level = _writeOutlineLevel(
        outlines,
        outlinesId,
        pageIds,
        objects,
        alloc,
      );
      objects.add(
        _PdfObj(
          outlinesId,
          '<</Type /Outlines/First ${level.first} 0 R'
          '/Last ${level.last} 0 R/Count ${level.visibleCount}>>',
        ),
      );
    }

    for (int i = 0; i < embed.length; i++) {
      final PdfEmbeddedFace face = embed[i];
      final ids = faceIds[i];
      final PdfCidFont cid = PdfCidFont.build(
        face.subset,
        face.source,
        encoding: face.encoding,
      );
      final mapping = cid.cidToGidMap;
      final mappingId = mapping == null ? null : alloc();
      objects.add(
        _PdfObj(ids.fontId, cid.type0Dict(ids.cidId, ids.toUnicodeId)),
      );
      objects.add(
        _PdfObj(
          ids.cidId,
          cid.cidFontDict(ids.descId, cidToGidMapId: mappingId),
        ),
      );
      if (mapping != null) {
        objects.add(_PdfObj.stream(mappingId!, mapping));
      }
      objects.add(_PdfObj(ids.descId, cid.descriptorDict(ids.fileId)));
      objects.add(
        _PdfObj.stream(
          ids.fileId,
          cid.fontFile,
          extra: '/Length1 ${cid.fontFile.length}',
        ),
      );
      objects.add(
        _PdfObj.stream(ids.toUnicodeId, utf8.encode(cid.toUnicodeCmap)),
      );
    }
    objects.add(
      _PdfObj(
        helveticaId,
        '<</Type /Font/Subtype /Type1/BaseFont /Helvetica'
        '/Encoding /WinAnsiEncoding>>',
      ),
    );
    for (int i = 0; i < pages.length; i++) {
      final PdfPage page = pages[i];
      for (int j = 0; j < page.links.length; j++) {
        objects.add(
          _PdfObj(
            pageAnnotIds[i][j],
            _linkDict(page.links[j], page, pageIds, archival: options.pdfA),
          ),
        );
      }
    }
    final profileIds = Map<Uint8List, int>.identity();
    final writtenSharedImages = <int>{};
    for (int i = 0; i < pages.length; i++) {
      final PdfPage page = pages[i];
      for (int j = 0; j < page.images.length; j++) {
        final PdfEmbeddedImage img = page.images[j];
        final int id = pageImageIds[i][j];
        if (img.reuseAcrossPages && !writtenSharedImages.add(id)) continue;
        final int? maskId = pageMaskIds[i][j];
        final interpolation = img.interpolate ? '/Interpolate true' : '';
        if (maskId != null && img.maskBytes != null) {
          objects.add(
            _PdfObj.rawStream(
              maskId,
              PdfFlate.compressImage(img.maskBytes!),
              extra:
                  '/Type /XObject/Subtype /Image/Width ${img.width}'
                  '/Height ${img.height}/ColorSpace /DeviceGray'
                  '/BitsPerComponent 8/Filter /FlateDecode$interpolation',
            ),
          );
        }
        final String smask = maskId == null ? '' : '/SMask $maskId 0 R';
        if (img.jpeg) {
          final frame = PdfImageCodec.jpegFrame(img.bytes);
          final colorSpace = switch (frame?.components) {
            1 => 'DeviceGray',
            4 => 'DeviceCMYK',
            _ => 'DeviceRGB',
          };
          var space = '/$colorSpace';
          final profile = img.colorProfile;
          if (profile != null &&
              frame != null &&
              PdfImageCodec.iccComponents(profile) == frame.components) {
            final profileId = profileIds.putIfAbsent(profile, () {
              final id = alloc();
              objects.add(
                _PdfObj.stream(
                  id,
                  profile,
                  extra: '/N ${frame.components}/Alternate /$colorSpace',
                ),
              );
              return id;
            });
            space = '[/ICCBased $profileId 0 R]';
          }
          // Adobe stores the four inks with reversed polarity, including
          // JPEGs encoded as YCCK. Declare that mapping in the image stream.
          final decode = frame?.components == 4 && frame?.adobe == true
              ? '/Decode [1 0 1 0 1 0 1 0]'
              : '';
          objects.add(
            _PdfObj.rawStream(
              id,
              img.bytes,
              extra:
                  '/Type /XObject/Subtype /Image/Width ${img.width}'
                  '/Height ${img.height}/ColorSpace $space'
                  '/BitsPerComponent 8/Filter /DCTDecode$smask$interpolation$decode',
            ),
          );
        } else {
          final extra = '/Type /XObject/Subtype /Image/Width ${img.width}'
              '/Height ${img.height}/ColorSpace /DeviceRGB'
              '/BitsPerComponent 8$smask$interpolation';
          objects.add(
            _PdfObj.rawStream(
              id,
              img._flateEncoded ? img.bytes : PdfFlate.compressImage(img.bytes),
              extra: '$extra/Filter /FlateDecode',
            ),
          );
        }
      }
    }

    final SfntFont? apFont =
        font ?? (embed.isNotEmpty ? embed.first.source : null);
    final List<List<int>> pageFieldIds = <List<int>>[
      for (final _ in pages) <int>[],
    ];
    final List<int> allFieldIds = <int>[];
    var needAppearances = false;
    for (int i = 0; i < pages.length; i++) {
      final PdfPage page = pages[i];
      for (final PdfAcroField field in page.acroFields) {
        if (field.name.isEmpty) {
          continue;
        }
        final PdfAppearanceBundle ap = field.type == 'Btn'
            ? PdfAppearance.button(
                startId: nextId,
                width: field.width,
                height: field.height,
                on: field.checked,
                radio: field.radio,
              )
            : PdfAppearance.text(
                startId: nextId,
                width: field.width,
                height: field.height,
                text: field.value,
                colorArgb: 0xFFFFFFFF,
                font: apFont,
                rtl: _acroRtl(field.value),
              );
        nextId = ap.nextId;
        for (final PdfAppearanceObj obj in ap.objects) {
          objects.add(_PdfObj.encoded(obj.id, obj.body));
        }
        if (ap.needAppearances) {
          needAppearances = true;
        }
        final int widgetId = alloc();
        pageFieldIds[i].add(widgetId);
        allFieldIds.add(widgetId);
        objects.add(
          _PdfObj(
            widgetId,
            _acroWidgetDict(field, page, pageIds[i], ap.formId),
          ),
        );
      }
    }
    int? acroFormId;
    if (allFieldIds.isNotEmpty) {
      acroFormId = alloc();
      final String kids = allFieldIds.map((int id) => '$id 0 R').join(' ');
      objects.add(
        _PdfObj(
          acroFormId,
          '<</Fields [$kids]/NeedAppearances ${needAppearances ? 'true' : 'false'}'
          '/DA (/Helv 11 Tf 0 g)>>',
        ),
      );
    }

    for (int i = 0; i < pages.length; i++) {
      final PdfPage page = pages[i];
      final StringBuffer fonts = StringBuffer('/F2 $helveticaId 0 R');
      for (int f = 0; f < embed.length; f++) {
        fonts.write('/${embed[f].resourceName} ${faceIds[f].fontId} 0 R');
      }
      final StringBuffer xos = StringBuffer();
      for (int j = 0; j < page.images.length; j++) {
        xos.write('/${page.images[j].name} ${pageImageIds[i][j]} 0 R');
      }
      final String xoRes = xos.isEmpty ? '' : '/XObject <<$xos>>';
      final shadingResources = StringBuffer();
      for (final (index, gradient) in page.axialGradients.indexed) {
        String color(int rgb) => [
          for (final shift in [16, 8, 0])
            _n(((rgb >> shift) & 255) / 255, precision: 7),
        ].join(' ');
        final stops = gradient.stops;
        final functions = [
          for (var j = 1; j < stops.length; j++)
            '<< /FunctionType 2 /Domain [0 1] /N 1 '
                '/C0 [${color(stops[j - 1].rgb)}] /C1 [${color(stops[j].rgb)}] >>',
        ].join(' ');
        final bounds = stops
            .skip(1)
            .take(stops.length - 2)
            .map((stop) => _n(stop.offset, precision: 7))
            .join(' ');
        final encode = List.filled(stops.length - 1, '0 1').join(' ');
        shadingResources.write(
          '/Sh${index + 1} << /ShadingType 2 /ColorSpace /DeviceRGB '
          '/Coords [${_n(gradient.x1)} ${_n(gradient.y1)} '
          '${_n(gradient.x2)} ${_n(gradient.y2)}] /Extend [true true] '
          '/Function << /FunctionType 3 /Domain [0 1] '
          '/Functions [$functions] /Bounds [$bounds] /Encode [$encode] >> >>',
        );
      }
      final shadingRes = shadingResources.isEmpty
          ? ''
          : '/Shading <<$shadingResources>>';
      final String gsRes = page.extGStates.isEmpty
          ? ''
          : '/ExtGState <<${page.extGStates.map((String name) {
                  final int? key = name.startsWith('GS') ? int.tryParse(name.substring(2)) : null;
                  if (key == null || key < 0 || key > 1000 || name != 'GS$key') {
                    throw ArgumentError.value(name, 'extGStates', 'Expected a PdfCanvas alpha state from GS0 to GS1000');
                  }
                  final String alpha = _n(key / 1000);
                  return '/$name <</Type /ExtGState/ca $alpha/CA $alpha>>';
                }).join()}'
                '>>';
      final List<int> annotIds = <int>[...pageAnnotIds[i], ...pageFieldIds[i]];
      final String annots = annotIds.isEmpty
          ? ''
          : '/Annots [${annotIds.map((int id) => '$id 0 R').join(' ')}]';
      objects.add(
        _PdfObj(
          pageIds[i],
          '<</Type /Page/Parent $pagesId 0 R/MediaBox [0 0 ${_n(page.width, precision: 4)} ${_n(page.height, precision: 4)}]'
          '/Contents ${contentIds[i]} 0 R/Resources <</Font <<$fonts>>$xoRes'
          '$gsRes$shadingRes/ProcSet [/PDF /Text /ImageC]>>$annots>>',
        ),
      );
      objects.add(_PdfObj.stream(contentIds[i], page.content));
    }

    if (markInfoId != null) {
      objects.add(_PdfObj(markInfoId, '<</Marked true>>'));
    }
    final List<int> structKids = <int>[];
    if (structTreeId != null) {
      for (final _ in taggedOutlines) {
        structKids.add(alloc());
      }
      for (int i = 0; i < taggedOutlines.length; i++) {
        final PdfOutlineItem item = taggedOutlines[i];
        final int pageIdx = item.pageIndex.clamp(0, pageIds.length - 1);
        objects.add(
          _PdfObj(
            structKids[i],
            '<</Type /StructElem/S /H1/P $structTreeId 0 R'
            '/Pg ${pageIds[pageIdx]} 0 R'
            '/Alt ${_pdfString(item.title)}>>',
          ),
        );
      }
      final String kidsRef = structKids.map((int id) => '$id 0 R').join(' ');
      objects.add(
        _PdfObj(
          structTreeId,
          '<</Type /StructTreeRoot/K <</Type /StructElem/S /Document'
          '/K [$kidsRef]>>>>',
        ),
      );
    }
    if (metadataId != null) {
      objects.add(
        _PdfObj.stream(
          metadataId,
          utf8.encode(_pdfaXmp()),
          extra: '/Type /Metadata/Subtype /XML',
          filter: false,
        ),
      );
    }
    if (outputProfileId != null && outputIntentId != null) {
      objects.add(
        _PdfObj.stream(outputProfileId, pdfSrgbProfile(), extra: '/N 3'),
      );
      objects.add(
        _PdfObj(
          outputIntentId,
          '<</Type /OutputIntent/S /GTS_PDFA1'
          '/OutputConditionIdentifier ${_pdfString('sRGB')}'
          '/RegistryName ${_pdfString('http://www.color.org')}'
          '/Info ${_pdfString('sRGB IEC61966-2.1')}'
          '/DestOutputProfile $outputProfileId 0 R>>',
        ),
      );
    }

    final StringBuffer catalog = StringBuffer(
      '<</Type /Catalog/Pages $pagesId 0 R',
    );
    if (language.isNotEmpty) catalog.write('/Lang ${_pdfString(language)}');
    final pageLabels = _pageLabelTree();
    if (pageLabels != null) {
      final pageLabelsId = alloc();
      catalog.write('/PageLabels $pageLabelsId 0 R');
      objects.add(_PdfObj(pageLabelsId, pageLabels));
    }
    if (outlinesId != null) {
      catalog.write('/Outlines $outlinesId 0 R');
    }
    if (markInfoId != null) {
      catalog.write('/MarkInfo $markInfoId 0 R');
    }
    if (structTreeId != null) {
      catalog.write('/StructTreeRoot $structTreeId 0 R');
    }
    if (metadataId != null) {
      catalog.write('/Metadata $metadataId 0 R');
    }
    if (outputIntentId != null) {
      catalog.write('/OutputIntents [$outputIntentId 0 R]');
    }
    if (acroFormId != null) {
      catalog.write('/AcroForm $acroFormId 0 R');
    }
    catalog.write('>>');
    objects.add(_PdfObj(catalogId, catalog.toString()));

    objects.sort((a, b) => a.id - b.id);
    final BytesBuilder body = BytesBuilder(copy: false);
    var fileCrc = 0;
    void append(Uint8List bytes) {
      body.add(bytes);
      fileCrc = Crc32.compute(bytes, fileCrc);
    }

    append(utf8.encode('%PDF-1.7\n%\xE2\xE3\xCF\xD3\n'));
    final List<int> offsets = List<int>.filled(nextId, 0);
    for (final _PdfObj obj in objects) {
      offsets[obj.id] = body.length;
      obj.writeTo(append);
    }
    final int xrefAt = body.length;
    final StringBuffer xref = StringBuffer('xref\n0 $nextId\n');
    xref.write('0000000000 65535 f \n');
    for (int i = 1; i < nextId; i++) {
      xref.write('${offsets[i].toString().padLeft(10, '0')} 00000 n \n');
    }
    append(utf8.encode(xref.toString()));
    final int id1 = Crc32.compute(utf8.encode(title));
    body.add(
      utf8.encode(
        'trailer\n<</Size $nextId/Root $catalogId 0 R/Info $infoId 0 R'
        '/ID [<${id1.toRadixString(16).padLeft(8, '0')}>'
        '<${fileCrc.toRadixString(16).padLeft(8, '0')}>]>>\n'
        'startxref\n$xrefAt\n%%EOF\n',
      ),
    );
    return body.takeBytes();
  }

  String _pdfaXmp() {
    final String safeTitle = _xmlEscape(title);
    final String safeAuthor = _xmlEscape(author);
    return '<?xpacket begin="" id="W5M0MpCehiHzreSzNTczkc9d"?>'
        '<x:xmpmeta xmlns:x="adobe:ns:meta/">'
        '<rdf:RDF xmlns:rdf="http://www.w3.org/1999/02/22-rdf-syntax-ns#">'
        '<rdf:Description rdf:about="" '
        'xmlns:dc="http://purl.org/dc/elements/1.1/" '
        'xmlns:pdf="http://ns.adobe.com/pdf/1.3/" '
        'xmlns:xmp="http://ns.adobe.com/xap/1.0/" '
        'xmlns:pdfaid="http://www.aiim.org/pdfa/ns/id/">'
        '<pdf:Producer>CrispOffice Engine</pdf:Producer>'
        '<dc:title><rdf:Alt><rdf:li xml:lang="x-default">$safeTitle'
        '</rdf:li></rdf:Alt></dc:title>'
        '<dc:creator><rdf:Seq><rdf:li>$safeAuthor</rdf:li></rdf:Seq></dc:creator>'
        '${subject.isEmpty ? '' : '<dc:description><rdf:Alt><rdf:li xml:lang="x-default">${_xmlEscape(subject)}</rdf:li></rdf:Alt></dc:description>'}'
        '${keywords.isEmpty ? '' : '<pdf:Keywords>${_xmlEscape(keywords)}</pdf:Keywords>'}'
        '${creator.isEmpty ? '' : '<xmp:CreatorTool>${_xmlEscape(creator)}</xmp:CreatorTool>'}'
        '${language.isEmpty ? '' : '<dc:language><rdf:Bag><rdf:li>${_xmlEscape(language)}</rdf:li></rdf:Bag></dc:language>'}'
        '<pdfaid:part>2</pdfaid:part><pdfaid:conformance>B</pdfaid:conformance>'
        '</rdf:Description></rdf:RDF></x:xmpmeta><?xpacket end="w"?>';
  }

  static String _xmlEscape(String value) => value
      .replaceAll('&', '&amp;')
      .replaceAll('<', '&lt;')
      .replaceAll('>', '&gt;')
      .replaceAll('"', '&quot;');

  static String _n(double v, {int precision = 3}) {
    if (v == v.roundToDouble()) return '${v.round()}';
    final value = v.toStringAsFixed(precision);
    return precision > 3 && value.endsWith('0')
        ? value.substring(0, value.length - 1)
        : value;
  }

  String? _pageLabelTree() {
    if (!pages.any((page) => page.label != null)) return null;
    final entries = StringBuffer();
    String? previous;
    var hasCustom = false;
    for (var index = 0; index < pages.length; index++) {
      final number = index + 1;
      var label = pages[index].label;
      if (label == '$number') label = null;
      if (index != 0 && label == previous) continue;
      if (label == null) {
        entries.write('$index <</S /D/St $number>> ');
      } else {
        entries.write('$index <</P ${_pdfString(label)}>> ');
        hasCustom = true;
      }
      previous = label;
    }
    return hasCustom ? '<</Nums [$entries]>>' : null;
  }

  ({int first, int last, int visibleCount}) _writeOutlineLevel(
    List<PdfOutlineItem> items,
    int parentId,
    List<int> pageIds,
    List<_PdfObj> objects,
    int Function() alloc,
  ) {
    final ids = [for (final _ in items) alloc()];
    var visibleCount = items.length;
    for (var index = 0; index < items.length; index++) {
      final item = items[index];
      final id = ids[index];
      final dict = StringBuffer(
        '<</Title ${_pdfString(item.title)}/Parent $parentId 0 R',
      );
      if (item.hasDestination) {
        final pageIndex = item.pageIndex.clamp(0, pageIds.length - 1);
        final page = pages[pageIndex];
        final left = item.destX.clamp(0, page.width).toDouble();
        final top = page.height - item.destY.clamp(0, page.height);
        dict.write(
          '/Dest [${pageIds[pageIndex]} 0 R /XYZ ${_n(left)} ${_n(top)} 0]',
        );
      }
      if (index > 0) dict.write('/Prev ${ids[index - 1]} 0 R');
      if (index + 1 < items.length) dict.write('/Next ${ids[index + 1]} 0 R');
      if (item.children.isNotEmpty) {
        final children = _writeOutlineLevel(
          item.children,
          id,
          pageIds,
          objects,
          alloc,
        );
        final count = item.isOpen
            ? children.visibleCount
            : -children.visibleCount;
        dict.write(
          '/First ${children.first} 0 R/Last ${children.last} 0 R/Count $count',
        );
        if (item.isOpen) visibleCount += children.visibleCount;
      }
      dict.write('>>');
      objects.add(_PdfObj(id, dict.toString()));
    }
    return (first: ids.first, last: ids.last, visibleCount: visibleCount);
  }

  String _linkDict(
    PdfLinkAnnot link, PdfPage page, List<int> pageIds, {
    required bool archival,
  }) {
    final double llx = link.x;
    final double lly = page.height - (link.y + link.height);
    final double urx = link.x + link.width;
    final double ury = page.height - link.y;
    final String rect = '${_n(llx)} ${_n(lly)} ${_n(urx)} ${_n(ury)}';
    final String action;
    final String? uri = link.uri;
    final int? destPage = link.destPage;
    final String? file = link.file;
    if (uri != null && uri.isNotEmpty) {
      action = '/A <</S /URI/URI ${_pdfUri(uri)}>>';
    } else if (destPage != null && destPage >= 0 && destPage < pageIds.length) {
      final double destTop = pages[destPage].height - (link.destY ?? 0);
      action =
          '/A <</S /GoTo/D [${pageIds[destPage]} 0 R /XYZ ${_n(link.destX ?? 0)} ${_n(destTop)} 0]>>';
    } else if (file != null && file.isNotEmpty) {
      action = '/A <</S /Launch/F ${_pdfString(file)}>>';
    } else {
      action = '';
    }
    final flags = archival ? '/F 4' : '';
    return '<</Type /Annot/Subtype /Link/Rect [$rect]/Border [0 0 0]/H /I$flags$action>>';
  }

  static bool _acroRtl(String text) {
    for (final int cp in text.runes) {
      if ((cp >= 0x0590 && cp <= 0x08FF) ||
          (cp >= 0xFB1D && cp <= 0xFDFF) ||
          (cp >= 0xFE70 && cp <= 0xFEFF)) {
        return true;
      }
    }
    return false;
  }

  String _acroWidgetDict(
    PdfAcroField field,
    PdfPage page,
    int pageId,
    int apId,
  ) {
    final double llx = field.x;
    final double lly = page.height - (field.y + field.height);
    final double urx = field.x + field.width;
    final double ury = page.height - field.y;
    final String rect = '${_n(llx)} ${_n(lly)} ${_n(urx)} ${_n(ury)}';
    final StringBuffer buf = StringBuffer(
      '<</Type /Annot/Subtype /Widget/FT /${field.type}'
      '/T ${_pdfString(field.name)}/Rect [$rect]/P $pageId 0 R/F 4'
      '/AP <</N $apId 0 R>>',
    );
    if (field.type == 'Btn') {
      final String on = _sanitizeName(field.exportOn);
      buf.write(field.checked ? '/V /$on/AS /$on' : '/V /Off/AS /Off');
      if (field.radio) {
        buf.write('/Ff 32768');
      } else {
        buf.write('/Ff 0');
      }
    } else if (field.type == 'Ch') {
      buf.write('/V ${_pdfString(field.value)}');
      if (field.options.isNotEmpty) {
        buf.write('/Opt [');
        for (final String opt in field.options) {
          buf.write(_pdfString(opt));
        }
        buf.write(']');
      }
    } else {
      buf.write('/V ${_pdfString(field.value)}');
      if (field.multiline) {
        buf.write('/Ff 4096');
      }
    }
    buf.write('>>');
    return buf.toString();
  }

  static String _sanitizeName(String name) {
    final String cleaned = name.replaceAll(RegExp(r'[^A-Za-z0-9]'), '');
    return cleaned.isEmpty ? 'Yes' : cleaned;
  }

  static String _pdfString(String value) {
    var ascii = true;
    for (final int unit in value.codeUnits) {
      if (unit > 127) {
        ascii = false;
        break;
      }
    }
    if (ascii) {
      final String escaped = value
          .replaceAll('\\', r'\\')
          .replaceAll('(', r'\(')
          .replaceAll(')', r'\)');
      return '($escaped)';
    }
    // PDF Unicode string: UTF-16BE with BOM.
    final StringBuffer hex = StringBuffer('feff');
    for (final int unit in value.codeUnits) {
      hex.write((unit >> 8).toRadixString(16).padLeft(2, '0'));
      hex.write((unit & 0xff).toRadixString(16).padLeft(2, '0'));
    }
    return '<$hex>';
  }

  static String _pdfUri(String value) {
    var ascii = true;
    for (final int unit in value.codeUnits) {
      if (unit < 32 || unit > 126) {
        ascii = false;
        break;
      }
    }
    if (ascii) {
      return _pdfString(value);
    }
    final String hex = utf8.encode(value).map((int b) {
      return b.toRadixString(16).padLeft(2, '0');
    }).join();
    return '<$hex>';
  }
}

/// Class PdfEmbeddedImage.
class PdfEmbeddedImage {
  /// PdfEmbeddedImage API.
  const PdfEmbeddedImage({
    required this.name,
    required this.width,
    required this.height,
    required this.bytes,
    this.jpeg = false,
    this.maskBytes,
    this.interpolate = false,
    this.reuseAcrossPages = false,
    this.colorProfile,
  }) : _flateEncoded = false;

  /// Stores a losslessly compressed opaque RGB image. Callers preparing pages
  /// separately can release the decoded pixels before assembling the PDF.
  PdfEmbeddedImage.flateRgb({
    required this.name,
    required this.width,
    required this.height,
    required Uint8List rgb,
  }) : bytes = PdfFlate.compressImage(rgb),
       jpeg = false,
       maskBytes = null,
       interpolate = false,
       reuseAcrossPages = false,
       colorProfile = null,
       _flateEncoded = true;

  /// name API.
  final String name;

  /// width API.
  final int width;

  /// height API.
  final int height;

  /// Samples or compressed image data, according to the constructor used.
  final Uint8List bytes;

  /// jpeg API.
  final bool jpeg;

  /// Soft-mask bytes (`DeviceGray`, same size as [bytes] pixels).
  final Uint8List? maskBytes;

  final bool _flateEncoded;
  /// Smoothly sample the image and its mask when scaling.
  final bool interpolate;

  /// Use one PDF object when the same image instance appears on many pages.
  final bool reuseAcrossPages;

  /// Source ICC profile for a JPEG image, if available.
  final Uint8List? colorProfile;
}

/// Bookmark entry for the PDF document outline tree.
class PdfOutlineItem {
  /// PdfOutlineItem API.
  const PdfOutlineItem({
    required this.title,
    required this.pageIndex,
    this.destX = 0,
    this.destY = 0,
    this.children = const [],
    this.isOpen = true,
  }) : hasDestination = true;

  /// Section heading without a destination of its own.
  const PdfOutlineItem.group({
    required this.title,
    required this.children,
    this.isOpen = true,
  }) : hasDestination = false,
       pageIndex = -1,
       destX = 0,
       destY = 0;

  /// Visible outline title.
  final String title;

  /// Zero-based index into [PdfDocument.pages], or -1 for a group heading.
  final int pageIndex;

  /// Destination X in top-left page space.
  final double destX;

  /// Destination Y in top-left page space.
  final double destY;

  /// Whether clicking this bookmark jumps to a page.
  final bool hasDestination;

  /// Child bookmarks in document order.
  final List<PdfOutlineItem> children;

  /// Whether immediate children are initially visible in the bookmarks pane.
  final bool isOpen;
}

/// Class PdfLinkAnnot.
class PdfLinkAnnot {
  /// PdfLinkAnnot API.
  const PdfLinkAnnot({
    required this.x,
    required this.y,
    required this.width,
    required this.height,
    this.uri,
    this.destPage,
    this.destX,
    this.destY,
    this.file,
  });

  /// x API.
  final double x;

  /// y API.
  final double y;

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// uri API.
  final String? uri;

  /// destPage API.
  final int? destPage;

  /// Destination X in page space.
  final double? destX;

  /// destY API.
  final double? destY;

  /// file API.
  final String? file;
}

/// Class PdfPage.
class PdfPage {
  /// PdfPage API.
  PdfPage({
    required this.width,
    required this.height,
    required this.content,
    this.label,
    this.images = const <PdfEmbeddedImage>[],
    this.links = const <PdfLinkAnnot>[],
    this.acroFields = const <PdfAcroField>[],
    this.extGStates = const <String>{},
    this.axialGradients = const <PdfAxialGradient>[],
  });

  /// width API.
  final double width;

  /// height API.
  final double height;

  /// content API.
  final Uint8List content;

  /// Optional alternate page label. Null uses the one-based page number.
  final String? label;

  /// images API.
  final List<PdfEmbeddedImage> images;

  /// links API.
  final List<PdfLinkAnnot> links;

  /// Real AcroForm widgets on this page (optional).
  final List<PdfAcroField> acroFields;

  /// ExtGState resource names referenced by [content].
  final Set<String> extGStates;

  /// Shading resources referenced by [content].
  final List<PdfAxialGradient> axialGradients;
}

class _PdfObj {
  /// stream API.
  _PdfObj(this.id, this.dict)
    : stream = null,
      extra = '',
      applyFlateFilter = true,
      encoded = null;

  /// Already-encoded object body (dict or stream, no `obj` wrapper).
  _PdfObj.encoded(this.id, Uint8List this.encoded)
    : dict = '',
      stream = null,
      extra = '',
      applyFlateFilter = false;

  /// stream API.
  _PdfObj.stream(this.id, List<int> data, {this.extra = '', bool filter = true})
    : dict = '',
      stream = filter
          ? PdfFlate.compress(data)
          : (data is Uint8List ? data : Uint8List.fromList(data)),
      applyFlateFilter = filter,
      encoded = null;

  /// rawStream API.
  _PdfObj.rawStream(this.id, List<int> data, {this.extra = ''})
    : dict = '',
      stream = data is Uint8List ? data : Uint8List.fromList(data),
      applyFlateFilter = false,
      encoded = null;

  /// id API.
  final int id;

  /// dict API.
  final String dict;

  /// stream API.
  final Uint8List? stream;

  /// extra API.
  final String extra;

  /// When false, omit `/Filter /FlateDecode` (e.g. XMP metadata).
  final bool applyFlateFilter;

  /// Prebuilt object body.
  final Uint8List? encoded;

  void writeTo(void Function(Uint8List) append) {
    if (encoded != null) {
      append(utf8.encode('$id 0 obj\n'));
      append(encoded!);
      append(utf8.encode('\nendobj\n'));
      return;
    }
    if (stream == null) {
      append(utf8.encode('$id 0 obj\n$dict\nendobj\n'));
      return;
    }
    final String filter = !applyFlateFilter || extra.contains('/Filter')
        ? ''
        : '/Filter /FlateDecode ';
    final String header =
        '$id 0 obj\n<</Length ${stream!.length}$filter$extra>>\nstream\n';
    append(utf8.encode(header));
    append(stream!);
    append(utf8.encode('\nendstream\nendobj\n'));
  }
}
