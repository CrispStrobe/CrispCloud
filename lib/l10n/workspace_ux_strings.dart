import 'package:flutter/widgets.dart';

import '../services/keyboard_shortcut_service.dart';
import 'commander_strings.dart';
import 'command_entry_strings.dart';
import 'shortcut_strings.dart';
import 'path_favorites_strings.dart';
import 'app_localizations.dart';
import 'archive_batch_extraction_strings.dart';
import 'archive_batch_integrity_strings.dart';
import 'archive_creation_strings.dart';
import 'browser_menu_strings.dart';

class WorkspaceUxStrings {
  WorkspaceUxStrings(this.context);
  final BuildContext context;
  String text(String key) {
    final code = Localizations.maybeLocaleOf(context)?.languageCode ?? 'en';
    final index = const [
      'en',
      'de',
      'fr',
      'es',
      'pt',
      'zh',
      'ja',
      'ko',
      'ar',
    ].indexOf(code);
    return _values[key]![index < 0 ? 0 : index];
  }

  String action(ShortcutAction action) {
    final s = ShortcutStrings(context);
    return switch (action) {
      ShortcutAction.newTab => s.description(40),
      ShortcutAction.closeTab => s.description(41),
      ShortcutAction.nextTab => s.description(42),
      ShortcutAction.prevTab => s.description(43),
      ShortcutAction.commandPalette => s.description(44),
      ShortcutAction.commandEntry => CommandEntryStrings(context).text('title'),
      ShortcutAction.insertCommandFilename => CommandEntryStrings(
        context,
      ).text('insertNames'),
      ShortcutAction.insertCommandPath => CommandEntryStrings(
        context,
      ).text('insertPaths'),
      ShortcutAction.connect => context.commanderTr('Connect to Cloud'),
      ShortcutAction.goToFolder => s.description(15),
      ShortcutAction.filter => s.description(16),
      ShortcutAction.selectAll => s.description(19),
      ShortcutAction.restoreSelection => context.commanderTr(
        'Restore Selection',
      ),
      ShortcutAction.delete => s.description(9),
      ShortcutAction.rename => s.description(1),
      ShortcutAction.newFolder => s.description(8),
      ShortcutAction.refresh => s.description(6),
      ShortcutAction.preview => s.description(2),
      ShortcutAction.edit => context.commanderTr('Edit (Built-in)'),
      ShortcutAction.undo => s.description(26),
      ShortcutAction.redo => context.commanderTr('Redo'),
      ShortcutAction.switchPanel => s.description(14),
      ShortcutAction.copy => context.commanderTr('Copy Files to Clipboard'),
      ShortcutAction.cut => context.commanderTr('Cut Files to Clipboard'),
      ShortcutAction.paste => s.extra('pasteOptions'),
      ShortcutAction.toggleTreeView => text('tree'),
      ShortcutAction.cycleLayout => text('cycleView'),
      ShortcutAction.search => s.extra('searchAll'),
      ShortcutAction.findPattern => s.description(21),
      ShortcutAction.copyWithOptions => s.extra('copyOptions'),
      ShortcutAction.moveWithOptions => s.extra('moveOptions'),
      ShortcutAction.copyDirect => context.commanderTr(
        'Copy to Other Panel Now',
      ),
      ShortcutAction.moveDirect => context.commanderTr(
        'Move to Other Panel Now',
      ),
      ShortcutAction.back => text('back'),
      ShortcutAction.forward => text('forward'),
      ShortcutAction.up => s.extra('upArchive'),
      ShortcutAction.reopenClosedTab => text('reopen'),
      ShortcutAction.togglePreview => context.commanderTr('Toggle Preview'),
      ShortcutAction.toggleHidden => s.description(34),
      ShortcutAction.sortByName => s.description(30),
      ShortcutAction.sortByExtension => s.description(31),
      ShortcutAction.sortByDate => s.description(32),
      ShortcutAction.sortBySize => s.description(33),
      ShortcutAction.bookmark => s.description(35),
      ShortcutAction.pathFavorites => PathFavoritesStrings(
        context,
      ).text('title'),
      ShortcutAction.multiRename => s.extra('multiRename'),
      ShortcutAction.terminal => context.commanderTr('Toggle Terminal'),
      ShortcutAction.newTextFile => context.commanderTr('New text file'),
      ShortcutAction.chooseEditor => context.commanderTr('Edit with…'),
      ShortcutAction.copySameFolder => context.commanderTr(
        'Copy in this folder',
      ),
      ShortcutAction.flatView => context.commanderTr('Flat view'),
      ShortcutAction.flatViewSelected => context.commanderTr(
        'Flat view of selected folders',
      ),
      ShortcutAction.openUnderCursor => context.commanderTr(
        'Open folder or archive under cursor',
      ),
      ShortcutAction.directoryHistory => context.commanderTr(
        'Directory history',
      ),
      ShortcutAction.viewBrief => s.description(37),
      ShortcutAction.viewFull => s.description(38),
      ShortcutAction.viewTree => s.description(39),
      ShortcutAction.mirrorToOtherPanel => context.commanderTr(
        'Show this folder in the other panel',
      ),
      ShortcutAction.packFiles => archiveCreationText(
        context,
        'Create archive…',
      ),
      ShortcutAction.unpackFiles => archiveBatchExtractionText(
        context,
        'Extract selected archives',
      ),
      ShortcutAction.testArchives => archiveBatchIntegrityText(
        context,
        'Test selected archives',
      ),
      ShortcutAction.deletePermanently => context.commanderTr(
        'Delete permanently',
      ),
      ShortcutAction.leftSourcePicker => context.commanderTr(
        'Choose left panel location',
      ),
      ShortcutAction.rightSourcePicker => context.commanderTr(
        'Choose right panel location',
      ),
      ShortcutAction.goToRoot => context.commanderTr('Go to storage root'),
      ShortcutAction.goHome => context.commanderTr('Go to home folder'),
      ShortcutAction.openInNewTab => context.commanderTr(
        'Open folder in new tab',
      ),
      ShortcutAction.openInOtherNewTab => context.commanderTr(
        'Open folder in new tab of other panel',
      ),
      ShortcutAction.closeAllTabs => context.commanderTr(
        'Close all unprotected tabs',
      ),
      ShortcutAction.tabList => context.commanderTr('List open tabs'),
      ShortcutAction.activateTab1 ||
      ShortcutAction.activateTab2 ||
      ShortcutAction.activateTab3 ||
      ShortcutAction.activateTab4 ||
      ShortcutAction.activateTab5 ||
      ShortcutAction.activateTab6 ||
      ShortcutAction.activateTab7 ||
      ShortcutAction.activateTab8 ||
      ShortcutAction.activateTab9 => context.commanderTr('Switch to tab {0}', [
        activateTabShortcutActions.indexOf(action) + 1,
      ]),
      ShortcutAction.activateLastTab => context.commanderTr(
        'Switch to last tab',
      ),
      ShortcutAction.deselectAll => context.commanderTr('Deselect all'),
      ShortcutAction.selectSameExtension => context.commanderTr(
        'Select same extension',
      ),
      ShortcutAction.deselectSameExtension => context.commanderTr(
        'Deselect same extension',
      ),
      ShortcutAction.compareDirectories => BrowserMenuStrings(
        context,
      ).text('compareDirectories'),
      ShortcutAction.linkToOtherPanel => context.commanderTr(
        'Create symbolic link in other panel',
      ),
      ShortcutAction.calculateFolderSizes => context.commanderTr(
        'Calculate all folder sizes',
      ),
      ShortcutAction.calculateOccupiedSpace => context.commanderTr(
        'Calculate occupied space',
      ),
      ShortcutAction.openSettings =>
        (AppLocalizations.of(context) ??
                lookupAppLocalizations(const Locale('en')))
            .settings,
      ShortcutAction.insertCommandDirectory => CommandEntryStrings(
        context,
      ).text('insertDirectory'),
    };
  }

