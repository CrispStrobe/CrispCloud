import 'package:flutter/widgets.dart';

enum SyncRecoveryMessage {
  compare,
  conflicts,
  syncFailures,
  offlineFailures,
  accountChanged,
  bindFailed;

  String text(BuildContext context) =>
      forLanguage(Localizations.maybeLocaleOf(context)?.languageCode ?? 'en');

  @visibleForTesting
  String forLanguage(String language) =>
      (_translations[language] ?? _translations['en']!)[index];
}

const _translations = <String, List<String>>{
  'en': [
    'Compare and Review',
    'Compare the affected pair again and choose which version to keep.',
    'Check the listed paths and compare the affected pair again.',
    'Reconnect the saved account and check the listed paths before replaying.',
    'The connected account changed during review. Open the binding review again.',
    'Could not bind the pair. Check the connection and try again.',
  ],
  'de': [
    'Vergleichen und prüfen',
    'Vergleichen Sie das betroffene Paar erneut und wählen Sie die Version aus, die Sie behalten möchten.',
    'Prüfen Sie die aufgeführten Pfade und vergleichen Sie das betroffene Paar erneut.',
    'Verbinden Sie das gespeicherte Konto erneut und prüfen Sie die aufgeführten Pfade, bevor Sie die Vorgänge wiederholen.',
    'Das verbundene Konto wurde während der Prüfung gewechselt. Öffnen Sie die Kontozuordnung erneut.',
    'Das Paar konnte nicht zugeordnet werden. Prüfen Sie die Verbindung und versuchen Sie es erneut.',
  ],
  'fr': [
    'Comparer et vérifier',
    'Comparez à nouveau la paire concernée et choisissez la version à conserver.',
    'Vérifiez les chemins indiqués et comparez à nouveau la paire concernée.',
    'Reconnectez le compte enregistré et vérifiez les chemins indiqués avant de relancer les opérations.',
    'Le compte connecté a changé pendant la vérification. Rouvrez la fenêtre d’association.',
    'Impossible d’associer la paire. Vérifiez la connexion et réessayez.',
  ],
  'es': [
    'Comparar y revisar',
    'Vuelve a comparar el par afectado y elige qué versión conservar.',
    'Comprueba las rutas indicadas y vuelve a comparar el par afectado.',
    'Vuelve a conectar la cuenta guardada y comprueba las rutas indicadas antes de repetir las operaciones.',
    'La cuenta conectada cambió durante la revisión. Abre de nuevo la revisión de la vinculación.',
    'No se pudo vincular el par. Comprueba la conexión e inténtalo de nuevo.',
  ],
  'pt': [
    'Comparar e rever',
    'Compare novamente o par afetado e escolha a versão que pretende manter.',
    'Verifique os caminhos indicados e compare novamente o par afetado.',
    'Volte a ligar a conta guardada e verifique os caminhos indicados antes de repetir as operações.',
    'A conta ligada mudou durante a revisão. Abra novamente a revisão da associação.',
    'Não foi possível associar o par. Verifique a ligação e tente novamente.',
  ],
  'zh': [
    '比较并检查',
    '重新比较受影响的同步对，并选择要保留的版本。',
    '检查列出的路径，然后重新比较受影响的同步对。',
    '重新连接已保存的账户并检查列出的路径，然后重放操作。',
    '检查期间连接的账户发生了变化。请重新打开绑定检查。',
    '无法绑定同步对。请检查连接后重试。',
  ],
  'ja': [
    '比較して確認',
    '該当する同期ペアを再比較し、保持するバージョンを選択してください。',
    '表示されたパスを確認し、該当する同期ペアを再比較してください。',
    '保存済みのアカウントに再接続し、表示されたパスを確認してから操作を再実行してください。',
    '確認中に接続先アカウントが変更されました。関連付けの確認画面を開き直してください。',
    '同期ペアを関連付けられませんでした。接続を確認して、もう一度お試しください。',
  ],
  'ko': [
    '비교 및 검토',
    '해당 동기화 쌍을 다시 비교하고 유지할 버전을 선택하세요.',
    '표시된 경로를 확인하고 해당 동기화 쌍을 다시 비교하세요.',
    '저장된 계정에 다시 연결하고 표시된 경로를 확인한 후 작업을 다시 실행하세요.',
    '검토 중에 연결된 계정이 변경되었습니다. 연결 검토 화면을 다시 여세요.',
    '동기화 쌍을 연결할 수 없습니다. 연결 상태를 확인한 후 다시 시도하세요.',
  ],
  'ar': [
    'مقارنة ومراجعة',
    'قارن الزوج المتأثر مجددًا واختر النسخة التي تريد الاحتفاظ بها.',
    'تحقق من المسارات المعروضة وقارن الزوج المتأثر مجددًا.',
    'أعد الاتصال بالحساب المحفوظ وتحقق من المسارات المعروضة قبل إعادة تنفيذ العمليات.',
    'تغيّر الحساب المتصل أثناء المراجعة. افتح مراجعة الربط مجددًا.',
    'تعذّر ربط الزوج. تحقق من الاتصال وحاول مجددًا.',
  ],
};
