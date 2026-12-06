import 'dart:math' as math;

import 'package:flutter/gestures.dart';
import 'package:flutter/material.dart';
import 'package:quds_office_engine/quds_office_engine.dart';

import 'office_controller.dart';
import 'office_dialog_default_action.dart';
import 'office_theme.dart';

typedef _Label = String Function(String en, String de, String ar);

_Label _labels(WordEditorController controller) {
  final strings = controller.config.strings;
  return (en, de, ar) => switch (strings) {
    OfficeStrings.german => de,
    OfficeStrings.arabic => ar,
    _ => en,
  };
}

/// Inserts an empty table with explicit dimensions and column sizing.
Future<void> showWordInsertTableDialog(
  BuildContext context,
  WordEditorController controller,
) async {
  if (!controller.config.allowsMutation) return;
  final document = controller.document;
  final tr = _labels(controller);
  var rows = 3;
  var columns = 3;
  double? width;
  final accepted = await _showForm(
    context,
    tr,
    title: tr('Insert Table', 'Tabelle einfügen', 'إدراج جدول'),
    action: tr('Insert', 'Einfügen', 'إدراج'),
    fields: [
      _number(
        tr,
        tr('Rows', 'Zeilen', 'صفوف'),
        3,
        (n) => rows = n!.toInt(),
        min: 1,
        max: 50,
        integer: true,
      ),
      _number(
        tr,
        tr('Columns', 'Spalten', 'أعمدة'),
        3,
        (n) => columns = n!.toInt(),
        min: 1,
        max: 20,
        integer: true,
      ),
      _number(
        tr,
        tr('Column width (pt)', 'Spaltenbreite (pt)', 'عرض العمود (نقطة)'),
        null,
        (n) => width = n,
        min: 12,
        max: 900,
        optional: true,
        hint: tr(
          'Blank fits the page',
          'Leer passt an die Seite an',
          'اتركه فارغًا لملاءمة الصفحة',
        ),
      ),
    ],
  );
  if (accepted &&
      !controller.isDisposed &&
      identical(controller.document, document)) {
    controller.insertTable(
      rows: rows,
      columns: columns,
      fitPage: width == null,
      focusFirstCell: true,
      columnWidths: width == null ? null : List.filled(columns, width!),
    );
  }
}

/// Chooses the heading of the second table before splitting the rows.
Future<void> showWordSplitTableDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table,
  int row,
) async {
  final choices = controller.splitTableHeadingChoices(table, row);
  if (choices.isEmpty) return;
  final document = controller.document;
  final sourceRow = table.rows[row];
  final tr = _labels(controller);
  var heading = WordTableSplitHeading.none;
  final labels = {
    WordTableSplitHeading.none: tr(
      'No added heading',
      'Keine zusätzliche Überschrift',
      'دون إضافة عنوان',
    ),
    WordTableSplitHeading.copy: tr(
      'Copy heading',
      'Überschrift kopieren',
      'نسخ العنوان',
    ),
    WordTableSplitHeading.styledBlank: tr(
      'Blank heading with source formatting',
      'Leere Überschrift mit Quellformatierung',
      'عنوان فارغ بتنسيق المصدر',
    ),
    WordTableSplitHeading.blank: tr(
      'Blank heading',
      'Leere Überschrift',
      'عنوان فارغ',
    ),
  };
  final accepted = await _showForm(
    context,
    tr,
    title: controller.config.strings.splitTable,
    action: tr('Split', 'Teilen', 'تقسيم'),
    fields: [
      _choice(
        tr(
          'Heading in the second table',
          'Überschrift der zweiten Tabelle',
          'عنوان الجدول الثاني',
        ),
        heading.name,
        {for (final choice in choices) choice.name: labels[choice]!},
        (value) => heading = WordTableSplitHeading.values.byName(value),
      ),
    ],
  );
  if (accepted &&
      !controller.isDisposed &&
      identical(controller.document, document) &&
      row < table.rows.length &&
      identical(table.rows[row], sourceRow)) {
    controller.splitTable(table, row, heading: heading);
  }
}

/// Chooses the rows and columns into which a cell is subdivided.
Future<void> showWordSplitCellDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table,
  int row,
  int column,
) async {
  if (!controller.config.allowsMutation ||
      !WordTable.canConfigureCellSplit(table, row, column)) {
    return;
  }
  final document = controller.document;
  final cell = table.rows[row].cells[column];
  final tr = _labels(controller);
  var rows = 1;
  var columns = WordTable.canSplitCell(table, row, column) ? 2 : 1;
  if (columns == 1) rows = 2;
  final accepted = await _showForm(
    context,
    tr,
    title: controller.config.strings.splitCell,
    action: tr('Split', 'Teilen', 'تقسيم'),
    fields: [
      _number(
        tr,
        tr('Rows', 'Zeilen', 'صفوف'),
        rows.toDouble(),
        (n) => rows = n!.toInt(),
        min: 1,
        max: 50,
        integer: true,
      ),
      _number(
        tr,
        tr('Columns', 'Spalten', 'أعمدة'),
        columns.toDouble(),
        (n) => columns = n!.toInt(),
        min: 1,
        max: 64,
        integer: true,
      ),
    ],
    validateSaved: () =>
        WordTable.canSplitCell(table, row, column, rows: rows, columns: columns)
        ? null
        : tr(
            'Choose a split that fits the table grid and creates at least two cells.',
            'Wählen Sie eine Aufteilung, die zum Tabellenraster passt und mindestens zwei Zellen erzeugt.',
            'اختر تقسيمًا يلائم شبكة الجدول وينشئ خليتين على الأقل.',
          ),
  );
  if (accepted &&
      !controller.isDisposed &&
      identical(controller.document, document) &&
      row < table.rows.length &&
      column < table.rows[row].cells.length &&
      identical(table.rows[row].cells[column], cell)) {
    controller.splitTableCell(
      table: table,
      row: row,
      column: column,
      rows: rows,
      columns: columns,
    );
  }
}

/// Replaces a table with ordinary editable paragraphs.
Future<void> showWordTableToTextDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table,
) async {
  if (!controller.canConvertTableToText(table)) return;
  final choice = await _tableConversionSeparator(
    context,
    controller,
    controller.config.strings.convertTableToText,
  );
  if (choice != null) {
    controller.convertTableToText(table, separator: choice.separator);
  }
}