  static const _values = <String, List<String>>{
    'customize': [
      'Customize shortcuts',
      'Tastenkürzel anpassen',
      'Personnaliser les raccourcis',
      'Personalizar atajos',
      'Personalizar atalhos',
      '自定义快捷键',
      'ショートカットを変更',
      '단축키 사용자 지정',
      'تخصيص الاختصارات',
    ],
    'search': [
      'Search commands or shortcuts',
      'Befehle oder Tastenkürzel suchen',
      'Rechercher une commande ou un raccourci',
      'Buscar comandos o atajos',
      'Pesquisar comandos ou atalhos',
      '搜索命令或快捷键',
      'コマンドやショートカットを検索',
      '명령 또는 단축키 검색',
      'البحث عن أوامر أو اختصارات',
    ],
    'record': [
      'Press a shortcut',
      'Tastenkombination drücken',
      'Appuyez sur un raccourci',
      'Pulsa un atajo',
      'Prima um atalho',
      '按下快捷键',
      'ショートカットを押してください',
      '단축키를 누르세요',
      'اضغط على اختصار',
    ],
    'recordHint': [
      'Press the new key combination. Escape cancels.',
      'Neue Tastenkombination drücken. Escape bricht ab.',
      'Appuyez sur la nouvelle combinaison. Échap annule.',
      'Pulsa la nueva combinación. Escape cancela.',
      'Prima a nova combinação. Escape cancela.',
      '按下新的组合键。Esc 取消。',
      '新しいキーの組み合わせを押します。Escでキャンセル。',
      '새 키 조합을 누르세요. Escape로 취소합니다.',
      'اضغط مجموعة المفاتيح الجديدة. Escape للإلغاء.',
    ],
    'conflict': [
      'Already assigned to',
      'Bereits zugewiesen an',
      'Déjà attribué à',
      'Ya asignado a',
      'Já atribuído a',
      '已分配给',
      '割り当て済み',
      '이미 할당됨',
      'مُعيّن بالفعل إلى',
    ],
    'reset': [
      'Reset',
      'Zurücksetzen',
      'Réinitialiser',
      'Restablecer',
      'Repor',
      '重置',
      'リセット',
      '초기화',
      'إعادة تعيين',
    ],
    'resetAll': [
      'Reset all shortcuts',
      'Alle Tastenkürzel zurücksetzen',
      'Réinitialiser tous les raccourcis',
      'Restablecer todos los atajos',
      'Repor todos os atalhos',
      '重置所有快捷键',
      'すべてのショートカットをリセット',
      '모든 단축키 초기화',
      'إعادة تعيين جميع الاختصارات',
    ],
    'resetConfirm': [
      'Replace your custom shortcuts with the defaults?',
      'Eigene Tastenkürzel durch die Standardwerte ersetzen?',
      'Remplacer vos raccourcis personnalisés par les valeurs par défaut ?',
      '¿Reemplazar los atajos personalizados por los predeterminados?',
      'Substituir os atalhos personalizados pelos predefinidos?',
      '用默认快捷键替换自定义快捷键？',
      'カスタムショートカットを既定値に戻しますか？',
      '사용자 지정 단축키를 기본값으로 바꿀까요?',
      'استبدال اختصاراتك المخصصة بالافتراضية؟',
    ],
    'back': [
      'Go back',
      'Zurück',
      'Précédent',
      'Atrás',
      'Voltar',
      '后退',
      '戻る',
      '뒤로',
      'رجوع',
    ],
    'forward': [
      'Go forward',
      'Vorwärts',
      'Suivant',
      'Adelante',
      'Avançar',
      '前进',
      '進む',
      '앞으로',
      'تقدم',
    ],
    'reopen': [
      'Reopen closed tab',
      'Geschlossenen Tab wieder öffnen',
      'Rouvrir l’onglet fermé',
      'Reabrir pestaña cerrada',
      'Reabrir separador fechado',
      '重新打开关闭的标签页',
      '閉じたタブを再度開く',
      '닫은 탭 다시 열기',
      'إعادة فتح علامة التبويب المغلقة',
    ],
    'tree': [
      'Toggle folder sidebar',
      'Ordnerseitenleiste umschalten',
      'Afficher/masquer la barre des dossiers',
      'Mostrar/ocultar barra de carpetas',
      'Mostrar/ocultar barra de pastas',
      '切换文件夹侧栏',
      'フォルダーサイドバーの切り替え',
      '폴더 사이드바 전환',
      'تبديل الشريط الجانبي للمجلدات',
    ],
    'cycleView': [
      'Cycle file view',
      'Dateiansicht wechseln',
      'Changer de vue des fichiers',
      'Cambiar vista de archivos',
      'Alternar vista de ficheiros',
      '切换文件视图',
      'ファイル表示を切り替え',
      '파일 보기 전환',
      'تبديل عرض الملفات',
    ],
    'navigation': [
      'Navigation history',
      'Navigationsverlauf',
      'Historique de navigation',
      'Historial de navegación',
      'Histórico de navegação',
      '导航历史',
      'ナビゲーション履歴',
      '탐색 기록',
      'سجل التنقل',
    ],
  };
}
