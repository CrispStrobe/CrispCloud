import 'dart:convert';
import 'dart:math' as math;
import 'dart:typed_data';

import '../../../fonts/sfnt_parser.dart';
import '../../pdf_font.dart';
import '../cos/pdf_cos.dart';
import '../cos/pdf_cos_write.dart';
import '../model/pdf_file.dart';

/// A recognized line in unrotated PDF user-space coordinates.
typedef PdfOcrLine = ({
  String text,
  double x,
  double y,
  double dx,
  double dy,
  double height,
  List<PdfOcrWordRange>? words,
});

/// Fractional positions along a line's baseline, in reading order.
typedef PdfOcrWordRange = ({double start, double end});

/// Adds an invisible, searchable text layer as a new PDF revision.
abstract final class PdfOcrTextLayer {
  // Exclude controls and Unicode markers that cannot carry OCR text.
  static final _encodingMarkers = RegExp(
    r'[\x00-\x08\x0E-\x1F\x7F-\x9F\uFEFF\uFFFE]',
  );
  static final _lineBreaks = RegExp(r'[\t-\r]+');
  static const _minNumber = .000001;
  static const _maxNumber = 1e21;

  /// Whether this new page-content revision is permitted for [file].
  static bool canWrite(PdfFile file) {
    if (!file.canEditNavigation) return false;
    final store = file.store;
    return !file.form.fields.any((field) {
      final id = field.objectId;
      if (field.type != 'Sig' || id == null) return false;
      final dictionary = store.asDict(PdfCosRef(id));
      return store.asDict(dictionary?['V']) != null;
    });
  }

  static Uint8List write(
    Uint8List original,
    Map<int, List<PdfOcrLine>> pages, {
    required SfntFont font,
  }) {
    final file = PdfFile.open(original);
    final store = file.store;
    final trailer = store.xref.trailer;
    final previous = store.reader.findLastStartXref();
    if (!canWrite(file) || previous < 0 || trailer['Root'] is! PdfCosRef) {
      throw StateError('PDF cannot accept an incremental OCR layer');
    }

    final lines = <int, List<PdfOcrLine>>{};
    final encoding = <int, int>{};
    for (final entry in pages.entries) {
      RangeError.checkValidIndex(entry.key, file.pageRecs, 'page');
      final seen = <(String, double, double, double, double, double)>{};
      for (final line in entry.value) {
        final clean = _cleanLine(line);
        if (clean == null ||
            !seen.add((
              clean.text,
              clean.x,
              clean.y,
              clean.dx,
              clean.dy,
              clean.height,
            ))) {
          continue;
        }
        (lines[entry.key] ??= []).add(clean);
        for (final rune in clean.text.runes) {
          encoding.putIfAbsent(rune, () => encoding.length + 1);
        }
      }
    }
    if (lines.isEmpty) return original;
    if (encoding.length > PdfCidEncoding.maxCharacters) {
      throw StateError('OCR layer has too many distinct characters');
    }
    final cid = PdfCidFont.invisibleText(font, {
      for (final entry in encoding.entries) entry.value: entry.key,
    });

    var next = math.max(file.nextObjectId, pdfCosInt(trailer['Size']) ?? 0);
    final body = BytesBuilder(copy: false)..addByte(0x0a);
    final objects = <({int id, int generation, int offset})>[];
    void writeObject(int id, Uint8List content, {int generation = 0}) {
      objects.add((
        id: id,
        generation: generation,
        offset: original.length + body.length,
      ));
      body
        ..add(ascii.encode('$id $generation obj\n'))
        ..add(content)
        ..add(ascii.encode('\nendobj\n'));
    }

    void writeDictionary(int id, String dict) =>
        writeObject(id, ascii.encode(dict));
    int stream(Uint8List data, {Map<String, PdfCos>? fields}) {
      final id = next++;
      writeObject(
        id,
        PdfCosWrite.encode(PdfCosStream(PdfCosDict(fields), data)),
      );
      return id;
    }

    final fontId = next++;
    final cidId = next++;
    final descId = next++;
    final fontFile = stream(
      cid.fontFile,
      fields: {'Length1': PdfCosInt(cid.fontFile.length)},
    );
    final unicodeId = stream(ascii.encode(cid.toUnicodeCmap));
    final mappingId = stream(cid.cidToGidMap!);
    writeDictionary(fontId, cid.type0Dict(cidId, unicodeId));
    writeDictionary(cidId, cid.cidFontDict(descId, cidToGidMapId: mappingId));
    writeDictionary(descId, cid.descriptorDict(fontFile));
    final prefix = PdfCosRef(stream(ascii.encode('q\n')));

    for (final entry in lines.entries) {
      final rec = file.pageRecs[entry.key];
      final id = rec.objectId!;
      final page = PdfCosDict(Map.of(rec.dict.values));
      final resources = PdfCosDict(
        Map.of(_resources(file, page)?.values ?? {}),
      );
      final fonts = PdfCosDict(
        Map.of(store.asDict(resources['Font'])?.values ?? {}),
      );
      var name = 'QudsOCR';
      for (var suffix = 1; fonts[name] != null; suffix++) {
        name = 'QudsOCR$suffix';
      }
      fonts[name] = PdfCosRef(fontId);
      resources['Font'] = fonts;
      page['Resources'] = resources;
      final content = StringBuffer('Q\nq\nBT\n3 Tr\n');
      for (final line in entry.value) {
        final width = math.sqrt(line.dx * line.dx + line.dy * line.dy);
        final a = line.dx / width;
        final b = line.dy / width;
        for (final (text, start, end) in _spans(line)) {
          // The CID font assigns an advance of one em to each character.
          final scale = math.max(
            _minNumber,
            100 * width * (end - start) / (line.height * text.runes.length),
          );
          final x = line.x + line.dx * start;
          final y = line.y + line.dy * start;
          content.writeln(
            '/$name ${_number(line.height)} Tf ${_number(scale)} Tz',
          );
          content.writeln(
            '${_number(a)} ${_number(b)} ${_number(-b)} ${_number(a)} '
            '${_number(x)} ${_number(y)} Tm',
          );
          final codes = text.runes
              .map((rune) => encoding[rune]!.toRadixString(16).padLeft(4, '0'))
              .join();
          content.writeln('<$codes> Tj');
        }
      }
      content.write('ET\nQ\n');
      final existing = page['Contents'];
      final array = store.asArray(existing);
      page['Contents'] = PdfCosArray([
        prefix,
        if (array != null)
          ...array.items
        else if (existing != null && store.deref(existing) is PdfCosStream)
          existing,
        PdfCosRef(stream(ascii.encode(content.toString()))),
      ]);
      writeObject(
        id,
        PdfCosWrite.encode(page),
        generation: store.xref.entries[id]!.gen,
      );
    }

    final start = original.length + body.length;
    final xref = StringBuffer('xref\n');
    for (final object in objects..sort((a, b) => a.id.compareTo(b.id))) {
      xref.writeln('${object.id} 1');
      xref.writeln(
        '${object.offset.toString().padLeft(10, '0')} '
        '${object.generation.toString().padLeft(5, '0')} n ',
      );
    }
    final updatedTrailer = PdfCosDict({
      'Size': PdfCosInt(next),
      'Prev': PdfCosInt(previous),
      for (final key in ['Root', 'Info', 'ID']) key: ?trailer[key],
    });
    body
      ..add(ascii.encode('${xref}trailer\n'))
      ..add(PdfCosWrite.encode(updatedTrailer))
      ..add(ascii.encode('\nstartxref\n$start\n%%EOF\n'));
    return (BytesBuilder(copy: false)
          ..add(original)
          ..add(body.takeBytes()))
        .takeBytes();
  }

