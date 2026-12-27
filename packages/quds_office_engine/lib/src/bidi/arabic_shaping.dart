/// Arabic joining form after contextual analysis.
enum ArabicJoinForm { isolated, initial, medial, finalForm }

/// One shaped character. Diacritics keep [advanceFactor] = 0.
class ShapedChar {
  /// ShapedChar API.
  const ShapedChar({
    required this.codePoint,
    required this.form,
    required this.advanceFactor,
    required this.logicalIndex,
  });

  /// codePoint API.
  final int codePoint;

  /// form API.
  final ArabicJoinForm form;

  /// advanceFactor API.
  final double advanceFactor;

  /// logicalIndex API.
  final int logicalIndex;
}

/// Isolated / initial / medial / final shaping plus obligatory Lam-Alef ligatures.
abstract final class ArabicShaper {
  /// shape API.
  static List<ShapedChar> shape(String text) =>
      shapeCodePoints(text.runes.toList());

  /// Arabic joining and presentation forms are confined to these ranges.
  /// Presentation-form inputs may also need a nominal glyph fallback.
  static bool mayNeedShaping(int cp) =>
      (cp >= 0x0600 && cp <= 0x08ff) || (cp >= 0xfb50 && cp <= 0xfeff);

  /// One result per input code point, including consumed ligature characters.
  static List<ShapedChar> shapeCodePoints(List<int> cps) {
    if (cps.isEmpty) {
      return const <ShapedChar>[];
    }
    final List<_Join> joins = cps.map(_joinType).toList();
    final List<ArabicJoinForm> forms = List<ArabicJoinForm>.filled(
      cps.length,
      ArabicJoinForm.isolated,
    );
    for (int i = 0; i < cps.length; i++) {
      if (joins[i] == _Join.transparent || joins[i] == _Join.none) {
        forms[i] = ArabicJoinForm.isolated;
        continue;
      }
      final bool joinsPrev = _joinsLeft(joins, i);
      final bool joinsNext = _joinsRight(joins, i);
      if (joins[i] == _Join.right) {
        forms[i] = joinsPrev
            ? ArabicJoinForm.finalForm
            : ArabicJoinForm.isolated;
      } else {
        if (joinsPrev && joinsNext) {
          forms[i] = ArabicJoinForm.medial;
        } else if (joinsNext) {
          forms[i] = ArabicJoinForm.initial;
        } else if (joinsPrev) {
          forms[i] = ArabicJoinForm.finalForm;
        } else {
          forms[i] = ArabicJoinForm.isolated;
        }
      }
    }

    final List<ShapedChar> out = <ShapedChar>[];
    var logical = 0;
    for (int i = 0; i < cps.length; i++) {
      final int cp = cps[i];
      if (joins[i] == _Join.transparent ||
          joins[i] == _Join.causing ||
          cp == 0x200C) {
        out.add(
          ShapedChar(
            codePoint: cp,
            form: ArabicJoinForm.isolated,
            advanceFactor: 0,
            logicalIndex: logical,
          ),
        );
        logical += cp > 0xFFFF ? 2 : 1;
        continue;
      }
      if (cp == 0x0644 && i + 1 < cps.length) {
        int k = i + 1;
        while (k < cps.length && joins[k] == _Join.transparent) {
          k++;
        }
        if (k < cps.length && _alefLigature(cps[k]) != null) {
          final int lig = _alefLigature(cps[k])!;
          final bool finalForm =
              forms[i] == ArabicJoinForm.finalForm ||
              forms[i] == ArabicJoinForm.medial;
          out.add(
            ShapedChar(
              codePoint: finalForm ? lig + 1 : lig,
              form: finalForm
                  ? ArabicJoinForm.finalForm
                  : ArabicJoinForm.isolated,
              advanceFactor: 1,
              logicalIndex: logical,
            ),
          );
          logical += 1; // lam
          for (int t = i + 1; t < k; t++) {
            out.add(
              ShapedChar(
                codePoint: cps[t],
                form: ArabicJoinForm.isolated,
                advanceFactor: 0,
                logicalIndex: logical,
              ),
            );
            logical += cps[t] > 0xFFFF ? 2 : 1;
          }
          // The alef is inside the ligature. A zero-advance marker keeps the
          // line breaker from also painting a second alef beside لا.
          out.add(
            ShapedChar(
              codePoint: 0,
              form: ArabicJoinForm.isolated,
              advanceFactor: 0,
              logicalIndex: logical,
            ),
          );
          logical += cps[k] > 0xFFFF ? 2 : 1;
          i = k;
          continue;
        }
      }
      out.add(
        ShapedChar(
          codePoint: _presentation(cp, forms[i]),
          form: forms[i],
          advanceFactor: 1,
          logicalIndex: logical,
        ),
      );
      logical += cp > 0xFFFF ? 2 : 1;
    }
    return out;
  }