/// Chooses up to three columns for a stable row sort.
Future<void> showWordSortTableDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table, {
  int? column,
}) async {
  if (!controller.canSortTableRows(table)) return;
  final tr = _labels(controller);
  final count = WordTable.columnCount(table);
  final repeating = WordTable.headerRowCount(table);
  final initialColumn = (column ?? 0).clamp(0, count - 1);
  final columns = [initialColumn, -1, -1];
  final kinds = List.filled(3, WordTableSortKind.text);
  final descending = List.filled(3, false);
  var headerRows = repeating;
  var caseSensitive = false;
  var locale = switch (controller.config.strings) {
    OfficeStrings.german => 'de',
    OfficeStrings.arabic => 'ar_EG',
    _ => 'en',
  };
  final title = controller.config.strings.sortTableRows;
  final action = tr('Sort', 'Sortieren', 'فرز');
  final accepted = await _showForm(
    context,
    tr,
    title: title,
    action: action,
    fields: [
      for (var index = 0; index < columns.length; index++)
        Row(
          children: [
            Expanded(
              child: _choice(
                index == 0
                    ? tr('Sort by', 'Sortieren nach', 'الفرز حسب')
                    : tr('Then by', 'Dann nach', 'ثم حسب'),
                '${columns[index]}',
                {
                  if (index > 0) '-1': tr('None', 'Keine', 'بلا'),
                  for (var i = 0; i < count; i++)
                    '$i': tr(
                      'Column ${i + 1}',
                      'Spalte ${i + 1}',
                      'العمود ${i + 1}',
                    ),
                },
                (value) => columns[index] = int.parse(value),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child: _choice(
                tr('Type', 'Typ', 'النوع'),
                'text',
                {
                  'text': tr('Text', 'Text', 'نص'),
                  'number': tr('Number', 'Zahl', 'رقم'),
                },
                (value) =>
                    kinds[index] = WordTableSortKind.values.byName(value),
              ),
            ),
            const SizedBox(width: 8),
            Expanded(
              child:
                  _choice(tr('Order', 'Reihenfolge', 'الترتيب'), 'ascending', {
                    'ascending': tr('Ascending', 'Aufsteigend', 'تصاعدي'),
                    'descending': tr('Descending', 'Absteigend', 'تنازلي'),
                  }, (value) => descending[index] = value == 'descending'),
            ),
          ],
        ),
      _number(
        tr,
        tr('Keep top rows', 'Obere Zeilen beibehalten', 'إبقاء الصفوف العليا'),
        repeating.toDouble(),
        (value) => headerRows = value!.toInt(),
        min: repeating.toDouble(),
        max: (table.rows.length - 1).toDouble(),
        integer: true,
      ),
      _choice(tr('Number format', 'Zahlenformat', 'تنسيق الأرقام'), locale, {
        'en': tr('English', 'Englisch', 'الإنجليزية'),
        'de': tr('German', 'Deutsch', 'الألمانية'),
        'ar_EG': tr('Arabic', 'Arabisch', 'العربية'),
      }, (value) => locale = value),
      _check(
        tr(
          'Match case',
          'Groß-/Kleinschreibung beachten',
          'مطابقة حالة الأحرف',
        ),
        caseSensitive,
        (value) => caseSensitive = value,
      ),
    ],
  );
  if (!accepted || !context.mounted || controller.isDisposed) return;
  final result = controller.sortTableRows(
    table,
    [
      for (final (index, selected) in columns.indexed)
        if (selected >= 0)
          (column: selected, kind: kinds[index], descending: descending[index]),
    ],
    headerRows: headerRows,
    locale: locale,
    caseSensitive: caseSensitive,
  );
  final message = switch (result) {
    WordTableSortOutcome.protectedRange => tr(
      'Sorting would separate a bookmark, comment, field, content control or tracked move.',
      'Beim Sortieren würde eine Textmarke, ein Kommentar, ein Feld, ein Inhaltssteuerelement oder eine nachverfolgte Verschiebung getrennt.',
      'سيؤدي الفرز إلى فصل إشارة مرجعية أو تعليق أو حقل أو عنصر تحكم أو نقل متعقب.',
    ),
    WordTableSortOutcome.unavailable => tr(
      'These rows cannot be sorted with the selected header boundary.',
      'Diese Zeilen können mit der gewählten Kopfzeilengrenze nicht sortiert werden.',
      'لا يمكن فرز هذه الصفوف مع حد الرأس المحدد.',
    ),
    _ => null,
  };
  if (message != null && context.mounted) {
    await showDialog<void>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(title),
        content: Text(message),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialogContext),
            child: Text(tr('OK', 'OK', 'موافق')),
          ),
        ],
      ),
    );
  }
}

/// Converts the selected paragraphs into a table using the chosen separator.
Future<void> showWordTextToTableDialog(
  BuildContext context,
  WordEditorController controller,
) async {
  if (!controller.canConvertTextToTable) return;
  final document = controller.document;
  final selection = controller.caret.normalizedRange;
  final choice = await _tableConversionSeparator(
    context,
    controller,
    controller.config.strings.convertTextToTable,
  );
  if (choice != null &&
      !controller.isDisposed &&
      identical(document, controller.document) &&
      selection == controller.caret.normalizedRange) {
    controller.convertTextToTable(separator: choice.separator);
  }
}

Future<({String? separator})?> _tableConversionSeparator(
  BuildContext context,
  WordEditorController controller,
  String title,
) async {
  final tr = _labels(controller);
  var separator = '\t';
  var custom = '';
  final accepted = await _showForm(
    context,
    tr,
    title: title,
    action: tr('Convert', 'Umwandeln', 'تحويل'),
    fields: [
      _choice(
        tr('Separate cells with', 'Zellen trennen durch', 'فصل الخلايا بـ'),
        separator,
        {
          '\t': tr('Tabs', 'Tabulatoren', 'علامات الجدولة'),
          ',': tr('Commas', 'Kommas', 'فواصل'),
          ';': tr('Semicolons', 'Semikolons', 'فواصل منقوطة'),
          '': tr('Paragraphs', 'Absätze', 'فقرات'),
        },
        (value) => separator = value,
      ),
      TextFormField(
        decoration: InputDecoration(
          labelText: tr(
            'Custom delimiter',
            'Eigenes Trennzeichen',
            'فاصل مخصص',
          ),
          helperText: tr(
            'Leave blank to use the list above',
            'Leer lassen, um die Auswahl oben zu verwenden',
            'اتركه فارغًا لاستخدام الاختيار أعلاه',
          ),
        ),
        validator: (value) =>
            value == null || value.isEmpty || WordTable.isTextSeparator(value)
            ? null
            : tr(
                'Enter one character',
                'Ein Zeichen eingeben',
                'أدخل حرفًا واحدًا',
              ),
        onSaved: (value) => custom = value ?? '',
      ),
    ],
  );
  if (!accepted) return null;
  return (
    separator: custom.isNotEmpty
        ? custom
        : separator.isEmpty
        ? null
        : separator,
  );
}

