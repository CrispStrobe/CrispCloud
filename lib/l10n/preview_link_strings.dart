import 'package:flutter/widgets.dart';

String previewLinkOpenError(BuildContext context) =>
    switch (Localizations.maybeLocaleOf(context)?.languageCode) {
      'de' => 'Der Weblink konnte nicht geöffnet werden.',
      'fr' => 'Impossible d’ouvrir le lien Web.',
      'es' => 'No se pudo abrir el enlace web.',
      'pt' => 'Não foi possível abrir a ligação Web.',
      'zh' => '无法打开网页链接。',
      'ja' => 'ウェブリンクを開けませんでした。',
      'ko' => '웹 링크를 열 수 없습니다.',
      'ar' => 'تعذر فتح رابط الويب.',
      _ => 'The web link could not be opened.',
    };