  /// Nominal letter for an Arabic presentation form, if [cp] is one.
  ///
  /// Lam-Alef ligatures (U+FEF5–U+FEFC) have no single nominal and return null.
  static int? nominalOf(int cp) => _nominal[cp];

  /// Fold presentation forms in [text] back to nominal Arabic.
  static String foldPresentation(String text) {
    final StringBuffer out = StringBuffer();
    for (final int cp in text.runes) {
      out.writeCharCode(nominalOf(cp) ?? cp);
    }
    return out.toString();
  }

  static bool _joinsLeft(List<_Join> joins, int i) {
    int j = i - 1;
    while (j >= 0 && joins[j] == _Join.transparent) {
      j--;
    }
    if (j < 0) {
      return false;
    }
    return joins[j] == _Join.dual || joins[j] == _Join.causing;
  }

  static bool _joinsRight(List<_Join> joins, int i) {
    int j = i + 1;
    while (j < joins.length && joins[j] == _Join.transparent) {
      j++;
    }
    if (j >= joins.length) {
      return false;
    }
    return joins[j] == _Join.dual ||
        joins[j] == _Join.right ||
        joins[j] == _Join.causing;
  }

  /// Isolated presentation-form start for Lam-Alef pairs (FEF5, FEF7, FEF9, FEFB).
  static int? _alefLigature(int alef) {
    switch (alef) {
      case 0x0622:
        return 0xFEF5;
      case 0x0623:
        return 0xFEF7;
      case 0x0625:
        return 0xFEF9;
      case 0x0627:
        return 0xFEFB;
      default:
        return null;
    }
  }

  static int _presentation(int cp, ArabicJoinForm form) {
    final List<int>? forms = _forms[cp];
    if (forms == null) {
      return cp;
    }
    return switch (form) {
      ArabicJoinForm.isolated => forms[0],
      ArabicJoinForm.finalForm => forms[1],
      ArabicJoinForm.initial => forms[2],
      ArabicJoinForm.medial => forms[3],
    };
  }

  static _Join _joinType(int cp) {
    if (cp == 0x200D) {
      return _Join.causing;
    }
    if (_transparent(cp)) {
      return _Join.transparent;
    }
    if (cp == 0x0640) return _Join.dual;
    if (_inRanges(_rightJoining, cp)) return _Join.right;
    if (_inRanges(_dualJoining, cp)) return _Join.dual;
    return _Join.none;
  }

  static bool _inRanges(List<int> ranges, int cp) {
    var low = 0;
    var high = ranges.length ~/ 2 - 1;
    while (low <= high) {
      final middle = (low + high) >> 1;
      if (cp < ranges[middle * 2]) {
        high = middle - 1;
      } else if (cp > ranges[middle * 2 + 1]) {
        low = middle + 1;
      } else {
        return true;
      }
    }
    return false;
  }

  static bool _transparent(int cp) {
    return (cp >= 0x0610 && cp <= 0x061A) ||
        (cp >= 0x064B && cp <= 0x065F) ||
        cp == 0x0670 ||
        (cp >= 0x06D6 && cp <= 0x06DC) ||
        (cp >= 0x06DF && cp <= 0x06E4) ||
        cp == 0x06E7 ||
        cp == 0x06E8 ||
        (cp >= 0x06EA && cp <= 0x06ED) ||
        cp == 0x0711 ||
        (cp >= 0x0730 && cp <= 0x074A) ||
        (cp >= 0x08CA && cp <= 0x08E1) ||
        (cp >= 0x08E3 && cp <= 0x08FF);
  }