/// Edits the whole table, a cell, or the selected cells.
Future<void> showWordTableLayoutDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table, {
  int? rowIndex,
  int? columnIndex,
  bool cellLayout = false,
}) async {
  if (!controller.config.allowsMutation) return;
  final tr = _labels(controller);
  if (cellLayout || rowIndex != null && columnIndex != null) {
    final cells = controller.tableCellLayoutTargets(
      table,
      row: rowIndex,
      column: columnIndex,
    );
    if (cells.isEmpty) return;
    final cell = cells.first;
    final row = table.rows.firstWhere((row) => row.cells.contains(cell));
    final appearanceOnly = cells.length > 1 || WordTable.hasRowOmissions(table);
    const keep = 'keep';
    final keepCurrent = tr(
      'Keep current',
      'Aktuell beibehalten',
      'الإبقاء على الحالي',
    );
    final gridColumn = WordTable.gridStart(row, row.cells.indexOf(cell));
    late final widths = table.properties.preferredWidthPercent == null
        ? table.grid
        : controller.displayedTableGridWidths(table);
    late final initialWidth = gridColumn < widths.length
        ? widths[gridColumn]
        : cell.width;
    var rowHeight = row.height == 0 ? null : row.height;
    final initialSpacing = WordTable.cellSpacingPoints(row.cellSpacingTwips);
    var spacing = initialSpacing;
    var exact = row.heightIsExact;
    var allowBreak = !row.cantSplit;
    double? width;
    WmlJustification? alignment;
    var vertical = appearanceOnly ? keep : cell.verticalAlignment?.name ?? '';
    var wrapping = appearanceOnly
        ? keep
        : switch (cell.noWrap) {
            true => 'off',
            false => 'on',
            null => '',
          };
    final initialFit = cell.nativeFitText;
    var fit = appearanceOnly
        ? keep
        : initialFit == null
        ? ''
        : (cell.fitsText ? '1' : '0');
    final initialFitChoice = fit;
    var fill = appearanceOnly ? null : cell.directFillColor;
    var clearFill = false;
    var clearPadding = false;
    String? borderColor;
    double? borderWidth;
    var borderStyle = '';
    var borderTarget = 'visible';
    final initialPadding = appearanceOnly
        ? null
        : cell.paddingForDirection(table.properties.rightToLeft);
    final padding = <WmlCellEdge, double?>{
      WmlCellEdge.top: initialPadding?.top,
      WmlCellEdge.left: initialPadding?.left,
      WmlCellEdge.bottom: initialPadding?.bottom,
      WmlCellEdge.right: initialPadding?.right,
    };
    String flagChoice(bool? enabled) => switch (enabled) {
      true => 'on',
      false => 'off',
      null => '',
    };
    final edgeChoices = <WmlCellEdge, String>{
      for (final (edge, value) in [
        (WmlCellEdge.top, cell.borderTop),
        (WmlCellEdge.left, cell.borderLeft),
        (WmlCellEdge.bottom, cell.borderBottom),
        (WmlCellEdge.right, cell.borderRight),
      ])
        edge: appearanceOnly ? keep : flagChoice(value),
    };
    final edgeNames = _edgeNames(tr);
    final accepted = await _showForm(
      context,
      tr,
      title: cells.length == 1
          ? controller.config.strings.tableCellLayout
          : tr(
              'Cell Layout · ${cells.length} cells',
              'Zellenlayout · ${cells.length} Zellen',
              'تخطيط الخلايا · ${cells.length} خلايا',
            ),
      fields: [
        if (!appearanceOnly && WordTable.spanOf(cell) == 1)
          _number(
            tr,
            tr('Column width (pt)', 'Spaltenbreite (pt)', 'عرض العمود (نقطة)'),
            initialWidth,
            (n) {
              if (n != initialWidth) width = n;
            },
            min: 12,
            max: math.max(900, initialWidth ?? 0),
            optional: true,
          ),
        if (!appearanceOnly) ...[
          _number(
            tr,
            tr('Row height (pt)', 'Zeilenhöhe (pt)', 'ارتفاع الصف (نقطة)'),
            rowHeight,
            (n) => rowHeight = n,
            min: 1,
            max: math.max(1440, rowHeight ?? 0),
            optional: true,
            hint: tr(
              'Blank sizes to content',
              'Leer passt an den Inhalt an',
              'اتركه فارغًا لملاءمة المحتوى',
            ),
          ),
          _number(
            tr,
            tr(
              'Row cell spacing (pt)',
              'Zellabstand der Zeile (pt)',
              'تباعد خلايا الصف (نقطة)',
            ),
            spacing,
            (n) => spacing = n,
            min: 0,
            max: WordTable.maxCellSpacingPoints,
            optional: true,
            hint: tr(
              'Use inherited spacing',
              'Geerbten Zellabstand verwenden',
              'استخدام التباعد الموروث',
            ),
          ),
          _check(
            tr('Exact row height', 'Exakte Zeilenhöhe', 'ارتفاع صف ثابت'),
            exact,
            (value) => exact = value,
          ),
          _check(
            tr(
              'Allow row to break across pages',
              'Zeilenumbruch über Seiten zulassen',
              'السماح بتقسيم الصف عبر الصفحات',
            ),
            allowBreak,
            (value) => allowBreak = value,
          ),
        ],
        _alignment(
          tr,
          tr(
            'Cell text alignment',
            'Textausrichtung der Zelle',
            'محاذاة نص الخلية',
          ),
          null,
          (value) => alignment = value,
        ),
        _choice(
          tr(
            'Vertical alignment',
            'Vertikale Ausrichtung',
            'المحاذاة العمودية',
          ),
          vertical,
          {
            if (appearanceOnly) keep: keepCurrent,
            '': tr('Default', 'Standard', 'افتراضي'),
            'top': tr('Top', 'Oben', 'أعلى'),
            'center': tr('Middle', 'Mitte', 'وسط'),
            'bottom': tr('Bottom', 'Unten', 'أسفل'),
          },
          (value) => vertical = value,
        ),
        _choice(tr('Text wrapping', 'Textumbruch', 'التفاف النص'), wrapping, {
          if (appearanceOnly) keep: keepCurrent,
          '': tr('Default', 'Standard', 'افتراضي'),
          'on': tr('Wrap text', 'Text umbrechen', 'التفاف النص'),
          'off': tr('Keep on one line', 'Nicht umbrechen', 'سطر واحد'),
        }, (value) => wrapping = value),
        _choice(
          tr(
            'Fit text to cell',
            'Text an Zelle anpassen',
            'احتواء النص في الخلية',
          ),
          fit,
          {
            if (appearanceOnly) keep: keepCurrent,
            '': tr('Default', 'Standard', 'افتراضي'),
            '1': tr('Fit text', 'Text anpassen', 'احتواء النص'),
            '0': tr(
              'Do not fit text',
              'Text nicht anpassen',
              'عدم احتواء النص',
            ),
          },
          (value) => fit = value,
        ),
        _section(
          tr(
            'Cell padding (pt)',
            'Zellinnenabstand (pt)',
            'الحشو داخل الخلية (نقطة)',
          ),
        ),
        _fieldPairs([
          for (final edge in WmlCellEdge.values)
            _number(
              tr,
              edgeNames[edge]!,
              padding[edge],
              (n) => padding[edge] = n,
              min: 0,
              max: math.max(100, padding[edge] ?? 0),
              optional: true,
              hint: tr(
                'Use table default',
                'Tabellenstandard',
                'افتراضي الجدول',
              ),
            ),
        ]),
        if (appearanceOnly)
          _check(
            tr(
              'Use table padding',
              'Tabelleninnenabstand verwenden',
              'استخدام هوامش الجدول',
            ),
            clearPadding,
            (value) => clearPadding = value,
          ),
        _section(
          tr(
            'Borders and background',
            'Rahmen und Hintergrund',
            'الحدود والخلفية',
          ),
        ),
        _color(
          tr,
          tr('Cell background', 'Zellhintergrund', 'خلفية الخلية'),
          fill,
          (color) => fill = color,
        ),
        if (appearanceOnly)
          _check(
            tr(
              'Use table background',
              'Tabellenhintergrund verwenden',
              'استخدام خلفية الجدول',
            ),
            clearFill,
            (value) => clearFill = value,
          ),
        _fieldPairs([
          for (final edge in WmlCellEdge.values)
            _choice(edgeNames[edge]!, edgeChoices[edge]!, {
              if (appearanceOnly) keep: keepCurrent,
              '': tr('Use table default', 'Tabellenstandard', 'افتراضي الجدول'),
              'on': tr('Show', 'Anzeigen', 'إظهار'),
              'off': tr('Hide', 'Ausblenden', 'إخفاء'),
            }, (value) => edgeChoices[edge] = value),
        ]),
        _choice(tr('Border style', 'Rahmenstil', 'نمط الحدود'), borderStyle, {
          '': tr(
            'Keep current styles',
            'Aktuelle Stile beibehalten',
            'إبقاء الأنماط الحالية',
          ),
          ..._borderStyles(tr),
        }, (value) => borderStyle = value),
        _choice(
          tr(
            'Apply border styling to',
            'Rahmenstil anwenden auf',
            'تطبيق نمط الحدود على',
          ),
          borderTarget,
          {
            'visible': tr(
              'All visible edges',
              'Alle sichtbaren Kanten',
              'كل الحواف المرئية',
            ),
            for (final edge in WmlCellEdge.values) edge.name: edgeNames[edge]!,
          },
          (value) => borderTarget = value,
        ),
        _color(
          tr,
          tr('Border color', 'Rahmenfarbe', 'لون الحدود'),
          null,
          (color) => borderColor = color,
        ),
        _number(
          tr,
          tr('Border width (pt)', 'Rahmenbreite (pt)', 'عرض الحدود (نقطة)'),
          null,
          (n) => borderWidth = n,
          min: 0.125,
          max: 12,
          optional: true,
        ),
      ],
    );
    if (!accepted) return;
    final changeInk =
        borderStyle.isNotEmpty || borderColor != null || borderWidth != null;
    final editsPadding = padding.values.any((value) => value != null);

    void updateAppearance(WmlTableCell target) {
      final originalEdges = <WmlCellEdge, bool?>{
        WmlCellEdge.top: target.borderTop,
        WmlCellEdge.left: target.borderLeft,
        WmlCellEdge.bottom: target.borderBottom,
        WmlCellEdge.right: target.borderRight,
      };
      final edges = <WmlCellEdge, bool?>{
        for (final edge in WmlCellEdge.values)
          edge: switch (edgeChoices[edge]) {
            keep => originalEdges[edge],
            'on' => true,
            'off' => false,
            _ => null,
          },
      };
      final ink = <WmlCellEdge, WmlCellBorder>{};
      for (final edge in WmlCellEdge.values) {
        final previous = target.borders[edge];
        final previousInk = switch (previous?.style) {
          'none' || 'nil' => null,
          _ => previous,
        };
        if (edges[edge] != false &&
            (edges[edge] ?? table.properties.borders) &&
            changeInk &&
            (borderTarget == 'visible' || borderTarget == edge.name)) {
          edges[edge] = true;
          ink[edge] = WmlCellBorder(
            style: borderStyle.isEmpty
                ? previousInk?.style ?? table.properties.borderStyle
                : borderStyle,
            color: borderColor ?? previousInk?.color,
            width: borderWidth ?? previousInk?.width,
          );
        } else if (previous != null &&
            (edges[edge] == originalEdges[edge] ||
                (edges[edge] == true && previousInk != null))) {
          ink[edge] = previous;
        }
      }
      if (vertical != keep) {
        target.verticalAlignment = WmlCellVerticalAlignment.values
            .where((alignment) => alignment.name == vertical)
            .firstOrNull;
      }
      if (wrapping != keep) {
        target.noWrap = switch (wrapping) {
          'off' => true,
          'on' => false,
          _ => null,
        };
      }
      if (fit != keep) {
        target.nativeFitText = !appearanceOnly && fit == initialFitChoice
            ? initialFit
            : (fit.isEmpty ? null : fit);
      }
      if (!appearanceOnly || clearFill || fill != null) {
        target.fillColor = clearFill ? null : fill;
      }
      target
        ..borderTop = edges[WmlCellEdge.top]
        ..borderLeft = edges[WmlCellEdge.left]
        ..borderBottom = edges[WmlCellEdge.bottom]
        ..borderRight = edges[WmlCellEdge.right]
        ..borders = ink;
      final previousPadding = target.paddingForDirection(
        table.properties.rightToLeft,
      );
      final updatedPadding = clearPadding || (!appearanceOnly && !editsPadding)
          ? null
          : (
              left:
                  padding[WmlCellEdge.left] ??
                  (appearanceOnly ? previousPadding?.left : null),
              top:
                  padding[WmlCellEdge.top] ??
                  (appearanceOnly ? previousPadding?.top : null),
              right:
                  padding[WmlCellEdge.right] ??
                  (appearanceOnly ? previousPadding?.right : null),
              bottom:
                  padding[WmlCellEdge.bottom] ??
                  (appearanceOnly ? previousPadding?.bottom : null),
            );
      if ((!appearanceOnly || clearPadding || editsPadding) &&
          updatedPadding != previousPadding) {
        target.padding = updatedPadding;
      }
    }

    if (appearanceOnly) {
      final changedAppearance =
          vertical != keep ||
          wrapping != keep ||
          fit != keep ||
          fill != null ||
          clearFill ||
          editsPadding ||
          clearPadding ||
          changeInk ||
          edgeChoices.values.any((value) => value != keep);
      controller.applyTableCellAppearance(
        table,
        cells,
        textAlignment: alignment,
        updateAppearance: changedAppearance ? updateAppearance : null,
      );
    } else {
      controller.applyTableCellLayout(
        table,
        cell,
        rowHeight: rowHeight,
        exactHeight: exact,
        allowRowBreak: allowBreak,
        cellSpacing: spacing == initialSpacing ? null : (points: spacing),
        columnWidth: width,
        textAlignment: alignment,
        updateAppearance: updateAppearance,
      );
    }
    return;
  }

  if (WordTable.hasRowOmissions(table)) return;
  final properties = table.properties;
  final initialLook = properties.styleLook;
  var firstRow = initialLook.firstRow;
  var lastRow = initialLook.lastRow;
  var firstColumn = initialLook.firstColumn;
  var lastColumn = initialLook.lastColumn;
  var bandedRows = initialLook.bandedRows;
  var bandedColumns = initialLook.bandedColumns;
  var alignment = properties.alignment;
  final padding = properties.cellInsets;
  final uniformPadding =
      padding.left == padding.top &&
      padding.top == padding.right &&
      padding.right == padding.bottom;
  double? margin = uniformPadding ? padding.left : null;
  final paddingHint = tr(
    'Left ${padding.left} · Right ${padding.right} · Top ${padding.top} · Bottom ${padding.bottom}',
    'Links ${padding.left} · Rechts ${padding.right} · Oben ${padding.top} · Unten ${padding.bottom}',
    'يسار ${padding.left} · يمين ${padding.right} · أعلى ${padding.top} · أسفل ${padding.bottom}',
  );
  var indent = properties.leadingIndent;
  final initialSpacing = WordTable.cellSpacingPoints(
    properties.cellSpacingTwips,
  );
  var spacing = initialSpacing;
  var borders = properties.borders;
  var rtl = properties.rightToLeft;
  var fill = properties.fillColor;
  var borderStyle = properties.borderStyle;
  var borderWidth = properties.borderWidth;
  var borderColor = properties.borderColor;
  final initialWidth = WordTable.gridWidth(table);
  final initialPercent = properties.preferredWidthPercent;
  var percent = initialPercent;
  var title = properties.title;
  var description = properties.description;
  final initialHeaderRows = WordTable.headerRowCount(table);
  final initialKeepTogether = WordTable.keepsTogether(table);
  var keepTogether = initialKeepTogether;
  int? headerRows;
  double? width;
  final accepted = await _showForm(
    context,
    tr,
    title: controller.config.strings.tableLayout,
    fields: [
      _check(
        tr(
          'Keep table together',
          'Tabelle zusammenhalten',
          'إبقاء الجدول معًا',
        ),
        keepTogether,
        (value) => keepTogether = value,
      ),
      _number(
        tr,
        tr(
          'Repeating header rows',
          'Wiederholte Kopfzeilen',
          'صفوف الرأس المتكررة',
        ),
        initialHeaderRows.toDouble(),
        (count) {
          if (count != initialHeaderRows) headerRows = count!.toInt();
        },
        min: 0,
        max: table.rows.length.toDouble(),
        integer: true,
      ),
      _alignment(
        tr,
        tr('Table alignment', 'Tabellenausrichtung', 'محاذاة الجدول'),
        alignment,
        (value) {
          if (value != null) alignment = value;
        },
      ),
      _number(
        tr,
        tr(
          'Leading indent (pt)',
          'Einzug am Tabellenanfang (pt)',
          'المسافة البادئة للجدول (نقطة)',
        ),
        indent,
        (value) => indent = value,
        min: -1638.4,
        max: 1638.35,
        optional: true,
      ),
      _number(
        tr,
        tr('Table width (pt)', 'Tabellenbreite (pt)', 'عرض الجدول (نقطة)'),
        initialPercent == null && initialWidth > 0 ? initialWidth : null,
        (n) {
          if (n != initialWidth || initialPercent != null) width = n;
        },
        min: 12,
        max: math.max(2400, initialWidth),
        optional: true,
      ),
      _number(
        tr,
        tr('Relative width (%)', 'Relative Breite (%)', 'العرض النسبي (%)'),
        initialPercent,
        (n) => percent = n,
        min: 0.02,
        max: 100,
        optional: true,
      ),
      _number(
        tr,
        tr(
          'Cell padding (pt)',
          'Zellinnenabstand (pt)',
          'الحشو داخل الخلية (نقطة)',
        ),
        margin,
        (n) => margin = n,
        min: 0,
        max: math.max(100, margin ?? 0),
        optional: !uniformPadding,
        hint: uniformPadding ? null : paddingHint,
      ),
      _number(
        tr,
        tr('Cell spacing (pt)', 'Zellabstand (pt)', 'تباعد الخلايا (نقطة)'),
        spacing,
        (n) => spacing = n,
        min: 0,
        max: WordTable.maxCellSpacingPoints,
        optional: true,
        hint: tr(
          'Use table style',
          'Tabellenstil verwenden',
          'استخدام نمط الجدول',
        ),
      ),
      _check(
        tr('Show borders', 'Rahmen anzeigen', 'إظهار الحدود'),
        borders,
        (value) => borders = value,
      ),
      _choice(tr('Border style', 'Rahmenstil', 'نمط الحدود'), borderStyle, {
        if (!_borderStyles(tr).containsKey(borderStyle))
          borderStyle: borderStyle,
        ..._borderStyles(tr),
      }, (value) => borderStyle = value),
      _color(
        tr,
        tr('Border color', 'Rahmenfarbe', 'لون الحدود'),
        borderColor,
        (color) => borderColor = color,
      ),
      _number(
        tr,
        tr('Border width (pt)', 'Rahmenbreite (pt)', 'عرض الحدود (نقطة)'),
        borderWidth,
        (n) => borderWidth = n!,
        min: 0.125,
        max: math.max(12, borderWidth),
      ),
      _color(
        tr,
        tr('Table background', 'Tabellenhintergrund', 'خلفية الجدول'),
        fill,
        (color) => fill = color,
      ),
      _check(
        tr(
          'Right-to-left columns',
          'Spalten von rechts nach links',
          'الأعمدة من اليمين إلى اليسار',
        ),
        rtl,
        (value) => rtl = value,
      ),
      TextFormField(
        initialValue: title,
        decoration: InputDecoration(
          labelText: tr('Table title', 'Tabellentitel', 'عنوان الجدول'),
        ),
        onSaved: (value) => title = value == '' ? null : value,
      ),
      TextFormField(
        initialValue: description,
        minLines: 2,
        maxLines: 4,
        decoration: InputDecoration(
          labelText: tr(
            'Table description',
            'Tabellenbeschreibung',
            'وصف الجدول',
          ),
        ),
        onSaved: (value) => description = value == '' ? null : value,
      ),
      if (properties.styleId != null) ...[
        const Divider(),
        Text(
          tr(
            'Table style options',
            'Tabellenstiloptionen',
            'خيارات نمط الجدول',
          ),
        ),
        _check(
          tr('First row', 'Erste Zeile', 'الصف الأول'),
          firstRow,
          (value) => firstRow = value,
        ),
        _check(
          tr('Last row', 'Letzte Zeile', 'الصف الأخير'),
          lastRow,
          (value) => lastRow = value,
        ),
        _check(
          tr('First column', 'Erste Spalte', 'العمود الأول'),
          firstColumn,
          (value) => firstColumn = value,
        ),
        _check(
          tr('Last column', 'Letzte Spalte', 'العمود الأخير'),
          lastColumn,
          (value) => lastColumn = value,
        ),
        _check(
          tr('Banded rows', 'Gebänderte Zeilen', 'صفوف متناوبة'),
          bandedRows,
          (value) => bandedRows = value,
        ),
        _check(
          tr('Banded columns', 'Gebänderte Spalten', 'أعمدة متناوبة'),
          bandedColumns,
          (value) => bandedColumns = value,
        ),
      ],
    ],
    validateSaved: () => width != null && percent != null
        ? tr(
            'Choose either a width in points or a relative width.',
            'Wähle entweder eine Breite in Punkten oder eine relative Breite.',
            'اختر العرض بالنقاط أو العرض النسبي.',
          )
        : null,
  );
  if (accepted) {
    controller.applyTableLayout(
      table,
      alignment: alignment,
      cellMargin: margin ?? properties.cellMargin,
      replaceImportedCellMargins: !uniformPadding && margin != null,
      borders: borders,
      rightToLeft: rtl,
      width: width,
      headerRows: headerRows,
      keepTogether: keepTogether == initialKeepTogether ? null : keepTogether,
      leadingIndent: indent == properties.leadingIndent
          ? null
          : (points: indent),
      cellSpacing: spacing == initialSpacing ? null : (points: spacing),
      relativeWidth: percent == initialPercent ? null : (percent: percent),
      styleLook: properties.styleId == null
          ? null
          : WmlTableStyleLook(
              firstRow: firstRow,
              lastRow: lastRow,
              firstColumn: firstColumn,
              lastColumn: lastColumn,
              bandedRows: bandedRows,
              bandedColumns: bandedColumns,
            ),
      metadata: (title: title, description: description),
      appearance: (
        fill: fill,
        borderColor: borderColor,
        borderStyle: borderStyle,
        borderWidth: borderWidth,
      ),
    );
  }
}

