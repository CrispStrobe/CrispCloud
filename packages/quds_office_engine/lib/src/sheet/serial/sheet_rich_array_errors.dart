part of 'sheet_serial.dart';

// SpreadsheetML's scalar fallback for these newer errors is #VALUE!. Excel
// uses the cell's value metadata to retrieve the actual error and spill size.
const _richValueName = 'XLRICHVALUE';
const _richNamespace =
    'http://schemas.microsoft.com/office/spreadsheetml/2017/richdata';
const _richRelationship =
    'http://schemas.microsoft.com/office/2017/06/relationships/';
const _richDataRelationship = '${_richRelationship}rdRichValue';
const _richStructureRelationship = '${_richRelationship}rdRichValueStructure';
const _richDataContentType = 'application/vnd.ms-excel.rdrichvalue+xml';
const _richStructureContentType =
    'application/vnd.ms-excel.rdrichvaluestructure+xml';
const _richExtensionUri = '{3e2802c4-a4d2-4d8b-9148-e3be6c30e623}';

typedef _RichArrayError = ({String code, int columns, int rows});

class _ArrayErrorMetadata {
  _ArrayErrorMetadata(OpcPackage package, RelationshipCollection rels)
    : structuresPart = _formulaPart(
        package,
        rels,
        _richStructureRelationship,
        _richStructureContentType,
      ),
      dataPart = _formulaPart(
        package,
        rels,
        _richDataRelationship,
        _richDataContentType,
      );

  final PackagePart? structuresPart;
  final PackagePart? dataPart;
  late final XmlElement structures =
      _readFormulaPart(structuresPart) ??
      XmlDocument.parse('<rvStructures xmlns="$_richNamespace"/>').root!;
  late final XmlElement data =
      _readFormulaPart(dataPart) ??
      XmlDocument.parse('<rvData xmlns="$_richNamespace"/>').root!;

  Map<int, _RichArrayError> errorsByValueIndex(XmlElement? metadata) {
    final metadataTypes = metadata
        ?.firstChild('metadataTypes')
        ?.childrenNamed('metadataType');
    final type = metadataTypes?.indexWhere(
      (element) => element.getAttribute('name') == _richValueName,
    );
    final valueRecords = metadata
        ?.firstChild('valueMetadata')
        ?.childrenNamed('bk');
    if (type == null ||
        type < 0 ||
        valueRecords == null ||
        dataPart == null ||
        structuresPart == null) {
      return const {};
    }
    final futureRecords = _futureRecords(metadata!);
    final richStructures = structures.childrenNamed('s');
    final richValues = data.childrenNamed('rv');
    final result = <int, _RichArrayError>{};
    for (final (metadataIndex, record) in valueRecords.indexed) {
      for (final link in record.childrenNamed('rc')) {
        if (link.getAttribute('t') != '${type + 1}') continue;
        final futureIndex = int.tryParse(link.getAttribute('v') ?? '');
        final richIndex = futureRecords[futureIndex];
        if (richIndex == null ||
            richIndex < 0 ||
            richIndex >= richValues.length) {
          continue;
        }
        final richValue = richValues[richIndex];
        final structureIndex = int.tryParse(richValue.getAttribute('s') ?? '');
        if (structureIndex == null ||
            structureIndex < 0 ||
            structureIndex >= richStructures.length) {
          continue;
        }
        final structure = richStructures[structureIndex];
        if (structure.getAttribute('t') != '_error') continue;
        final keys = structure.childrenNamed('k');
        final values = richValue.childrenNamed('v');
        final fields = <String?, int?>{
          for (var i = 0; i < math.min(keys.length, values.length); i++)
            keys[i].getAttribute('n'): int.tryParse(values[i].text),
        };
        switch (fields['errorType']) {
          case 8:
            result[metadataIndex + 1] = (
              code: '#SPILL!',
              columns: math.max(0, fields['colOffset'] ?? 0) + 1,
              rows: math.max(0, fields['rwOffset'] ?? 0) + 1,
            );
          case 13:
            result[metadataIndex + 1] = (code: '#CALC!', columns: 1, rows: 1);
        }
      }
    }
    return result;
  }

  static Map<int, int> _futureRecords(XmlElement metadata) => {
    for (final future in metadata.childrenNamed('futureMetadata'))
      if (future.getAttribute('name') == _richValueName)
        for (final (index, record) in future.childrenNamed('bk').indexed)
          for (final ext
              in record.firstChild('extLst')?.childrenNamed('ext') ??
                  <XmlElement>[])
            index: ?int.tryParse(
              ext
                      .firstChild('rvb', namespaceUri: _richNamespace)
                      ?.getAttribute('i') ??
                  '',
            ),
  };