  /// First and last code point of each run of letters that join only backwards
  /// (Unicode ArabicShaping: Arabic, Syriac and their supplements).
  static const List<int> _rightJoining = <int>[
    0x0622, 0x0625, //
    0x0627, 0x0627, //
    0x0629, 0x0629, //
    0x062F, 0x0632, //
    0x0648, 0x0648, //
    0x0671, 0x0673, //
    0x0675, 0x0677, //
    0x0688, 0x0699, //
    0x06C0, 0x06C0, //
    0x06C3, 0x06CB, //
    0x06CD, 0x06CD, //
    0x06CF, 0x06CF, //
    0x06D2, 0x06D3, //
    0x06D5, 0x06D5, //
    0x06EE, 0x06EF, //
    0x0710, 0x0710, //
    0x0715, 0x0719, //
    0x071E, 0x071E, //
    0x0728, 0x0728, //
    0x072A, 0x072A, //
    0x072C, 0x072C, //
    0x072F, 0x072F, //
    0x074D, 0x074D, //
    0x0759, 0x075B, //
    0x076B, 0x076C, //
    0x0771, 0x0771, //
    0x0773, 0x0774, //
    0x0778, 0x0779, //
    0x0840, 0x0840, //
    0x0846, 0x0847, //
    0x0849, 0x0849, //
    0x0854, 0x0854, //
    0x0856, 0x0858, //
    0x0867, 0x0867, //
    0x0869, 0x086A, //
    0x0870, 0x0882, //
    0x088E, 0x088E, //
    0x08AA, 0x08AC, //
    0x08AE, 0x08AE, //
    0x08B1, 0x08B2, //
    0x08B9, 0x08B9, //
  ];

  /// First and last code point of each run of letters that join on both sides.
  static const List<int> _dualJoining = <int>[
    0x0620, 0x0620, //
    0x0626, 0x0626, //
    0x0628, 0x0628, //
    0x062A, 0x062E, //
    0x0633, 0x063F, //
    0x0641, 0x0647, //
    0x0649, 0x064A, //
    0x066E, 0x066F, //
    0x0678, 0x0687, //
    0x069A, 0x06BF, //
    0x06C1, 0x06C2, //
    0x06CC, 0x06CC, //
    0x06CE, 0x06CE, //
    0x06D0, 0x06D1, //
    0x06FA, 0x06FC, //
    0x06FF, 0x06FF, //
    0x0712, 0x0714, //
    0x071A, 0x071D, //
    0x071F, 0x0727, //
    0x0729, 0x0729, //
    0x072B, 0x072B, //
    0x072D, 0x072E, //
    0x074E, 0x0758, //
    0x075C, 0x076A, //
    0x076D, 0x0770, //
    0x0772, 0x0772, //
    0x0775, 0x0777, //
    0x077A, 0x077F, //
    0x07CA, 0x07EA, //
    0x0841, 0x0845, //
    0x0848, 0x0848, //
    0x084A, 0x0853, //
    0x0855, 0x0855, //
    0x0860, 0x0860, //
    0x0862, 0x0865, //
    0x0868, 0x0868, //
    0x0886, 0x0886, //
    0x0889, 0x088D, //
    0x088F, 0x088F, //
    0x08A0, 0x08A9, //
    0x08AF, 0x08B0, //
    0x08B3, 0x08B8, //
    0x08BA, 0x08C8, //
  ];