Map<WmlCellEdge, String> _edgeNames(_Label tr) => {
  WmlCellEdge.top: tr('Top', 'Oben', 'أعلى'),
  WmlCellEdge.left: tr('Left', 'Links', 'يسار'),
  WmlCellEdge.bottom: tr('Bottom', 'Unten', 'أسفل'),
  WmlCellEdge.right: tr('Right', 'Rechts', 'يمين'),
};

typedef _TableStyleGalleryChoice = ({
  String id,
  String label,
  Map<String, String?> fills,
  int? rowBandSize,
  int? columnBandSize,
  WordTableStylePreset? preset,
});

/// Chooses a built-in or document-defined table style.
Future<void> showWordTableStyleGallery(
  BuildContext context,
  WordEditorController controller,
  WmlTable table,
) async {
  if (!controller.config.allowsMutation || WordTable.hasRowOmissions(table)) {
    return;
  }
  final document = controller.document;
  final tr = _labels(controller);
  final deserializer = WordDeserializer();
  final presets = deserializer.availableTableStylePresets(document);
  final presetFills = deserializer.tableStylePresetFills(document);
  _TableStyleGalleryChoice presetChoice(WordTableStylePreset preset) => (
    id: preset.id,
    label: switch (preset) {
      WordTableStylePreset.plain => tr('Plain', 'Schlicht', 'بسيط'),
      WordTableStylePreset.slate => tr('Slate', 'Schiefer', 'أردوازي'),
      WordTableStylePreset.ocean => tr('Ocean', 'Ozean', 'محيط'),
      WordTableStylePreset.meadow => tr('Meadow', 'Wiese', 'مرج'),
      WordTableStylePreset.sand => tr('Sand', 'Sand', 'رملي'),
      _ => tr(
        'Theme accent ${preset.themeAccent}',
        'Designakzent ${preset.themeAccent}',
        'لون النسق ${preset.themeAccent}',
      ),
    },
    fills: presetFills[preset]!,
    rowBandSize: null,
    columnBandSize: null,
    preset: preset,
  );
  final choices = <_TableStyleGalleryChoice>[
    for (final preset in presets)
      if (preset.themeAccent == null) presetChoice(preset),
    for (final style in deserializer.documentTableStyles(document))
      (
        id: style.id,
        label: style.label,
        fills: style.fills,
        rowBandSize: style.rowBandSize,
        columnBandSize: style.columnBandSize,
        preset: null,
      ),
    for (final preset in presets)
      if (preset.themeAccent != null) presetChoice(preset),
  ];
  final selected = await showDialog<_TableStyleGalleryChoice>(
    context: context,
    builder: (context) => AlertDialog(
      title: Text(controller.config.strings.tableStyles),
      content: SizedBox(
        width: 424,
        height: math.min(
          math.min(324, math.max(1, (choices.length / 3).ceil()) * 88.0),
          MediaQuery.sizeOf(context).height * 0.53,
        ),
        child: choices.isEmpty
            ? Text(
                tr(
                  'This document has no available table styles.',
                  'Für dieses Dokument sind keine Tabellenformatvorlagen verfügbar.',
                  'لا توجد أنماط جداول متاحة لهذا المستند.',
                ),
              )
            : GridView.builder(
                gridDelegate: const SliverGridDelegateWithMaxCrossAxisExtent(
                  maxCrossAxisExtent: 142,
                  mainAxisExtent: 80,
                  crossAxisSpacing: 8,
                  mainAxisSpacing: 8,
                ),
                itemCount: choices.length,
                itemBuilder: (context, index) {
                  final choice = choices[index];
                  final selected = table.properties.styleId == choice.id;
                  return Semantics(
                    selected: selected,
                    child: Tooltip(
                      message: choice.label,
                      child: OutlinedButton(
                        style: OutlinedButton.styleFrom(
                          padding: const EdgeInsets.symmetric(horizontal: 6),
                          side: selected
                              ? BorderSide(
                                  color: Theme.of(context).colorScheme.primary,
                                  width: 2,
                                )
                              : null,
                        ),
                        onPressed: () => Navigator.pop(context, choice),
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            _TableStylePreview(
                              choice,
                              table.properties.styleLook,
                            ),
                            const SizedBox(height: 4),
                            Text(
                              choice.label,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                },
              ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel', 'Abbrechen', 'إلغاء')),
        ),
      ],
    ),
  );
  if (selected == null || !identical(document, controller.document)) return;
  if (selected.preset case final preset?) {
    controller.applyTableStylePreset(table, preset);
  } else {
    controller.applyDocumentTableStyle(table, selected.id);
  }
}

class _TableStylePreview extends StatelessWidget {
  const _TableStylePreview(this.choice, this.look);

  final _TableStyleGalleryChoice choice;
  final WmlTableStyleLook look;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context).colorScheme;
    Color fill(String? rgb) => rgb == null
        ? theme.surface
        : Color(0xff000000 | int.parse(rgb, radix: 16));
    final sample = WmlTable(
      grid: [20, 20, 20],
      properties: WmlTableProps()
        ..styleLook = look
        ..styleRowBandSize = choice.rowBandSize
        ..styleColumnBandSize = choice.columnBandSize
        ..styleFills = choice.fills,
      rows: [
        for (var row = 0; row < 4; row++)
          WmlTableRow(cells: List.generate(3, (_) => WmlTableCell())),
      ],
    );
    return ColoredBox(
      color: theme.outline,
      child: Padding(
        padding: const EdgeInsets.all(1),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var row = 0; row < sample.rows.length; row++)
              Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  for (var column = 0; column < 3; column++)
                    Container(
                      width: 20,
                      height: 7,
                      margin: const EdgeInsets.all(0.5),
                      color: fill(
                        WordTable.conditionalFill(sample, row, column, 1, 3),
                      ),
                    ),
                ],
              ),
          ],
        ),
      ),
    );
  }
}

