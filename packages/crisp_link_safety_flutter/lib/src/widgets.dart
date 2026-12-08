import 'package:crisp_link_safety/crisp_link_safety.dart';
import 'package:flutter/material.dart';
import 'controller.dart';
import 'feed.dart';

class _Words {
  const _Words(this.lang);
  final String lang;
  factory _Words.of(BuildContext context, String? override) => _Words(
    override ?? Localizations.maybeLocaleOf(context)?.languageCode ?? 'en',
  );
  String t(String en, String de, String ar) => switch (lang) {
    'de' => de,
    'ar' => ar,
    _ => en,
  };
  String reason(LinkReason r) => switch (r.code) {
    'listedDomain' || 'listedUrl' => t(
      'Listed by ${r.source}.',
      'Auf der Warnliste von ${r.source}.',
      'مدرج في قائمة ${r.source}.',
    ),
    'displayedHostMismatch' => t(
      'The displayed address names a different host.',
      'Die angezeigte Adresse nennt einen anderen Host.',
      'العنوان الظاهر يشير إلى مضيف آخر.',
    ),
    'userInfo' => t(
      'The address contains a username or credentials.',
      'Die Adresse enthält einen Benutzernamen oder Zugangsdaten.',
      'يتضمن العنوان اسم مستخدم أو بيانات دخول.',
    ),
    'numericHost' => t(
      'The destination uses a numeric address.',
      'Das Ziel verwendet eine numerische Adresse.',
      'تستخدم الوجهة عنوانًا رقميًا.',
    ),
    'unicodeHost' => t(
      'Check the spelling of this internationalized domain.',
      'Prüfen Sie die Schreibweise dieser internationalisierten Domain.',
      'تحقق من تهجئة اسم النطاق الدولي.',
    ),
    'unsupportedOrAmbiguousUrl' => t(
      'This address cannot be opened as an unambiguous web link.',
      'Diese Adresse ist kein eindeutiger Weblink.',
      'تعذّر فتح هذا العنوان كرابط ويب واضح.',
    ),
    _ => r.message,
  };
}

abstract final class LinkSafetyGuard {
  /// Checks the selected link locally. A dismissed dialog never authorizes opening.
  static Future<Uri?> approve(
    BuildContext context,
    String href, {
    String? displayedText,
    String? languageCode,
    LinkSafetyController? controller,
  }) async {
    final checks = controller ?? LinkSafetyController.instance;
    if (!checks.ready) await checks.load();
    if (!context.mounted) return null;
    final result = checks.assess(href, displayedText: displayedText);
    final blocked = result.uri == null;
    if (!blocked &&
        (!checks.enabled || result.verdict == LinkVerdict.noKnownIndicators)) {
      return result.uri;
    }
    final w = _Words.of(context, languageCode);
    final title = switch (result.verdict) {
      LinkVerdict.blocked => w.t(
        'Link cannot be opened',
        'Link kann nicht geöffnet werden',
        'يتعذر فتح الرابط',
      ),
      LinkVerdict.knownThreat => w.t(
        'Destination on a threat list',
        'Ziel auf einer Warnliste',
        'الوجهة مدرجة في قائمة تهديدات',
      ),
      _ => w.t('Check this link', 'Link überprüfen', 'تحقق من هذا الرابط'),
    };
    final claimed = result.reasons.any((r) => r.code == 'displayedHostMismatch')
        ? displayedWebHost(displayedText)
        : null;
    final allowed = await showDialog<bool>(
      context: context,
      builder: (dialog) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            if (claimed != null) ...[
              Text(
                w.t(
                  'Displayed address',
                  'Angezeigte Adresse',
                  'العنوان الظاهر',
                ),
              ),
              SelectableText(claimed, textDirection: TextDirection.ltr),
              const SizedBox(height: 8),
            ],
            if (result.uri != null) ...[
              Text(
                w.t(
                  'Actual destination',
                  'Tatsächliches Ziel',
                  'الوجهة الفعلية',
                ),
              ),
              SelectableText(
                result.uri!.host,
                textDirection: TextDirection.ltr,
              ),
              const SizedBox(height: 12),
            ],
            for (final reason in result.reasons)
              Padding(
                padding: const EdgeInsets.only(bottom: 4),
                child: Text(w.reason(reason)),
              ),
          ],
        ),
        actions: [
          TextButton(
            autofocus: true,
            onPressed: () => Navigator.pop(dialog, false),
            child: Text(w.t('Cancel', 'Abbrechen', 'إلغاء')),
          ),
          if (!blocked)
            TextButton(
              onPressed: () => Navigator.pop(dialog, true),
              child: Text(
                w.t('Open anyway', 'Trotzdem öffnen', 'فتح على أي حال'),
              ),
            ),
        ],
      ),
    );
    return allowed == true && context.mounted ? result.uri : null;
  }
}

