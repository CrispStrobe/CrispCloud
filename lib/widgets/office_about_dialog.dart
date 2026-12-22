import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher.dart';

import '../l10n/app_localizations.dart';
import '../services/office_source_revision.dart';
import 'office_modal.dart';

/// Row labels and texts, in the order of [_texts]' values.
enum _T { intro, edit, import, export, license, source, close }

const _editFormats =
    'Word: .docx, .docm, .dotx, .dotm\n'
    'Excel: .xlsx, .xlsm, .xltx\n'
    'PowerPoint: .pptx';
const _importFormats = '.xls, .xlt, .ods';

const _texts = <String, List<String>>{
  'en': [
    'The office suite built into CrispCloud, for documents, spreadsheets and presentations. Files are opened and edited on this device.',
    'Open, edit and save',
    'Open and save as .xlsx',
    'Export',
    'License',
    'Source code',
    'Close',
  ],
  'de': [
    'Das in CrispCloud eingebaute Office-Paket für Textdokumente, Tabellen und Präsentationen. Dateien werden auf diesem Gerät geöffnet und bearbeitet.',
    'Öffnen, bearbeiten und speichern',
    'Öffnen und als .xlsx speichern',
    'Export',
    'Lizenz',
    'Quellcode',
    'Schließen',
  ],
  'fr': [
    'La suite bureautique intégrée à CrispCloud pour les documents, feuilles de calcul et présentations. Les fichiers sont ouverts et modifiés sur cet appareil.',
    'Ouvrir, modifier et enregistrer',
    'Ouvrir et enregistrer en .xlsx',
    'Exportation',
    'Licence',
    'Code source',
    'Fermer',
  ],
  'es': [
    'La suite ofimática integrada en CrispCloud para documentos, hojas de cálculo y presentaciones. Los archivos se abren y editan en este dispositivo.',
    'Abrir, editar y guardar',
    'Abrir y guardar como .xlsx',
    'Exportar',
    'Licencia',
    'Código fuente',
    'Cerrar',
  ],
  'pt': [
    'O pacote de escritório integrado no CrispCloud para documentos, folhas de cálculo e apresentações. Os ficheiros são abertos e editados neste dispositivo.',
    'Abrir, editar e guardar',
    'Abrir e guardar como .xlsx',
    'Exportar',
    'Licença',
    'Código-fonte',
    'Fechar',
  ],
  'zh': [
    'CrispCloud 内置的办公套件，用于处理文档、电子表格和演示文稿。文件在此设备上打开和编辑。',
    '打开、编辑和保存',
    '打开并另存为 .xlsx',
    '导出',
    '许可证',
    '源代码',
    '关闭',
  ],
  'ja': [
    'CrispCloud に内蔵された、文書・表計算・プレゼンテーション用のオフィススイートです。ファイルはこのデバイス上で開いて編集されます。',
    '開く・編集・保存',
    '開いて .xlsx として保存',
    'エクスポート',
    'ライセンス',
    'ソースコード',
    '閉じる',
  ],
  'ko': [
    'CrispCloud에 내장된 문서, 스프레드시트, 프레젠테이션용 오피스 제품군입니다. 파일은 이 기기에서 열리고 편집됩니다.',
    '열기, 편집 및 저장',
    '열어서 .xlsx로 저장',
    '내보내기',
    '라이선스',
    '소스 코드',
    '닫기',
  ],
  'ar': [
    'حزمة المكتب المدمجة في CrispCloud للمستندات وجداول البيانات والعروض التقديمية. تُفتح الملفات وتُحرَّر على هذا الجهاز.',
    'فتح وتحرير وحفظ',
    'فتح وحفظ بصيغة ‎.xlsx',
    'تصدير',
    'الترخيص',
    'الشفرة المصدرية',
    'إغلاق',
  ],
};

/// What CrispOffice is, which formats it handles and which version is built in.
Future<void> showOfficeAboutDialog(BuildContext context) {
  final texts =
      _texts[Localizations.localeOf(context).languageCode] ?? _texts['en']!;
  String t(_T key) => texts[key.index];
  const version = String.fromEnvironment('APP_VERSION');
  final brand = AppLocalizations.of(context)!.officeBrand;
  return showOfficeModal<void>(
    context: context,
    builder: (context) {
      final theme = Theme.of(context);
      Widget row(String label, String value) => Padding(
        padding: const EdgeInsets.only(top: 12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(label, style: theme.textTheme.labelLarge),
            const SizedBox(height: 2),
            Text(value, textDirection: TextDirection.ltr),
          ],
        ),
      );
      return AlertDialog(
        key: const ValueKey('office-about'),
        scrollable: true,
        title: Text(brand),
        content: SizedBox(
          width: 420,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              SelectableText(
                '${version.isEmpty ? '' : 'CrispCloud $version · '}'
                '$brand ${officeSourceRevision.substring(0, 8)}',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Text(t(_T.intro)),
              row(t(_T.edit), _editFormats),
              row(t(_T.import), _importFormats),
              row(t(_T.export), 'PDF, .odt, .ods, .odp'),
              row(t(_T.license), 'MIT'),
            ],
          ),
        ),
        actions: [
          TextButton.icon(
            onPressed: () => launchUrl(
              Uri.parse(officeSourceUrl),
              mode: LaunchMode.externalApplication,
            ),
            icon: const Icon(Icons.code, size: 18),
            label: Text(t(_T.source)),
          ),
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(context),
            child: Text(t(_T.close)),
          ),
        ],
      );
    },
  );
}