/// Edits a formula in the addressed cell without overwriting other content.
Future<void> showWordTableFormulaDialog(
  BuildContext context,
  WordEditorController controller,
  WmlTable table,
  int row,
  int column,
) async {
  if (!controller.canSetTableFormula(table, row, column)) return;
  final tr = _labels(controller);
  final document = controller.document;
  final cell = table.rows[row].cells[column];
  var code = WordTableFormulas.field(cell)?.fieldInstruction ?? '=SUM(ABOVE)';
  final accepted = await _showForm(
    context,
    tr,
    title: controller.config.strings.tableFormula,
    fields: [
      _FormulaFields(
        tr: tr,
        table: table,
        row: row,
        column: column,
        initialCode: code,
        separators: document.fieldNumberSeparators,
        save: (text) => code = text,
      ),
    ],
    validateSaved: () =>
        WordTableFormulas.preview(
              table,
              row,
              column,
              code,
              document: document,
            ) ==
            null
        ? tr(
            'Enter a valid table formula.',
            'Gib eine gültige Tabellenformel ein.',
            'أدخل صيغة جدول صالحة.',
          )
        : null,
  );
  if (accepted &&
      !controller.isDisposed &&
      identical(document, controller.document) &&
      row < table.rows.length &&
      column < table.rows[row].cells.length &&
      identical(table.rows[row].cells[column], cell)) {
    controller.setTableFormula(table, row, column, code);
  }
}