class LinkSafetyDownloadsPanel extends StatefulWidget {
  const LinkSafetyDownloadsPanel({
    super.key,
    this.languageCode,
    this.controller,
  });
  final String? languageCode;
  final LinkSafetyController? controller;
  @override
  State<LinkSafetyDownloadsPanel> createState() => _DownloadsState();
}

class _DownloadsState extends State<LinkSafetyDownloadsPanel> {
  LinkSafetyController get c =>
      widget.controller ?? LinkSafetyController.instance;
  @override
  void initState() {
    super.initState();
    c.load();
  }

  @override
  void didUpdateWidget(LinkSafetyDownloadsPanel oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.controller != widget.controller) c.load();
  }

  @override
  Widget build(BuildContext context) {
    final w = _Words.of(context, widget.languageCode);
    return ListenableBuilder(
      listenable: c,
      builder: (context, _) => Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          SwitchListTile(
            title: Text(w.t('Link safety', 'Link-Sicherheit', 'أمان الروابط')),
            subtitle: Text(
              w.t(
                'Check links on this device before opening them.',
                'Links vor dem Öffnen auf diesem Gerät prüfen.',
                'افحص الروابط على هذا الجهاز قبل فتحها.',
              ),
            ),
            value: c.enabled,
            onChanged: c.ready && !c.saving ? c.setEnabled : null,
          ),
          if (c.settingsError)
            Text(
              w.t(
                'Could not save or read the setting.',
                'Die Einstellung konnte nicht gespeichert oder gelesen werden.',
                'تعذرت قراءة الإعداد أو حفظه.',
              ),
            ),
          ListTile(
            leading: const Icon(Icons.shield_outlined),
            title: Text(
              w.t(
                'Built-in protection',
                'Integrierter Schutz',
                'الحماية المدمجة',
              ),
            ),
            subtitle: Text(
              c.hasStarter && c.snapshot(ThreatFeed.phishDestroy) == null
                  ? w.t(
                      'Local rules and ${c.starterCount} starter domains.',
                      'Lokale Regeln und ${c.starterCount} mitgelieferte Domains.',
                      'قواعد محلية و${c.starterCount} نطاقًا مدمجًا.',
                    )
                  : w.t(
                      'Local rules for deceptive addresses.',
                      'Lokale Regeln für irreführende Adressen.',
                      'قواعد محلية للعناوين المضللة.',
                    ),
            ),
          ),
          if (!c.ready)
            const LinearProgressIndicator(value: 0)
          else
            for (final feed in ThreatFeed.values.where((f) => f.available))
              _feed(context, w, feed),
        ],
      ),
    );
  }

  Widget _feed(BuildContext context, _Words w, ThreatFeed feed) {
    final snapshot = c.snapshot(feed);
    final installed = c.installed(feed);
    final pending = c.busy(feed);
    final status = <String>[
      feed == ThreatFeed.phishDestroy
          ? w.t(
              'Phishing and scam domains · daily updates',
              'Phishing- und Betrugsdomains · täglich aktualisiert',
              'نطاقات التصيد والاحتيال · تحديث يومي',
            )
          : w.t(
              'Phishing targeting Polish users · checks every 5 minutes',
              'Phishing mit Zielgruppe Polen · Prüfung alle 5 Minuten',
              'تصيد يستهدف المستخدمين في بولندا · تحديث كل ٥ دقائق',
            ),
      if (snapshot != null)
        '${snapshot.data.length} ${w.t("domains", "Domains", "نطاقات")} · ${MaterialLocalizations.of(context).formatShortDate(snapshot.checked.toLocal())} ${MaterialLocalizations.of(context).formatTimeOfDay(TimeOfDay.fromDateTime(snapshot.checked.toLocal()))}',
      if (installed && c.expired(feed))
        w.t(
          'Inactive until refreshed',
          'Bis zur Aktualisierung inaktiv',
          'غير مفعّلة حتى التحديث',
        ),
      if (c.failed(feed))
        w.t(
          'Dataset operation failed. You can retry.',
          'Vorgang fehlgeschlagen. Erneuter Versuch möglich.',
          'تعذرت العملية. يمكنك إعادة المحاولة.',
        ),
    ];
    return Padding(
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 6),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(feed.label, style: Theme.of(context).textTheme.titleSmall),
          Text(status.join('\n')),
          if (pending)
            const LinearProgressIndicator()
          else
            Wrap(
              children: [
                TextButton(
                  onPressed: () => c.update(feed),
                  child: Text(
                    installed
                        ? w.t('Update', 'Aktualisieren', 'تحديث')
                        : w.t('Download', 'Herunterladen', 'تنزيل'),
                  ),
                ),
                if (installed)
                  TextButton(
                    onPressed: () => c.remove(feed),
                    child: Text(w.t('Remove', 'Entfernen', 'إزالة')),
                  ),
              ],
            ),
        ],
      ),
    );
  }
}
