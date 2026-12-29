/// The order of words in a dictionary, for lists and tables.
///
/// `Österreich` stands beside `Oslo`, `ἀρχή` before `βίος`, and a word with
/// vowel signs beside the same word without. It is the order of German, English,
/// French and most others; languages that put letters with marks at the end of
/// the alphabet, as Swedish does, have none of their own here.
library;

import 'office_mark_folding.dart';

/// Compares by letters first, then by their marks, and by case last. It is 0
/// for equal texts only, or for those that differ in case with [ignoreCase].
int compareOfficeText(String a, String b, {bool ignoreCase = true}) {
  if (identical(a, b)) return 0;
  final first = _Letters(a);
  final second = _Letters(b);
  while (true) {
    final left = first.next();
    final right = second.next();
    if (left != right) return left < right ? -1 : 1;
    if (left < 0) break;
  }
  final marks = a.toLowerCase().compareTo(b.toLowerCase());
  // Capital letters come first.
  return marks != 0 || ignoreCase ? marks : a.compareTo(b);
}

/// The places of the letters of a text in the alphabet, one after another.
final class _Letters {
  _Letters(this.text);

  final String text;
  var _at = 0;
  List<int> _parts = const [];
  var _part = 0;

  /// The place of the next letter, or -1 at the end.
  int next() {
    if (_part < _parts.length) return _parts[_part++];
    while (_at < text.length) {
      final unit = text.codeUnitAt(_at++);
      if (unit < 0x80) {
        return _place(unit >= 0x41 && unit <= 0x5A ? unit + 0x20 : unit);
      }
      final parts = _places[unit] ??= _placesOf(unit);
      if (parts.isEmpty) continue;
      _parts = parts;
      _part = 1;
      return parts.first;
    }
    return -1;
  }
}

/// Leaves room for a letter between two others.
int _place(int unit) => unit * 2;

final _places = <int, List<int>>{};

List<int> _placesOf(int unit) {
  // Combining accents, vowel signs, and the signs that stand for ayin and hamza
  // in Latin letters. Halves of a character above U+FFFF count as they are.
  if (isOptionalMark(unit) || unit >= 0x2BB && unit <= 0x2BF) return const [];
  final lower = String.fromCharCode(unit).toLowerCase();
  final between = _after[lower];
  if (between != null) return [_place(between.codeUnitAt(0)) + 1];
  final letters = withoutOptionalMarks(lower);
  return [
    for (final letter in letters.codeUnits)
      if (!isOptionalMark(letter))
        for (final part
            in (_base[String.fromCharCode(letter)] ??
                    String.fromCharCode(letter))
                .codeUnits)
          _place(part),
  ];
}

/// Persian letters, and the Arabic ones that they follow
const _after = {'پ': 'ب', 'چ': 'ج', 'ژ': 'ز', 'گ': 'ك'};

/// Letters with their base: Latin ones, and final forms
final Map<String, String> _base = {
  for (final entry in _table.split(' ')) entry[0]: entry.substring(1),
};

const _table =
    'ςσ ךכ םמ ןנ ףפ ץצ '
    'ßss àa áa âa ãa äa åa æae çc èe ée êe ëe ìi íi îi ïi ðd ñn òo óo ôo '
    'õo öo øo ùu úu ûu üu ýy þth ÿy āa ăa ąa ćc ĉc ċc čc ďd đd ēe ĕe ėe '
    'ęe ěe ĝg ğg ġg ģg ĥh ħh ĩi īi ĭi įi ıi ĳij ĵj ķk ĸq ĺl ļl ľl łl ńn '
    'ņn ňn ŉn ŋn ōo ŏo őo œoe ŕr ŗr řr śs ŝs şs šs ţt ťt ŧt ũu ūu ŭu ůu '
    'űu ųu ŵw ŷy źz żz žz ſs ƀb ơo ưu ƶz ǆdz ǉlj ǌnj ǎa ǐi ǒo ǔu ǖu ǘu '
    'ǚu ǜu ǟa ǡa ǣae ǧg ǩk ǫo ǭo ǰj ǳdz ǵg ǹn ǻa ǽae ǿo ȁa ȃa ȅe ȇe ȉi '
    'ȋi ȍo ȏo ȑr ȓr ȕu ȗu șs țt ȟh ȧa ȩe ȫo ȭo ȯo ȱo ȳy ɨi ʉu ёе ḁa ḃb '
    'ḅb ḇb ḉc ḋd ḍd ḏd ḑd ḓd ḕe ḗe ḙe ḛe ḝe ḟf ḡg ḣh ḥh ḧh ḩh ḫh ḭi ḯi '
    'ḱk ḳk ḵk ḷl ḹl ḻl ḽl ḿm ṁm ṃm ṅn ṇn ṉn ṋn ṍo ṏo ṑo ṓo ṕp ṗp ṙr ṛr '
    'ṝr ṟr ṡs ṣs ṥs ṧs ṩs ṫt ṭt ṯt ṱt ṳu ṵu ṷu ṹu ṻu ṽv ṿv ẁw ẃw ẅw ẇw '
    'ẉw ẋx ẍx ẏy ẑz ẓz ẕz ẖh ẗt ẘw ẙy ẚa ẛs ẞss ạa ảa ấa ầa ẩa ẫa ậa ắa '
    'ằa ẳa ẵa ặa ẹe ẻe ẽe ếe ềe ểe ễe ệe ỉi ịi ọo ỏo ốo ồo ổo ỗo ộo ớo '
    'ờo ởo ỡo ợo ụu ủu ứu ừu ửu ữu ựu ỳy ỵy ỷy ỹy ﬀff ﬁfi ﬂfl ﬃffi ﬄffl '
    'ﬅst ﬆst';