class _FormulaFields extends StatefulWidget {
  const _FormulaFields({
    required this.tr,
    required this.table,
    required this.row,
    required this.column,
    required this.initialCode,
    required this.separators,
    required this.save,
  });

  final _Label tr;
  final WmlTable table;
  final int row;
  final int column;
  final String initialCode;
  final WmlFieldNumberSeparators? separators;
  final ValueChanged<String> save;

  @override
  State<_FormulaFields> createState() => _FormulaFieldsState();
}

class _FormulaFieldsState extends State<_FormulaFields> {
  late final _formula = TextEditingController(text: widget.initialCode);
  late final _index = TextEditingController(text: '${widget.row + 1}');
  String? _error;

  @override
  void dispose() {
    _index.dispose();
    _formula.dispose();
    super.dispose();
  }

  void _sumBand({required bool byRow}) {
    final index = int.tryParse(_index.text.trim());
    final settings = widget.separators;
    final useSemicolon =
        settings?.list == ';' ||
        (settings?.decimal == ',' && settings?.list != ',');
    final arguments = index == null
        ? null
        : WordTableFormulas.numberedBandArgument(
            widget.table,
            widget.row,
            widget.column,
            byRow: byRow,
            index: index,
            separator: useSemicolon ? ';' : ',',
          );
    if (arguments == null) {
      setState(() {
        _error = widget.tr(
          'Choose a row or column with at least one other cell.',
          'Wähle eine Zeile oder Spalte mit mindestens einer anderen Zelle.',
          'اختر صفًا أو عمودًا يضم خلية أخرى على الأقل.',
        );
      });
      return;
    }
    setState(() => _error = null);
    final current = _formula.text;
    final switchStart = current.indexOf(r'\');
    final suffix = switchStart < 0 ? '' : ' ${current.substring(switchStart)}';
    final code = '=SUM($arguments)$suffix';
    _formula.value = TextEditingValue(
      text: code,
      selection: TextSelection.collapsed(offset: code.length),
    );
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    return Column(
      children: [
        TextFormField(
          autofocus: true,
          controller: _formula,
          decoration: InputDecoration(
            labelText: tr('Formula', 'Formel', 'الصيغة'),
            hintText: widget.separators?.decimal == ','
                ? r'=A1*B1 \# "0,00"'
                : r'=A1*B1 \# "0.00"',
          ),
          onSaved: (text) => widget.save(text ?? ''),
        ),
        const SizedBox(height: 8),
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            SizedBox(
              width: 128,
              child: TextField(
                controller: _index,
                keyboardType: TextInputType.number,
                decoration: InputDecoration(
                  labelText: tr(
                    'Row or column',
                    'Zeile oder Spalte',
                    'صف أو عمود',
                  ),
                ),
                onChanged: (_) {
                  if (_error != null) setState(() => _error = null);
                },
              ),
            ),
            TextButton(
              onPressed: () => _sumBand(byRow: true),
              child: Text(tr('Sum row', 'Zeilensumme', 'مجموع الصف')),
            ),
            TextButton(
              onPressed: () => _sumBand(byRow: false),
              child: Text(tr('Sum column', 'Spaltensumme', 'مجموع العمود')),
            ),
          ],
        ),
        if (_error case final message?)
          Text(
            message,
            style: TextStyle(color: Theme.of(context).colorScheme.error),
          ),
      ],
    );
  }
}