  /// Isolated, Final, Initial, Medial presentation forms (FE7x/FE8x).
  static const Map<int, List<int>> _forms = <int, List<int>>{
    0x0621: <int>[0xFE80, 0xFE80, 0xFE80, 0xFE80],
    0x0622: <int>[0xFE81, 0xFE82, 0xFE81, 0xFE82],
    0x0623: <int>[0xFE83, 0xFE84, 0xFE83, 0xFE84],
    0x0624: <int>[0xFE85, 0xFE86, 0xFE85, 0xFE86],
    0x0625: <int>[0xFE87, 0xFE88, 0xFE87, 0xFE88],
    0x0626: <int>[0xFE89, 0xFE8A, 0xFE8B, 0xFE8C],
    0x0627: <int>[0xFE8D, 0xFE8E, 0xFE8D, 0xFE8E],
    0x0628: <int>[0xFE8F, 0xFE90, 0xFE91, 0xFE92],
    0x0629: <int>[0xFE93, 0xFE94, 0xFE93, 0xFE94],
    0x062A: <int>[0xFE95, 0xFE96, 0xFE97, 0xFE98],
    0x062B: <int>[0xFE99, 0xFE9A, 0xFE9B, 0xFE9C],
    0x062C: <int>[0xFE9D, 0xFE9E, 0xFE9F, 0xFEA0],
    0x062D: <int>[0xFEA1, 0xFEA2, 0xFEA3, 0xFEA4],
    0x062E: <int>[0xFEA5, 0xFEA6, 0xFEA7, 0xFEA8],
    0x062F: <int>[0xFEA9, 0xFEAA, 0xFEA9, 0xFEAA],
    0x0630: <int>[0xFEAB, 0xFEAC, 0xFEAB, 0xFEAC],
    0x0631: <int>[0xFEAD, 0xFEAE, 0xFEAD, 0xFEAE],
    0x0632: <int>[0xFEAF, 0xFEB0, 0xFEAF, 0xFEB0],
    0x0633: <int>[0xFEB1, 0xFEB2, 0xFEB3, 0xFEB4],
    0x0634: <int>[0xFEB5, 0xFEB6, 0xFEB7, 0xFEB8],
    0x0635: <int>[0xFEB9, 0xFEBA, 0xFEBB, 0xFEBC],
    0x0636: <int>[0xFEBD, 0xFEBE, 0xFEBF, 0xFEC0],
    0x0637: <int>[0xFEC1, 0xFEC2, 0xFEC3, 0xFEC4],
    0x0638: <int>[0xFEC5, 0xFEC6, 0xFEC7, 0xFEC8],
    0x0639: <int>[0xFEC9, 0xFECA, 0xFECB, 0xFECC],
    0x063A: <int>[0xFECD, 0xFECE, 0xFECF, 0xFED0],
    0x0641: <int>[0xFED1, 0xFED2, 0xFED3, 0xFED4],
    0x0642: <int>[0xFED5, 0xFED6, 0xFED7, 0xFED8],
    0x0643: <int>[0xFED9, 0xFEDA, 0xFEDB, 0xFEDC],
    0x0644: <int>[0xFEDD, 0xFEDE, 0xFEDF, 0xFEE0],
    0x0645: <int>[0xFEE1, 0xFEE2, 0xFEE3, 0xFEE4],
    0x0646: <int>[0xFEE5, 0xFEE6, 0xFEE7, 0xFEE8],
    0x0647: <int>[0xFEE9, 0xFEEA, 0xFEEB, 0xFEEC],
    0x0648: <int>[0xFEED, 0xFEEE, 0xFEED, 0xFEEE],
    0x0649: <int>[0xFEEF, 0xFEF0, 0xFBE8, 0xFBE9],
    0x064A: <int>[0xFEF1, 0xFEF2, 0xFEF3, 0xFEF4],
    // Letters of Persian, Urdu, Kurdish, Uyghur, Sindhi and Ottoman Turkish.
    0x0671: <int>[0xFB50, 0xFB51, 0xFB50, 0xFB51], // alef wasla
    0x0677: <int>[0xFBDD, 0xFBDD, 0xFBDD, 0xFBDD], // u with hamza above
    0x0679: <int>[0xFB66, 0xFB67, 0xFB68, 0xFB69], // tteh
    0x067A: <int>[0xFB5E, 0xFB5F, 0xFB60, 0xFB61], // tteheh
    0x067B: <int>[0xFB52, 0xFB53, 0xFB54, 0xFB55], // beeh
    0x067E: <int>[0xFB56, 0xFB57, 0xFB58, 0xFB59], // peh
    0x067F: <int>[0xFB62, 0xFB63, 0xFB64, 0xFB65], // teheh
    0x0680: <int>[0xFB5A, 0xFB5B, 0xFB5C, 0xFB5D], // beheh
    0x0683: <int>[0xFB76, 0xFB77, 0xFB78, 0xFB79], // nyeh
    0x0684: <int>[0xFB72, 0xFB73, 0xFB74, 0xFB75], // dyeh
    0x0686: <int>[0xFB7A, 0xFB7B, 0xFB7C, 0xFB7D], // tcheh
    0x0687: <int>[0xFB7E, 0xFB7F, 0xFB80, 0xFB81], // tcheheh
    0x0688: <int>[0xFB88, 0xFB89, 0xFB88, 0xFB89], // ddal
    0x068C: <int>[0xFB84, 0xFB85, 0xFB84, 0xFB85], // dahal
    0x068D: <int>[0xFB82, 0xFB83, 0xFB82, 0xFB83], // ddahal
    0x068E: <int>[0xFB86, 0xFB87, 0xFB86, 0xFB87], // dul
    0x0691: <int>[0xFB8C, 0xFB8D, 0xFB8C, 0xFB8D], // rreh
    0x0698: <int>[0xFB8A, 0xFB8B, 0xFB8A, 0xFB8B], // jeh
    0x06A4: <int>[0xFB6A, 0xFB6B, 0xFB6C, 0xFB6D], // veh
    0x06A6: <int>[0xFB6E, 0xFB6F, 0xFB70, 0xFB71], // peheh
    0x06A9: <int>[0xFB8E, 0xFB8F, 0xFB90, 0xFB91], // keheh
    0x06AD: <int>[0xFBD3, 0xFBD4, 0xFBD5, 0xFBD6], // ng
    0x06AF: <int>[0xFB92, 0xFB93, 0xFB94, 0xFB95], // gaf
    0x06B1: <int>[0xFB9A, 0xFB9B, 0xFB9C, 0xFB9D], // ngoeh
    0x06B3: <int>[0xFB96, 0xFB97, 0xFB98, 0xFB99], // gueh
    0x06BA: <int>[0xFB9E, 0xFB9F, 0xFB9E, 0xFB9F], // noon ghunna
    0x06BB: <int>[0xFBA0, 0xFBA1, 0xFBA2, 0xFBA3], // rnoon
    0x06BE: <int>[0xFBAA, 0xFBAB, 0xFBAC, 0xFBAD], // heh doachashmee
    0x06C0: <int>[0xFBA4, 0xFBA5, 0xFBA4, 0xFBA5], // heh with yeh above
    0x06C1: <int>[0xFBA6, 0xFBA7, 0xFBA8, 0xFBA9], // heh goal
    0x06C5: <int>[0xFBE0, 0xFBE1, 0xFBE0, 0xFBE1], // kirghiz oe
    0x06C6: <int>[0xFBD9, 0xFBDA, 0xFBD9, 0xFBDA], // oe
    0x06C7: <int>[0xFBD7, 0xFBD8, 0xFBD7, 0xFBD8], // u
    0x06C8: <int>[0xFBDB, 0xFBDC, 0xFBDB, 0xFBDC], // yu
    0x06C9: <int>[0xFBE2, 0xFBE3, 0xFBE2, 0xFBE3], // kirghiz yu
    0x06CB: <int>[0xFBDE, 0xFBDF, 0xFBDE, 0xFBDF], // ve
    0x06CC: <int>[0xFBFC, 0xFBFD, 0xFBFE, 0xFBFF], // farsi yeh
    0x06D0: <int>[0xFBE4, 0xFBE5, 0xFBE6, 0xFBE7], // e
    0x06D2: <int>[0xFBAE, 0xFBAF, 0xFBAE, 0xFBAF], // yeh barree
    0x06D3: <int>[
      0xFBB0,
      0xFBB1,
      0xFBB0,
      0xFBB1,
    ], // yeh barree with hamza above
  };

  static final Map<int, int> _nominal = <int, int>{
    for (final MapEntry<int, List<int>> entry in _forms.entries)
      for (final int form in entry.value) form: entry.key,
  };

  /// Presentation form → isolated Arabic letter, or [codePoint] if none.
  static int nominal(int codePoint) => _nominal[codePoint] ?? codePoint;
}

enum _Join { none, dual, right, transparent, causing }