  static PdfOcrLine? _cleanLine(PdfOcrLine line) {
    final text = line.text
        .replaceAll(_encodingMarkers, '')
        .replaceAll(_lineBreaks, ' ')
        .trim();
    final points = [
      line.x,
      line.y,
      line.dx,
      line.dy,
      line.x + line.dx,
      line.y + line.dy,
      line.height,
    ];
    if (text.isEmpty ||
        points.any((value) => !value.isFinite || value.abs() >= _maxNumber) ||
        line.height < _minNumber) {
      return null;
    }
    final width = math.sqrt(line.dx * line.dx + line.dy * line.dy);
    if (width < _minNumber || 100 * width / line.height >= _maxNumber) {
      return null;
    }
    return (
      text: text,
      x: line.x,
      y: line.y,
      dx: line.dx,
      dy: line.dy,
      height: line.height,
      words: line.words,
    );
  }

  static List<(String, double, double)> _spans(PdfOcrLine line) {
    final ranges = line.words;
    final fullLine = [(line.text, 0.0, 1.0)];
    if (ranges == null || ranges.isEmpty) return fullLine;
    final words = RegExp(r'\S+').allMatches(line.text).toList();
    if (words.length != ranges.length ||
        words.first.start != 0 ||
        words.last.end != line.text.length) {
      return fullLine;
    }
    final spans = <(String, double, double)>[];
    var previousEnd = 0.0;
    for (final (index, word) in words.indexed) {
      final range = ranges[index];
      if (!range.start.isFinite ||
          !range.end.isFinite ||
          range.start < 0 ||
          range.end > 1 ||
          range.end <= range.start ||
          (index > 0 && range.start < previousEnd)) {
        return fullLine;
      }
      if (index > 0) {
        final space = line.text.substring(words[index - 1].end, word.start);
        spans.add((space, previousEnd, range.start));
      }
      spans.add((word.group(0)!, range.start, range.end));
      previousEnd = range.end;
    }
    return spans;
  }

  static PdfCosDict? _resources(PdfFile file, PdfCosDict page) {
    final seen = <PdfCosDict>{};
    PdfCosDict? current = page;
    while (current != null && seen.add(current)) {
      final resources = file.store.asDict(current['Resources']);
      if (resources != null) return resources;
      current = file.store.asDict(current['Parent']);
    }
    return null;
  }

  static String _number(double value) {
    if (!value.isFinite || value.abs() >= _maxNumber) {
      throw ArgumentError.value(value, 'value', 'Invalid text geometry');
    }
    return value.toStringAsFixed(6);
  }
}