Map<String, String> _borderStyles(_Label tr) => {
  'single': tr('Solid', 'Durchgezogen', 'متصل'),
  'dotted': tr('Dotted', 'Gepunktet', 'منقط'),
  'dashed': tr('Dashed', 'Gestrichelt', 'متقطع'),
  'double': tr('Double', 'Doppelt', 'مزدوج'),
  'thinThickSmallGap': tr(
    'Thin–thick, small gap',
    'Dünn–dick, kleiner Abstand',
    'رفيع–سميك، فجوة صغيرة',
  ),
  'thickThinSmallGap': tr(
    'Thick–thin, small gap',
    'Dick–dünn, kleiner Abstand',
    'سميك–رفيع، فجوة صغيرة',
  ),
  'thinThickMediumGap': tr(
    'Thin–thick, medium gap',
    'Dünn–dick, mittlerer Abstand',
    'رفيع–سميك، فجوة متوسطة',
  ),
  'thickThinMediumGap': tr(
    'Thick–thin, medium gap',
    'Dick–dünn, mittlerer Abstand',
    'سميك–رفيع، فجوة متوسطة',
  ),
  'thinThickLargeGap': tr(
    'Thin–thick, large gap',
    'Dünn–dick, großer Abstand',
    'رفيع–سميك، فجوة كبيرة',
  ),
  'thickThinLargeGap': tr(
    'Thick–thin, large gap',
    'Dick–dünn, großer Abstand',
    'سميك–رفيع، فجوة كبيرة',
  ),
  'triple': tr('Triple', 'Dreifach', 'ثلاثي'),
  'dashSmallGap': tr('Short dashes', 'Kurze Striche', 'شرطات قصيرة'),
  'dotDash': tr('Dash-dot', 'Strichpunkt', 'شرطة ونقطة'),
  'dotDotDash': tr('Dash-dot-dot', 'Strichpunktpunkt', 'شرطة ونقطتان'),
};

Widget _section(String label) => Align(
  alignment: AlignmentDirectional.centerStart,
  child: Text(label, style: const TextStyle(fontWeight: FontWeight.w600)),
);

Widget _fieldPairs(List<Widget> fields) => Column(
  children: [
    for (var i = 0; i < fields.length; i += 2)
      Padding(
        padding: const EdgeInsets.only(bottom: 8),
        child: Row(
          children: [
            Expanded(child: fields[i]),
            const SizedBox(width: 12),
            Expanded(child: fields[i + 1]),
          ],
        ),
      ),
  ],
);

Widget _choice(
  String label,
  String current,
  Map<String, String> choices,
  ValueChanged<String> save,
) => DropdownButtonFormField<String>(
  initialValue: current,
  decoration: InputDecoration(labelText: label),
  isExpanded: true,
  items: [
    for (final choice in choices.entries)
      DropdownMenuItem(
        value: choice.key,
        child: Text(choice.value, overflow: TextOverflow.ellipsis),
      ),
  ],
  onChanged: (_) {},
  onSaved: (value) => save(value ?? current),
);

Widget _color(
  _Label tr,
  String label,
  String? initial,
  ValueChanged<String?> save,
) {
  final hex = RegExp(r'^#?[0-9a-fA-F]{6}$');
  return TextFormField(
    initialValue: initial,
    decoration: InputDecoration(labelText: label, hintText: '#RRGGBB'),
    validator: (input) {
      final value = input?.trim() ?? '';
      return value.isEmpty || value == initial || hex.hasMatch(value)
          ? null
          : tr(
              'Enter a six-digit hex color',
              'Sechsstelligen Hex-Farbwert eingeben',
              'أدخل لونًا سداسيًا من ست خانات',
            );
    },
    onSaved: (input) {
      final value = input?.trim() ?? '';
      save(
        value.isEmpty
            ? null
            : value == initial
            ? initial
            : value.replaceFirst('#', '').toUpperCase(),
      );
    },
  );
}

Future<bool> _showForm(
  BuildContext context,
  _Label tr, {
  required String title,
  String? action,
  required List<Widget> fields,
  String? Function()? validateSaved,
}) async {
  final form = GlobalKey<FormState>();
  return await showDialog<bool>(
        context: context,
        builder: (context) {
          String? error;
          return StatefulBuilder(
            builder: (context, setState) {
              void apply() {
                if (!form.currentState!.validate()) return;
                form.currentState!.save();
                final message = validateSaved?.call();
                if (message != null) {
                  setState(() => error = message);
                  return;
                }
                Navigator.pop(context, true);
              }

              return OfficeDialogDefaultAction(
                onApply: apply,
                child: AlertDialog(
                  title: Text(title),
                  scrollable: true,
                  content: SizedBox(
                    width: 430,
                    child: Form(
                      key: form,
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          for (final field in fields)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: field,
                            ),
                          if (error case final message?)
                            Text(
                              message,
                              style: TextStyle(
                                color: Theme.of(context).colorScheme.error,
                              ),
                            ),
                        ],
                      ),
                    ),
                  ),
                  actions: [
                    TextButton(
                      onPressed: () => Navigator.pop(context),
                      child: Text(tr('Cancel', 'Abbrechen', 'إلغاء')),
                    ),
                    FilledButton(
                      autofocus: true,
                      onPressed: apply,
                      child: Text(action ?? tr('Apply', 'Übernehmen', 'تطبيق')),
                    ),
                  ],
                ),
              );
            },
          );
        },
      ) ??
      false;
}

Widget _number(
  _Label tr,
  String label,
  double? initial,
  ValueChanged<double?> save, {
  required double min,
  required double max,
  bool integer = false,
  bool optional = false,
  String? hint,
}) {
  final initialText = initial == null
      ? ''
      : initial == initial.roundToDouble()
      ? initial.toStringAsFixed(0)
      : initial.toString();
  double? parse(String? text) =>
      double.tryParse((text ?? '').trim().replaceAll(',', '.'));
  return TextFormField(
    initialValue: initialText,
    decoration: InputDecoration(labelText: label, hintText: hint),
    keyboardType: TextInputType.numberWithOptions(decimal: !integer),
    validator: (text) {
      if (optional && (text ?? '').trim().isEmpty) return null;
      if (text == initialText && initial != null && initial.isFinite) {
        return null;
      }
      final value = parse(text);
      if (value != null &&
          value.isFinite &&
          value >= min &&
          value <= max &&
          (!integer || value == value.roundToDouble())) {
        return null;
      }
      return tr(
        'Enter a number from $min to $max',
        'Zahl von $min bis $max eingeben',
        'أدخل رقمًا من $min إلى $max',
      );
    },
    onSaved: (text) => save(text == initialText ? initial : parse(text)),
  );
}

Widget _check(String label, bool initial, ValueChanged<bool> save) =>
    FormField<bool>(
      initialValue: initial,
      onSaved: (value) => save(value!),
      builder: (field) => CheckboxListTile(
        contentPadding: EdgeInsets.zero,
        title: Text(label),
        value: field.value,
        onChanged: field.didChange,
      ),
    );