  int _structureIndex(List<String> fields) {
    final records = structures.childrenNamed('s');
    for (final (index, entry) in records.indexed) {
      if (entry.getAttribute('t') != '_error') continue;
      final keys = entry.childrenNamed('k');
      if (keys.length == fields.length &&
          keys.indexed.every(
            (item) =>
                item.$2.getAttribute('n') == fields[item.$1] &&
                item.$2.getAttribute('t') == 'i',
          )) {
        return index;
      }
    }
    final record = _formulaElement(structures, 's', {'t': '_error'});
    for (final field in fields) {
      record.addChild(_formulaElement(structures, 'k', {'n': field, 't': 'i'}));
    }
    structures.addChild(record);
    structures.setAttribute('count', '${records.length + 1}');
    return records.length;
  }

  int _addError(XmlElement metadata, _RichArrayError error) {
    final isSpill = error.code == '#SPILL!';
    final structure = _structureIndex(
      isSpill
          ? ['colOffset', 'errorType', 'rwOffset', 'subType']
          : ['errorType', 'subType'],
    );
    final dataIndex = data.childrenNamed('rv').length;
    final value = _formulaElement(data, 'rv', {'s': '$structure'});
    final values = isSpill
        ? [error.columns - 1, 8, error.rows - 1, 1]
        : [13, 3];
    for (final entry in values) {
      value.addChild(_formulaElement(data, 'v')..addText('$entry'));
    }
    data.addChild(value);
    data.setAttribute('count', '${dataIndex + 1}');

    final type = _metadataType(metadata, _richValueName);
    final future = _metadataBlock(metadata, 'futureMetadata', {
      'cellMetadata',
      'valueMetadata',
      'extLst',
    }, metadataName: _richValueName);
    final futureIndex = future.childrenNamed('bk').length;
    final extension = _formulaElement(metadata, 'ext', {
      'uri': _richExtensionUri,
    });
    extension.addChild(
      XmlElement(localName: 'rvb', prefix: 'xlrd')
        ..setAttribute('xmlns:xlrd', _richNamespace)
        ..setAttribute('i', '$dataIndex'),
    );
    future.addChild(
      _formulaElement(metadata, 'bk')
        ..addChild(_formulaElement(metadata, 'extLst')..addChild(extension)),
    );
    future.setAttribute('count', '${futureIndex + 1}');

    final valueMetadata = _metadataBlock(metadata, 'valueMetadata', {'extLst'});
    valueMetadata.addChild(
      _formulaElement(metadata, 'bk')..addChild(
        _formulaElement(metadata, 'rc', {'t': '$type', 'v': '$futureIndex'}),
      ),
    );
    final index = valueMetadata.childrenNamed('bk').length;
    valueMetadata.setAttribute('count', '$index');
    return index;
  }

  Map<SmlCell, int> write(
    OpcPackage package,
    RelationshipCollection rels,
    Iterable<SmlCell> cells,
  ) {
    final errors = {
      for (final cell in cells)
        if (cell.type == SmlCellType.error &&
            (cell.value == '#SPILL!' || cell.value == '#CALC!'))
          cell: (
            code: cell.value! as String,
            columns: cell.value == '#SPILL!'
                ? cell.blockedSpillSize?.columns ?? 1
                : 1,
            rows: cell.value == '#SPILL!'
                ? cell.blockedSpillSize?.rows ?? 1
                : 1,
          ),
    };
    if (errors.isEmpty) return const {};
    final source = _sheetMetadataPart(package, rels);
    final metadata =
        _readFormulaPart(source) ??
        XmlDocument.parse('<metadata xmlns="${OfficeNamespaces.x}"/>').root!;
    final indexes = {
      for (final entry in errorsByValueIndex(metadata).entries)
        entry.value: entry.key,
    };
    final count = indexes.length;
    final cellsByIndex = {
      for (final entry in errors.entries)
        entry.key: indexes.putIfAbsent(
          entry.value,
          () => _addError(metadata, entry.value),
        ),
    };
    if (indexes.length != count) {
      _writeFormulaPart(
        source,
        metadata,
        package,
        rels,
        'metadata',
        _sheetMetadataRelationship,
        _sheetMetadataContentType,
      );
      _writeFormulaPart(
        dataPart,
        data,
        package,
        rels,
        'richData/rdrichvalue',
        _richDataRelationship,
        _richDataContentType,
      );
      _writeFormulaPart(
        structuresPart,
        structures,
        package,
        rels,
        'richData/rdrichvaluestructure',
        _richStructureRelationship,
        _richStructureContentType,
      );
    }
    return cellsByIndex;
  }
}