Widget _alignment(
  _Label tr,
  String label,
  WmlJustification? initial,
  ValueChanged<WmlJustification?> save,
) {
  final choices = {
    WmlJustification.left: tr('Left', 'Links', 'يسار'),
    WmlJustification.center: tr('Center', 'Zentriert', 'وسط'),
    WmlJustification.right: tr('Right', 'Rechts', 'يمين'),
    if (initial == null)
      WmlJustification.justify: tr('Justify', 'Blocksatz', 'ضبط'),
  };
  return DropdownButtonFormField<WmlJustification>(
    initialValue: choices.containsKey(initial) ? initial : null,
    decoration: InputDecoration(labelText: label),
    isExpanded: true,
    hint: Text(
      tr(
        'Keep current alignment',
        'Ausrichtung beibehalten',
        'إبقاء المحاذاة الحالية',
      ),
    ),
    items: [
      for (final choice in choices.entries)
        DropdownMenuItem(value: choice.key, child: Text(choice.value)),
    ],
    onChanged: (_) {},
    onSaved: save,
  );
}

/// Lets the user sketch a table outline, then draw full row and column dividers.
Future<void> showWordDrawTableDialog(
  BuildContext context,
  WordEditorController controller,
) async {
  if (!controller.config.allowsMutation) return;
  final document = controller.document;
  final result = await showDialog<(List<double>, List<double>)>(
    context: context,
    builder: (_) => _DrawTableDialog(_labels(controller)),
  );
  if (result == null ||
      controller.isDisposed ||
      !identical(document, controller.document)) {
    return;
  }
  final (widths, heights) = result;
  final total = widths.fold(0.0, (sum, value) => sum + value);
  final scale = math.min(
    1.0,
    controller.sectionAtCaret.narrowestColumnWidth / total,
  );
  controller.insertTable(
    rows: heights.length,
    columns: widths.length,
    columnWidths: [for (final width in widths) width * scale],
    rowHeights: heights,
    focusFirstCell: true,
  );
}

class _DrawTableDialog extends StatefulWidget {
  const _DrawTableDialog(this.tr);

  final _Label tr;

  @override
  State<_DrawTableDialog> createState() => _DrawTableDialogState();
}

class _DrawTableDialogState extends State<_DrawTableDialog> {
  Rect? _outline;
  final _dividers = <(bool vertical, double position)>[];
  Offset? _start;
  Offset? _end;

  List<double> _sizes(bool vertical) {
    final box = _outline!;
    final edges = [
      vertical ? box.left : box.top,
      for (final (isVertical, value) in _dividers)
        if (vertical == isVertical) value,
      vertical ? box.right : box.bottom,
    ]..sort();
    return [for (var i = 1; i < edges.length; i++) edges[i] - edges[i - 1]];
  }

  void _finish() {
    final start = _start;
    final end = _end;
    _start = _end = null;
    if (start == null || end == null) return;
    final box = _outline;
    if (box == null) {
      final rect = Rect.fromPoints(start, end);
      if (rect.width >= 24 && rect.height >= 24) _outline = rect;
      return;
    }
    final delta = end - start;
    final vertical = delta.dy.abs() > delta.dx.abs();
    final pos = vertical ? (start.dx + end.dx) / 2 : (start.dy + end.dy) / 2;
    final min = vertical ? box.left : box.top;
    final max = vertical ? box.right : box.bottom;
    final along = vertical ? delta.dy.abs() : delta.dx.abs();
    final across = vertical ? delta.dx.abs() : delta.dy.abs();
    final first = vertical ? start.dy : start.dx;
    final last = vertical ? end.dy : end.dx;
    final spanStart = vertical ? box.top : box.left;
    final spanEnd = vertical ? box.bottom : box.right;
    if (along < 12 ||
        along < across * 2 ||
        math.max(first, last) < spanStart ||
        math.min(first, last) > spanEnd ||
        pos < min + 12 ||
        pos > max - 12 ||
        _sizes(vertical).length >= (vertical ? 20 : 50) ||
        _dividers.any(
          (line) => line.$1 == vertical && (line.$2 - pos).abs() < 12,
        )) {
      return;
    }
    _dividers.add((vertical, pos));
  }

  @override
  Widget build(BuildContext context) {
    final tr = widget.tr;
    final colors = Theme.of(context).colorScheme;
    final box = _outline;
    return AlertDialog(
      title: Text(tr('Draw Table', 'Tabelle zeichnen', 'رسم جدول')),
      scrollable: true,
      content: SizedBox(
        width: 480,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              box == null
                  ? tr(
                      'Drag to draw the table outline.',
                      'Ziehen Sie den Tabellenrahmen auf.',
                      'اسحب لرسم إطار الجدول.',
                    )
                  : tr(
                      'Draw horizontal lines for rows and vertical lines for columns.',
                      'Zeichnen Sie waagerechte Linien für Zeilen und senkrechte für Spalten.',
                      'ارسم خطوطًا أفقية للصفوف وخطوطًا عمودية للأعمدة.',
                    ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: 260,
              width: double.infinity,
              child: LayoutBuilder(
                builder: (context, constraints) {
                  Offset clamp(Offset point) => Offset(
                    point.dx.clamp(0, constraints.maxWidth),
                    point.dy.clamp(0, constraints.maxHeight),
                  );
                  return MouseRegion(
                    cursor: SystemMouseCursors.precise,
                    child: GestureDetector(
                      key: const ValueKey('word-table-drawing-surface'),
                      behavior: HitTestBehavior.opaque,
                      dragStartBehavior: DragStartBehavior.down,
                      onPanStart: (details) => setState(() {
                        _start = _end = clamp(details.localPosition);
                      }),
                      onPanUpdate: (details) =>
                          setState(() => _end = clamp(details.localPosition)),
                      onPanEnd: (_) => setState(_finish),
                      onPanCancel: () => setState(() => _start = _end = null),
                      child: CustomPaint(
                        painter: _TableSketch(
                          box,
                          List.of(_dividers),
                          _start,
                          _end,
                          colors,
                        ),
                      ),
                    ),
                  );
                },
              ),
            ),
            if (box != null)
              Text(
                tr(
                  '${_sizes(false).length} rows × ${_sizes(true).length} columns',
                  '${_sizes(false).length} Zeilen × ${_sizes(true).length} Spalten',
                  '${_sizes(false).length} صف × ${_sizes(true).length} عمود',
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: box == null
              ? null
              : () => setState(() {
                  if (_dividers.isEmpty) {
                    _outline = null;
                  } else {
                    _dividers.removeLast();
                  }
                }),
          child: Text(tr('Undo stroke', 'Strich rückgängig', 'تراجع عن الخط')),
        ),
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(tr('Cancel', 'Abbrechen', 'إلغاء')),
        ),
        FilledButton(
          onPressed: box == null
              ? null
              : () => Navigator.pop(context, (_sizes(true), _sizes(false))),
          child: Text(tr('Insert', 'Einfügen', 'إدراج')),
        ),
      ],
    );
  }
}

class _TableSketch extends CustomPainter {
  _TableSketch(this.outline, this.dividers, this.start, this.end, this.colors);

  final Rect? outline;
  final List<(bool, double)> dividers;
  final Offset? start;
  final Offset? end;
  final ColorScheme colors;

  @override
  void paint(Canvas canvas, Size size) {
    final bounds = Offset.zero & size;
    canvas.clipRect(bounds);
    canvas.drawRect(bounds, Paint()..color = colors.surfaceContainerHighest);
    final pen = Paint()
      ..color = colors.onSurface
      ..strokeWidth = 2
      ..style = PaintingStyle.stroke;
    if (outline case final box?) {
      canvas.drawRect(box, pen);
      for (final (vertical, position) in dividers) {
        canvas.drawLine(
          vertical ? Offset(position, box.top) : Offset(box.left, position),
          vertical ? Offset(position, box.bottom) : Offset(box.right, position),
          pen,
        );
      }
    }
    if (start case final a?) {
      final b = end ?? a;
      pen.color = colors.primary;
      if (outline == null) {
        canvas.drawRect(Rect.fromPoints(a, b), pen);
      } else {
        canvas.drawLine(a, b, pen);
      }
    }
  }

  @override
  bool shouldRepaint(_TableSketch oldDelegate) => true;
}
