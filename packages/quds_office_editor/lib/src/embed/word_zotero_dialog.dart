import 'dart:convert';
import 'dart:math';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:quds_office_engine/quds_office_engine.dart';
import 'package:url_launcher/url_launcher.dart';

import 'word_zotero_strings.dart';
import 'office_controller.dart';
import 'word_zotero_archive.dart';
import 'word_zotero_host.dart' if (dart.library.io) 'word_zotero_host_io.dart';
import 'word_zotero_transfer.dart';
import 'word_zotero_children.dart';
import 'word_zotero_composer.dart';
import 'word_zotero_document_sources.dart';
import 'word_zotero_format.dart';
import 'word_zotero_field_context.dart';
import 'word_zotero_import.dart';
import 'word_zotero_library.dart';
import 'word_zotero_snapshot.dart';
import 'word_zotero_sources.dart';
import 'word_zotero_tags.dart';

/// Connection preferences belong to the host session, never to a document.
class ZoteroSession {
  /// Hosts may provide an alternate, verified library picker.
  Future<PortableZoteroLibrary?> Function()? pickPortableLibrary;
  final _onlineBackoff = ZoteroBackoffState();
  String? apiKey;
  bool rememberKey = false;
  bool useLocal = false;
  ZoteroLibrary? library;
  String style = 'apa';
  String? _locale;

  /// The language of citations. It begins as that of the user interface.
  String get locale => _locale ?? 'en-US';
  set locale(String value) => _locale = value;
}

class _ZoteroSelectionExport {
  const _ZoteroSelectionExport.stored() : format = null;
  const _ZoteroSelectionExport.connected(ZoteroExportFormat value)
    : format = value;

  final ZoteroExportFormat? format;
}

/// The workspace page to show when opening Zotero references.
enum WordZoteroTab { library, document, importCslJson }

/// Shared Quds citation workspace. The host supplies its own network transport
/// and may opt into its existing credential store. [localTransport] explicitly
/// enables desktop access and must connect directly to localhost without a
/// remote proxy. It is never used as a fallback for the web transport.
/// Without a transport, local
/// CSL import, field editing, and embedded-source export remain available.
/// An existing field at the caret opens [WordZoteroTab.document] by default.
/// Hosts can set [initialTab] explicitly, or pass [initialCommand] to open the
/// Document page and immediately start an explicitly requested desktop action.
/// With [closeAfterCommand], a compact progress dialog returns to the editor
/// after success, cancellation or an unchanged result. Errors remain visible.
/// The ordinary references workspace stays open unless the user closes it or
/// chooses a reference to reveal in the document.
/// [isCurrent] lets a host invalidate the open workspace after navigation away
/// from its document. It must remain true while this workspace's own dialogs
/// are open. A host may capture a navigation generation to keep an operation
/// invalid even if the user returns before a pending response arrives.
Future<void> showWordZoteroDialog(
  BuildContext context, {
  required WordEditorController controller,
  ZoteroTransport? transport,
  ZoteroTransport? localTransport,
  ZoteroSession? session,
  bool Function()? isCurrent,
  Future<void> Function(String? apiKey)? persistApiKey,
  WordZoteroTab? initialTab,
  ZoteroCitingCommand? initialCommand,
  bool closeAfterCommand = false,
}) async {
  if (closeAfterCommand && initialCommand == null) {
    throw ArgumentError('A direct Zotero command is required.');
  }
  if (!(isCurrent?.call() ?? true)) return;
  if (_hasZoteroComposition(controller)) {
    ScaffoldMessenger.maybeOf(context)?.showSnackBar(
      SnackBar(
        content: Text(
          zoteroText(
            context,
            'Finish the current text composition before using Zotero.',
          ),
        ),
      ),
    );
    return;
  }
  controller.commitPendingEdits();
  final document = controller.document;
  final zotero = session ?? ZoteroSession();
  zotero._locale ??= switch (Localizations.maybeLocaleOf(
    context,
  )?.languageCode) {
    'de' => 'de-DE',
    'ar' => 'ar',
    _ => null,
  };
  final destination = await showDialog<WmlZoteroField>(
    context: context,
    builder: (_) => _WordZoteroDialog(
      controller: controller,
      transport: transport,
      localTransport: localTransport,
      session: zotero,
      isCurrent: isCurrent,
      persistApiKey: persistApiKey,
      initialTab: initialTab,
      initialCommand: initialCommand,
      closeAfterCommand: closeAfterCommand,
    ),
  );
  if (!context.mounted ||
      controller.isDisposed ||
      !(isCurrent?.call() ?? true) ||
      !identical(document, controller.document) ||
      ModalRoute.of(context)?.isCurrent == false) {
    return;
  }
  if (destination != null) {
    controller.revealZoteroField(destination);
  } else if (closeAfterCommand && !_hasZoteroComposition(controller)) {
    controller.requestEditingFocus();
  }
}

bool _hasZoteroComposition(WordEditorController controller) {
  final body = controller.input.composing;
  final note = controller.noteEditingTarget?.composing;
  return (body.isValid && !body.isCollapsed) ||
      (note != null && note.isValid && !note.isCollapsed);
}

Object _editTarget(WordEditorController controller) => (
  document: controller.document,
  revision: controller.contentRevision,
  composing: controller.input.composing,
  caret: controller.caret,
  paragraph: controller.caret.paragraphIndex,
  offset: controller.caret.logicalIndex,
  anchorParagraph: controller.caret.selectionAnchorParagraph,
  anchorOffset: controller.caret.selectionAnchor,
  note: controller.noteEditingTarget,
  headerFooter: controller.isEditingHeaderFooter,
  footer: controller.isEditingFooter,
  headerFooterVariant: controller.editingHeaderFooterVariant,
  section: controller.isEditingHeaderFooter
      ? controller.editingSectionIndex
      : null,
  comment: controller.isEditingComment ? controller.selectedComment : null,
  frame: controller.selectedFrame,
  editingFrame: controller.editingFrame,
  table: controller.selectedTable,
  tableBand: controller.selectedTableBand,
  visual: controller.selectedVisual,
  equation: controller.selectedEquation,
);

class _WordZoteroDialog extends StatefulWidget {
  const _WordZoteroDialog({
    required this.controller,
    this.transport,
    this.localTransport,
    required this.session,
    this.isCurrent,
    this.persistApiKey,
    required this.initialTab,
    this.initialCommand,
    required this.closeAfterCommand,
  });
  final WordEditorController controller;
  final ZoteroTransport? transport;
  final ZoteroTransport? localTransport;
  final ZoteroSession session;
  final bool Function()? isCurrent;
  final Future<void> Function(String? apiKey)? persistApiKey;
  final WordZoteroTab? initialTab;
  final ZoteroCitingCommand? initialCommand;
  final bool closeAfterCommand;
  @override
  State<_WordZoteroDialog> createState() => _WordZoteroDialogState();
}

class _WordZoteroDialogState extends State<_WordZoteroDialog> {
  late final WordZoteroTab _initialTab;
  List<WmlZoteroField>? _initialFields;
  late final TextEditingController _key;
  late final TextEditingController _style;
  late final TextEditingController _locale;
  final _search = TextEditingController();
  final _tag = TextEditingController();
  final _libraryId = TextEditingController();
  final _import = TextEditingController();
  final _importSearch = TextEditingController();
  final _importResultsScroll = ScrollController();
  String _submittedSearch = '';
  List<String> _tags = const [];
  String? _tagError;
  var _searchMode = ZoteroSearchMode.titleCreatorYear;
  var _itemSort = ZoteroItemSort.dateModified;
  var _sortDirection = ZoteroSortDirection.descending;
  String? _itemType;
  var _searchOptionsExpanded = false;
  late Object _target;
  ZoteroClient? _client;
  ZoteroKeyInfo? _identity;
  final _groups = <ZoteroGroup>[];
  final _collections = <ZoteroCollection>[];
  final _savedSearches = <ZoteroSavedSearch>[];
  ZoteroPage<ZoteroItem>? _page;
  String? _collectionKey;
  String? _savedSearchKey;
  var _savedSearchMode = false;
  var _catalogGeneration = 0;
  int? _moreGroups;
  int? _moreCollections;
  int? _moreSavedSearches;
  var _publicGroup = true;
  var _busy = false;
  var _reviewing = false;
  ZoteroCitingCancellation? _citingCancellation;
  WordZoteroTransaction? _citingTransaction;
  String? _error;
  String? _notice;
  final _selected = <String, ZoteroCitationItem>{};
  final _imported = <ZoteroImportedReference>[];
  WordEditorController get _controller => widget.controller;
  ZoteroSession get _session => widget.session;
  bool get _useLocal => _session.useLocal;
  bool get _canEdit =>
      !_controller.isDisposed &&
      (widget.isCurrent?.call() ?? true) &&
      _controller.config.allowsMutation &&
      !_controller.document.trackRevisions;
  List<ZoteroCitationItem> get _documentItems => [
    for (final field in _controller.zoteroFields) ...?field.citation?.items,
  ];

  @override
  void initState() {
    super.initState();
    _target = _editTarget(_controller);
    // Share the opening scan with the initial Document page. This keeps a
    // 1000-citation document to one parse even when choosing the page from the
    // current caret. Later builds always obtain fresh, short-lived handles.
    final fields = _initialFields = _controller.zoteroFields;
    _initialTab = widget.initialCommand != null
        ? WordZoteroTab.document
        : widget.initialTab ??
              (_controller.findZoteroFieldAtCaret(fields: fields) == null
                  ? WordZoteroTab.library
                  : WordZoteroTab.document);
    _key = TextEditingController(text: _session.apiKey ?? '');
    _style = TextEditingController(text: _session.style);
    _locale = TextEditingController(text: _session.locale);
    if (_session.useLocal && widget.localTransport == null) {
      _session.useLocal = false;
      _session.library = null;
    }
    if (_useLocal) {
      // Reconnect explicitly so a previous session never supplies an unpinned
      // local database to document refresh or bibliography requests.
      _session.library = null;
    } else if (widget.transport != null) {
      _client = ZoteroClient(
        transport: widget.transport!,
        apiKey: _session.apiKey,
        backoffState: _session._onlineBackoff,
      );
    }
    final command = widget.initialCommand;
    if (command != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _citeWithDesktop(command);
      });
    }
  }

  @override
  void dispose() {
    _citingCancellation?.cancel();
    final transaction = _citingTransaction;
    if (transaction != null) {
      // Clear synchronously, but repaint the surviving editor only after
      // Flutter has finished unmounting this route and its listener widgets.
      transaction.clearFieldContext(notify: false);
      final controller = _controller;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!controller.isDisposed) controller.refreshView();
      });
    }
    for (final controller in [
      _key,
      _style,
      _locale,
      _search,
      _tag,
      _libraryId,
      _import,
      _importSearch,
    ]) {
      controller.dispose();
    }
    _importResultsScroll.dispose();
    super.dispose();
  }

  Future<void> _run(
    Future<void> Function() action, {
    bool closeOnSuccess = false,
  }) async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _error = null;
      _notice = null;
    });
    var returnToDocument = false;
    try {
      await action();
      returnToDocument = closeOnSuccess;
    } catch (error) {
      if (closeOnSuccess &&
          error is ZoteroCitingException &&
          error.kind == ZoteroCitingErrorKind.cancelled &&
          !error.desktopMayNeedRestart) {
        returnToDocument = true;
      }
      if (mounted) {
        setState(() {
          _error = switch (error) {
            ZoteroCitingException e =>
              e.desktopMayNeedRestart
                  ? '${zt(e.message)} ${zt('Finish or cancel the open Zotero dialog. If Zotero remains busy, restart Zotero before trying again.')}'
                  : zt(e.message),
            ZoteroApiException e => zt(e.message),
            FormatException e => zt(e.message),
            UnsupportedError e => zt(
              e.message ?? zt('This field cannot be changed safely.'),
            ),
            StateError e => zt(e.message),
            ArgumentError _ => zt(
              'Check the library ID, search text, selected sources, style, and locale.',
            ),
            _ => zt(
              'The operation could not finish. Existing document content was kept.',
            ),
          };
        });
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (mounted &&
        returnToDocument &&
        ModalRoute.of(context)?.isCurrent == true) {
      Navigator.of(context).pop();
    }
  }

  void _checkTarget() {
    if (!mounted || !_canEdit || _target != _editTarget(_controller)) {
      throw StateError(
        'The document or insertion point changed. Close Zotero and reopen it to continue.',
      );
    }
  }

  void _write(VoidCallback action) {
    _checkTarget();
    action();
    _target = _editTarget(_controller);
    setState(() => _notice = zt('Document updated. You can undo this change.'));
  }

  Future<void> _unlinkAll() => _run(() async {
    _checkTarget();
    final fields = _controller.zoteroFields;
    if (fields.isEmpty) return;
    final citations = fields
        .where((field) => field.kind == ZoteroFieldKind.citation)
        .length;
    final bibliographies = fields.length - citations;
    final damaged = fields.where((field) => !field.isValid).length;
    final confirmed = await _showReview<bool>(
      (dialogContext) => AlertDialog(
        title: Text(zt('Unlink all Zotero citations?')),
        scrollable: true,
        content: SizedBox(
          width: 480,
          child: Text(
            [
              zt(
                'Convert {} citation field(s) and {} bibliography field(s) throughout this document to ordinary text.',
                [citations, bibliographies],
              ),
              if (damaged > 0)
                zt(
                  '{} field(s) have damaged reference data. Their displayed text will be kept when the field can be converted safely.',
                  [damaged],
                ),
              zt(
                'The visible text, formatting and notes will stay in place. Zotero will no longer be able to update these references. Save a linked copy first if you will need citation updates later.',
              ),
              zt(
                'You can undo the complete conversion while this document remains open. If any field cannot be converted safely, the whole document will be kept unchanged.',
              ),
            ].join('\n\n'),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(zt('Cancel')),
          ),
          FilledButton(
            key: const ValueKey('zotero-confirm-unlink-all'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(zt('Unlink all')),
          ),
        ],
      ),
    );
    if (!mounted || confirmed != true) return;
    var count = 0;
    _write(() => count = _controller.unlinkZoteroFields());
    setState(
      () => _notice = zt(
        '{} Zotero field(s) converted to ordinary text. You can undo the complete conversion.',
        [count],
      ),
    );
  });

  Future<void> _unlinkField(WmlZoteroField field) => _run(() async {
    _checkTarget();
    if (!field.isValid) {
      final confirmed = await _showReview<bool>(
        (dialogContext) => AlertDialog(
          title: Text(zt('Convert damaged reference to text?')),
          scrollable: true,
          content: Text(
            zt(
              'The stored reference metadata is damaged. Converting this reference keeps its visible text and formatting, but Zotero will no longer update it. You can undo this change while the document remains open.',
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(dialogContext, false),
              child: Text(zt('Cancel')),
            ),
            FilledButton(
              key: const ValueKey('zotero-confirm-unlink-damaged'),
              onPressed: () => Navigator.pop(dialogContext, true),
              child: Text(zt('Convert to text')),
            ),
          ],
        ),
      );
      if (!mounted || confirmed != true) return;
    }
    _write(() => _controller.unlinkZoteroField(field));
  });

  void _clearLibrary() {
    _catalogGeneration++;
    _identity = null;
    _session.library = null;
    _groups.clear();
    _collections.clear();
    _savedSearches.clear();
    _collectionKey = null;
    _savedSearchKey = null;
    _savedSearchMode = false;
    _moreGroups = null;
    _moreCollections = null;
    _moreSavedSearches = null;
    _page = null;
    _selected.clear();
  }

  void _switchSource(bool local) {
    if (_busy || (local && widget.localTransport == null)) return;
    setState(() {
      _session.useLocal = local;
      _clearLibrary();
      _client = !local && widget.transport != null
          ? ZoteroClient(
              transport: widget.transport!,
              apiKey: _session.apiKey,
              backoffState: _session._onlineBackoff,
            )
          : null;
      _error = null;
      _notice = null;
    });
  }

  Future<void> _connectLocal() => _run(() async {
    final transport = widget.localTransport;
    if (transport == null) {
      throw StateError('Desktop Zotero is unavailable in this host.');
    }
    final client = ZoteroClient.local(transport: transport);
    await client.probeLocal();
    final groups = await client.groups(0);
    if (!mounted) return;
    _clearLibrary();
    _client = client;
    _session.library = ZoteroLibrary.localUser();
    _groups.addAll(groups.items);
    _moreGroups = groups.nextStart;
    await _loadLibrary();
    if (mounted) {
      setState(
        () => _notice = zt(
          'Connected to Zotero desktop. Local library access is read-only; no API key is used.',
        ),
      );
    }
  });

  void _disconnectLocal() {
    setState(() {
      _clearLibrary();
      _client = null;
      _error = null;
      _notice = zt(
        'Desktop Zotero disconnected. Citations stay in the document.',
      );
    });
  }

  Future<void> _connect() => _run(() async {
    final transport = widget.transport;
    if (transport == null) {
      throw StateError(
        'This host has no Zotero network transport. Use CSL JSON import.',
      );
    }
    final client = ZoteroClient(
      transport: transport,
      apiKey: _key.text,
      backoffState: _session._onlineBackoff,
    );
    final identity = await client.verifyKey();
    if (!mounted) return;
    if (widget.persistApiKey != null) {
      await widget.persistApiKey!(
        _session.rememberKey ? _key.text.trim() : null,
      );
      if (!mounted) return;
    }
    _identity = identity;
    _client = client;
    _session.apiKey = _key.text.trim();
    _session.library = identity.canReadPersonalLibrary
        ? ZoteroLibrary.user(identity.userId)
        : null;
    _groups.clear();
    _collections.clear();
    _collectionKey = null;
    _page = null;
    final groups = await client.groups(identity.userId);
    if (!mounted) return;
    _groups.addAll(groups.items);
    _moreGroups = groups.nextStart;
    _session.library ??= _groups.isEmpty ? null : _groups.first.library;
    if (_session.library != null) await _loadLibrary();
    if (mounted) {
      setState(
        () => _notice = zt('Connected as {}. Library access is read-only.', [
          identity.username,
        ]),
      );
    }
  });

  Future<void> _loadLibrary() async {
    final library = _session.library;
    final client = _client;
    if (library == null || client == null) return;
    final generation = ++_catalogGeneration;
    _collectionKey = null;
    _savedSearchKey = null;
    _savedSearchMode = false;
    _collections.clear();
    _savedSearches.clear();
    _moreCollections = null;
    _moreSavedSearches = null;
    _page = null;
    final collections = await client.collections(library, limit: 100);
    if (!_catalogIsCurrent(client, library, generation)) return;
    _mergeCollections(collections.items);
    _moreCollections = collections.nextStart;
    await _loadItems();
  }

  void _mergeCollections(Iterable<ZoteroCollection> incoming) {
    // Collections can move between pages while the library changes. Replace
    // their metadata by key, retaining the original order and selection.
    final byKey = <String, ZoteroCollection>{
      for (final collection in _collections) collection.key: collection,
      for (final collection in incoming) collection.key: collection,
    };
    _collections
      ..clear()
      ..addAll(byKey.values);
  }

  Future<void> _loadMoreCollections() async {
    final library = _session.library;
    final client = _client;
    final start = _moreCollections;
    if (library == null || client == null || start == null) return;
    final generation = ++_catalogGeneration;
    final page = await client.collections(library, start: start, limit: 100);
    if (!_catalogIsCurrent(client, library, generation) || _savedSearchMode) {
      return;
    }
    setState(() {
      _mergeCollections(page.items);
      _moreCollections = page.nextStart;
    });
  }

  Future<void> _loadItems({
    int start = 0,
    bool useSubmittedQuery = false,
  }) async {
    final library = _session.library;
    final client = _client;
    if (library == null || client == null) return;
    final generation = ++_catalogGeneration;
    _page = null;
    final searchKey = _savedSearchKey;
    if (_savedSearchMode && searchKey == null) return;
    // Editing the search box does not change the query behind an existing
    // page. Both forward and backward paging use the last submitted text.
    if (!useSubmittedQuery) _submittedSearch = _search.text;
    final page = _savedSearchMode
        ? await client.savedSearchItems(
            library,
            searchKey!,
            query: _submittedSearch,
            start: start,
            searchMode: _searchMode,
            sort: _itemSort,
            direction: _sortDirection,
            itemType: _itemType,
            tags: _tags,
          )
        : await client.items(
            library,
            collectionKey: _collectionKey,
            query: _submittedSearch,
            start: start,
            searchMode: _searchMode,
            sort: _itemSort,
            direction: _sortDirection,
            itemType: _itemType,
            tags: _tags,
          );
    if (_catalogIsCurrent(client, library, generation)) {
      setState(() => _page = page);
    }
  }

  Future<void> _addTag() => _applyTag(_tag.text, clearDraft: true);

  Future<void> _applyTag(
    String value, {
    required bool clearDraft,
    bool requireExact = false,
  }) async {
    if (_busy || (_savedSearchMode && _savedSearchKey == null)) return;
    try {
      final tag = normalizeZoteroTags([value]).single;
      if (requireExact && tag != value) {
        throw const FormatException(
          'Tags with surrounding spaces cannot be filtered exactly here.',
        );
      }
      if (_tags.contains(tag)) {
        setState(() {
          if (clearDraft) _tag.clear();
          _tagError = null;
        });
        return;
      }
      final tags = normalizeZoteroTags([..._tags, tag]);
      setState(() {
        _tags = tags;
        if (clearDraft) _tag.clear();
        _tagError = null;
      });
    } on FormatException catch (error) {
      setState(() => _tagError = zt(error.message));
      return;
    }
    // Tag actions filter the current search. Draft text in either input is
    // never silently submitted by paging, removing a tag or clearing filters.
    await _run(() => _loadItems(useSubmittedQuery: true));
  }

  Future<void> _showItemDetails(ZoteroItem item) async {
    if (_busy) return;
    final client = _client;
    final library = _session.library;
    final generation = _catalogGeneration;
    if (client == null || library == null) return;
    final tag = await showDialog<String>(
      context: context,
      builder: (_) => ZoteroItemDetailsDialog(
        item: item,
        activeTags: _tags,
        childrenUnavailableReason: client.isLocal && item.localServerId == null
            ? zt(
                'Use Zotero 10 or later and reconnect to inspect notes and attachments.',
              )
            : null,
        onBrowseChildren: client.isLocal && item.localServerId == null
            ? null
            : () async {
                if (!_catalogIsCurrent(client, library, generation)) return;
                await showDialog<void>(
                  context: context,
                  builder: (_) => ZoteroItemChildrenDialog(
                    client: client,
                    parent: item,
                    isCurrent: () =>
                        _catalogIsCurrent(client, library, generation),
                  ),
                );
              },
      ),
    );
    if (tag == null || !_catalogIsCurrent(client, library, generation)) return;
    await _applyTag(tag, clearDraft: false, requireExact: true);
  }

  Future<void> _browseTags() async {
    if (_busy || (_savedSearchMode && _savedSearchKey == null)) return;
    final client = _client;
    final library = _session.library;
    final generation = _catalogGeneration;
    if (client == null || library == null) return;
    final collectionKey = _savedSearchMode ? null : _collectionKey;
    final collectionNames = _collections
        .where((collection) => collection.key == collectionKey)
        .map((collection) => collection.name);
    final tags = await showDialog<List<String>>(
      context: context,
      builder: (_) => ZoteroTagBrowserDialog(
        client: client,
        library: library,
        collectionKey: collectionKey,
        activeTags: _tags,
        scopeLabel: collectionKey != null
            ? zt('Collection tags: {}', [
                collectionNames.firstOrNull ?? collectionKey,
              ])
            : _savedSearchMode
            ? zt('Library tags (not limited to the saved search)')
            : zt('Library tags'),
      ),
    );
    if (tags == null || !_catalogIsCurrent(client, library, generation)) return;
    if (_tags.length == tags.length &&
        Iterable<int>.generate(
          tags.length,
        ).every((index) => _tags[index] == tags[index])) {
      return;
    }
    setState(() {
      _tags = normalizeZoteroTags(tags);
      _tagError = null;
    });
    await _run(() => _loadItems(useSubmittedQuery: true));
  }

  Future<void> _reviewSelection() async {
    if (_busy || _selected.isEmpty) return;
    final selection = Map<String, ZoteroCitationItem>.of(_selected);
    final keys = await showDialog<List<String>>(
      context: context,
      builder: (_) => ZoteroSelectedReferencesDialog(selection: selection),
    );
    if (!mounted || keys == null) return;
    // Do not overwrite a selection changed while another route was open.
    if (_selected.length != selection.length ||
        selection.entries.any(
          (entry) => !identical(_selected[entry.key], entry.value),
        )) {
      return;
    }
    setState(() {
      _selected
        ..clear()
        ..addEntries(keys.map((key) => MapEntry(key, selection[key]!)));
    });
  }

  Future<void> _showDocumentSources() => _run(() async {
    final target = _editTarget(_controller);
    final selection = Map<String, ZoteroCitationItem>.of(_selected);
    final fields = _controller.zoteroFields;
    final references = zoteroDocumentReferences([
      for (final field in fields) ...?field.citation?.items,
    ]);
    final occurrences = zoteroDocumentCitationOccurrences(
      _controller.document,
      fields,
    );
    WmlZoteroField? destination;
    final keys = await _showReview<List<String>>(
      (_) => ZoteroDocumentSourcesDialog(
        references: references,
        occurrences: occurrences,
        canReveal: (field) =>
            !_controller.isDisposed &&
            target == _editTarget(_controller) &&
            _controller.canRevealZoteroField(field),
        onNavigate: (field) => destination = field,
        selectedKeys: {
          for (final reference in references)
            if (_selected.containsKey(reference.selectionKey))
              reference.selectionKey,
        },
        otherSelectionCount: _selected.keys
            .where((key) => !key.startsWith('document:'))
            .length,
      ),
    );
    if (!mounted || (keys == null && destination == null)) return;
    if (_controller.isDisposed ||
        target != _editTarget(_controller) ||
        _selected.length != selection.length ||
        selection.entries.any(
          (entry) => !identical(_selected[entry.key], entry.value),
        )) {
      throw StateError(
        'The document or source selection changed. Open cited references again to continue.',
      );
    }
    final field = destination;
    if (field != null) {
      if (!_controller.canRevealZoteroField(field)) {
        throw StateError(
          'This citation can no longer be shown. Open cited references again.',
        );
      }
      // Navigation does not apply the source picker's draft selection.
      Navigator.of(context).pop(field);
      return;
    }
    if (keys == null) return;
    final sources = {
      for (final reference in references)
        reference.selectionKey: reference.item,
    };
    setState(() {
      // Retained selections keep their place relative to other tabs. Append
      // newly selected sources in the order chosen in the cited-source dialog.
      _selected.removeWhere(
        (key, _) => key.startsWith('document:') && !keys.contains(key),
      );
      for (final key in keys) {
        _selected.putIfAbsent(key, () => sources[key]!);
      }
    });
  });

  Future<void> _showStoredReferenceDetails(ZoteroCitationItem item) async {
    if (_busy) return;
    await showDialog<void>(
      context: context,
      builder: (_) => ZoteroStoredReferenceDetailsDialog(item: item),
    );
  }

  Widget _reviewSelectionButton(String key) => TextButton.icon(
    key: ValueKey(key),
    onPressed: _busy || _selected.isEmpty ? null : _reviewSelection,
    icon: const Icon(Icons.checklist),
    label: Text(zt('Review selected')),
  );

  Future<void> _removeTag(String tag) async {
    if (_busy) return;
    setState(
      () => _tags = List.unmodifiable(_tags.where((item) => item != tag)),
    );
    await _run(() => _loadItems(useSubmittedQuery: true));
  }

  Future<void> _clearTags() async {
    if (_busy || _tags.isEmpty) return;
    setState(() => _tags = const []);
    await _run(() => _loadItems(useSubmittedQuery: true));
  }

  bool _catalogIsCurrent(
    ZoteroClient client,
    ZoteroLibrary library,
    int generation,
  ) =>
      mounted &&
      identical(client, _client) &&
      library == _session.library &&
      generation == _catalogGeneration;

  Future<void> _showSavedSearches(bool show) => _run(() async {
    _savedSearchMode = show;
    if (show) {
      await _loadSavedSearches();
    } else {
      await _loadItems();
    }
  });

  Future<void> _loadSavedSearches({int start = 0}) async {
    final library = _session.library;
    final client = _client;
    if (library == null || client == null || !client.isLocal) return;
    final generation = ++_catalogGeneration;
    if (start == 0) {
      _savedSearchKey = null;
      _savedSearches.clear();
      _moreSavedSearches = null;
      _page = null;
    }
    final page = await client.savedSearches(library, start: start, limit: 100);
    if (!_catalogIsCurrent(client, library, generation) || !_savedSearchMode) {
      return;
    }
    setState(() {
      // A search can move between pages while its library is being edited.
      // Keep one menu entry per key without losing the current selection.
      for (final search in page.items) {
        final index = _savedSearches.indexWhere(
          (item) => item.key == search.key,
        );
        if (index < 0) {
          _savedSearches.add(search);
        } else {
          _savedSearches[index] = search;
        }
      }
      _moreSavedSearches = page.nextStart;
    });
  }

  Future<void> _openPublic() => _run(() async {
    final id = int.tryParse(_libraryId.text.trim());
    if (id == null || id <= 0) {
      throw const FormatException('Enter a numeric Zotero user or group ID.');
    }
    _session.library = _publicGroup
        ? ZoteroLibrary.group(id)
        : ZoteroLibrary.user(id);
    _client = ZoteroClient(
      transport: widget.transport!,
      apiKey: _session.apiKey,
      backoffState: _session._onlineBackoff,
    );
    await _loadLibrary();
  });

  Future<void> _disconnect() => _run(() async {
    if (widget.persistApiKey != null) await widget.persistApiKey!(null);
    if (!mounted) return;
    _key.clear();
    _session
      ..apiKey = null
      ..library = null
      ..rememberKey = false;
    _clearLibrary();
    _client = widget.transport == null
        ? null
        : ZoteroClient(
            transport: widget.transport!,
            backoffState: _session._onlineBackoff,
          );
    setState(
      () => _notice = zt(
        'Disconnected. The saved key was removed; citations remain in the document.',
      ),
    );
  });

  void _remember(bool remember) {
    if (remember) {
      setState(() => _session.rememberKey = true);
      return;
    }
    _run(() async {
      if (widget.persistApiKey != null) await widget.persistApiKey!(null);
      if (mounted) {
        setState(() {
          _session.rememberKey = false;
          _notice = zt(
            'The saved key was removed. This connection is session-only.',
          );
        });
      }
    });
  }

  ZoteroSourceAddress? _addressOf(ZoteroCitationItem item) {
    final addresses = item.uris
        .map(ZoteroSourceAddress.parse)
        .whereType<ZoteroSourceAddress>()
        .toList();
    // Zotero can retain an old local URI alongside a newer account URI.
    // Online connections keep using a numeric identity when one is present.
    return (!_useLocal
            ? addresses.where((address) => !address.isLocal).firstOrNull
            : null) ??
        addresses.firstOrNull;
  }

  ZoteroClient _connectedClient(ZoteroSourceAddress address) {
    final client = _client;
    if (client == null) throw StateError('Connect a Zotero library first.');
    if (address.isLocal && !client.isLocal) {
      throw const FormatException(
        'This source belongs to an unsynced desktop library. Choose Zotero desktop and connect to the matching library.',
      );
    }
    return client;
  }

  Future<void> _selectItem(ZoteroItem item, bool selected) => _run(() async {
    if (!selected) {
      setState(() => _selected.remove(item.sourceId));
      return;
    }
    if (_selected.length >= 20) {
      throw const FormatException('Select at most 20 sources per citation.');
    }
    if (item.cslJson == null && item.citationUri == null) {
      throw const FormatException(
        'Zotero did not provide enough source data. Refresh the library and select this item again.',
      );
    }
    final full = item.cslJson == null
        ? await _client!.item(
            item.library,
            item.key,
            expectedCitationUri: item.citationUri,
            includeFormatted: false,
          )
        : item;
    if (!mounted) return;
    final data = full.cslJson;
    if (data == null) {
      throw const FormatException('Zotero returned no CSL data for this item.');
    }
    final uri = full.citationUri;
    final offlineId =
        'quds-offline-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
    setState(() {
      _selected[item.sourceId] = uri == null
          ? ZoteroCitationItem.fromJson({
              'id': offlineId,
              'uris': <String>[],
              'itemData': {...data, 'id': offlineId},
            })
          : ZoteroCitationItem.fromCsl(itemData: data, uris: [uri.toString()]);
    });
    if (uri == null) {
      setState(
        () => _notice = zt(
          'This source will be embedded without a Zotero link because the desktop library did not provide a persistent item URI.',
        ),
      );
    }
  });

  Future<void> _compose(
    List<ZoteroCitationItem> items, {
    WmlZoteroField? field,
  }) => _run(() async {
    _checkTarget();
    _saveFormat();
    // Resolve before building a new route so metadata limits report through
    // the workspace's recoverable error handling, not Flutter's build errors.
    final availableSources = [
      for (final reference in zoteroDocumentReferences([
        ..._documentItems,
        ..._selected.values,
        for (final reference in _imported) reference.item,
      ]))
        reference.item,
    ];
    final searchClient = _client;
    final searchLibrary = _session.library;
    final offlineSearchIds = <String, String>{};
    final result = await _showReview<ZoteroCitation>(
      (_) => ZoteroCitationComposer(
        items: items,
        availableSources: availableSources,
        existing: field?.citation,
        existingCache: field?.cachedText,
        style: _session.style,
        searchZoteroSources: searchClient == null || searchLibrary == null
            ? null
            : (query, start) async {
                // Search the connected library, not just the currently viewed
                // collection. Only usable citable CSL records enter a draft.
                final page = await searchClient.items(
                  searchLibrary,
                  query: query,
                  start: start,
                  limit: 25,
                );
                final sources = <ZoteroCitationItem>[];
                for (final item in page.items) {
                  if (!item.isCitable || item.cslJson == null) continue;
                  final uri = item.citationUri;
                  if (uri != null) {
                    sources.add(
                      ZoteroCitationItem.fromCsl(
                        itemData: item.cslJson!,
                        uris: [uri.toString()],
                      ),
                    );
                  } else {
                    // Unsynced local sources cannot be identified by their
                    // API route; retain a fresh standalone CSL snapshot.
                    final id = offlineSearchIds.putIfAbsent(item.key, () {
                      final nonce = Random.secure().nextInt(1 << 30);
                      final time = DateTime.now().microsecondsSinceEpoch;
                      return 'quds-offline-$time-$nonce';
                    });
                    sources.add(
                      ZoteroCitationItem.fromJson({
                        'id': id,
                        'uris': <String>[],
                        'itemData': {...item.cslJson!, 'id': id},
                      }),
                    );
                  }
                }
                return ZoteroPage<ZoteroCitationItem>(
                  items: sources,
                  start: page.start,
                  limit: page.limit,
                  totalResults: page.totalResults,
                  nextStart: page.nextStart,
                );
              },
        loadStyleSnapshot: _client == null
            ? null
            : (source) async {
                final address = _addressOf(source);
                if (address == null) {
                  throw const FormatException(
                    'This source has no linked Zotero identity for a style preview.',
                  );
                }
                final item = await _connectedClient(address).item(
                  address.library,
                  address.key,
                  expectedCitationUri: address.canonicalUri,
                  style: _session.style,
                  locale: _session.locale,
                );
                final text = zoteroHtmlToPlainText(item.citationHtml ?? '');
                if (text.isEmpty) {
                  throw const FormatException(
                    'No formatted citation was returned.',
                  );
                }
                return text;
              },
      ),
    );
    if (!mounted || result == null) return;
    _write(
      () => field == null
          ? _controller.insertZoteroCitation(result)
          : _controller.updateZoteroCitation(field, result),
    );
  });

  Future<T?> _showReview<T>(
    WidgetBuilder builder, {
    bool barrierDismissible = true,
  }) async {
    setState(() => _reviewing = true);
    try {
      return await showDialog<T>(
        context: context,
        builder: builder,
        barrierDismissible: barrierDismissible,
      );
    } finally {
      if (mounted) setState(() => _reviewing = false);
    }
  }

  Future<void> _citeWithDesktop(
    ZoteroCitingCommand command, {
    WmlZoteroField? field,
    List<ZoteroCitationItem>? items,
  }) => _run(() async {
    _checkTarget();
    final transport = widget.localTransport;
    if (transport == null) {
      throw StateError(
        'Zotero desktop citation tools are unavailable in this host.',
      );
    }
    final id =
        'quds-${DateTime.now().microsecondsSinceEpoch}-${Random.secure().nextInt(1 << 30)}';
    final seed = items == null
        ? null
        : ZoteroCitation(
            citationId: '$id-citation',
            items: List<ZoteroCitationItem>.of(items),
            plainCitation: zoteroBasicCitation(items),
          );
    final chooseStyle =
        seed != null &&
        WordZoteroDocumentData.stylePreferences(
              WordZoteroDocumentData.read(_controller.document),
            ) ==
            null;
    final current = items == null ? _controller.zoteroFieldAtCaret : null;
    final selectedField =
        field ??
        switch (command) {
          ZoteroCitingCommand.addEditCitation
              when current?.kind == ZoteroFieldKind.citation =>
            current,
          ZoteroCitingCommand.addEditBibliography
              when current?.kind == ZoteroFieldKind.bibliography =>
            current,
          _ => null,
        };
    final transaction = _controller.beginZoteroTransaction(
      documentId: id,
      selectedField: selectedField,
      seedCitation: chooseStyle ? null : seed,
      command: command,
      isCurrent: widget.isCurrent,
    );
    final cancellation = ZoteroCitingCancellation();
    setState(() {
      _citingCancellation = cancellation;
      _citingTransaction = transaction;
    });
    try {
      Future<void> execute(ZoteroCitingCommand operation) =>
          ZoteroCitingClient(transport: transport).execute(
            command: operation,
            documentId: id,
            cancellation: cancellation,
            guard: () {
              _checkTarget();
              transaction.assertCurrent();
            },
            handler: (name, arguments) async {
              if (name == 'Document.displayAlert') {
                if (arguments.length != 4 ||
                    arguments[0] != id ||
                    arguments[1] is! String ||
                    (arguments[1] as String).length > 20000 ||
                    arguments[3] is! int) {
                  throw const FormatException(
                    'Zotero returned an invalid dialog.',
                  );
                }
                final buttons = arguments[3] as int;
                final choices = switch (buttons) {
                  0 => <(String, int)>[(zt('OK'), 1)],
                  1 => <(String, int)>[(zt('Cancel'), 0), (zt('OK'), 1)],
                  2 => <(String, int)>[(zt('No'), 0), (zt('Yes'), 1)],
                  3 => <(String, int)>[
                    (zt('Cancel'), 0),
                    (zt('No'), 1),
                    (zt('Yes'), 2),
                  ],
                  _ => throw const FormatException(
                    'Zotero requested an unsupported dialog.',
                  ),
                };
                final answer = await _showReview<int>(
                  (dialogContext) => PopScope(
                    canPop: false,
                    child: AlertDialog(
                      title: const Text('Zotero'),
                      content: SizedBox(
                        width: 560,
                        child: SingleChildScrollView(
                          child: Column(
                            mainAxisSize: MainAxisSize.min,
                            crossAxisAlignment: CrossAxisAlignment.stretch,
                            children: [
                              SelectableText(arguments[1] as String),
                              WordZoteroFieldContextView(
                                controller: _controller,
                                transaction: transaction,
                                isCurrent: widget.isCurrent,
                              ),
                            ],
                          ),
                        ),
                      ),
                      actions: [
                        for (final (label, value) in choices)
                          TextButton(
                            onPressed: () =>
                                Navigator.pop(dialogContext, value),
                            child: Text(label),
                          ),
                      ],
                    ),
                  ),
                  barrierDismissible: false,
                );
                transaction.assertCurrent();
                return answer ?? (buttons == 0 ? 1 : 0);
              }
              return transaction.handle(name, arguments);
            },
          );
      if (chooseStyle) {
        await execute(ZoteroCitingCommand.setDocPrefs);
        _checkTarget();
        transaction.assertCurrent();
        if (WordZoteroDocumentData.stylePreferences(
              transaction.session.documentData,
            ) ==
            null) {
          setState(
            () => _notice = zt(
              'No document style was selected. The document and selected sources were kept.',
            ),
          );
          return;
        }
        transaction.session.continueWithCitation(seed);
      }
      await execute(command);
      _checkTarget();
      transaction.assertCurrent();
      final result = transaction.session;
      if (command.insertsNoteText && !result.hasInsertedNoteText) {
        setState(
          () => _notice = command == ZoteroCitingCommand.addAnnotation
              ? zt('No Zotero annotation was inserted. The document was kept.')
              : zt('No Zotero note was inserted. The document was kept.'),
        );
        return;
      }
      result.prepareReview();
      if (seed != null && !result.hasAcceptedSeedCitation) {
        setState(
          () => _notice = zt(
            'No citation was inserted. The document and selected sources were kept.',
          ),
        );
        return;
      }
      if (!result.hasChanges) {
        setState(
          () => _notice = zt('Zotero finished without changing the document.'),
        );
        return;
      }
      if (result.formattingWarnings.isNotEmpty) {
        final apply = await _showReview<bool>(
          (dialogContext) => AlertDialog(
            title: Text(zt('Review Zotero formatting')),
            content: SizedBox(
              width: 600,
              child: SingleChildScrollView(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      zt(
                        '{} citation or bibliography field(s) will be updated.',
                        [result.changedFieldCount],
                      ),
                    ),
                    const SizedBox(height: 12),
                    for (final warning in result.formattingWarnings)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: Text(warning),
                      ),
                    Text(
                      zt(
                        'Citation identity, source data and Zotero style preferences will be kept. Review the resulting text before applying.',
                      ),
                    ),
                    const Divider(),
                    for (final text in result.previewTexts.take(20))
                      Padding(
                        padding: const EdgeInsets.only(bottom: 8),
                        child: SelectableText(
                          text.length > 1000
                              ? '${text.substring(0, 1000)}…'
                              : text,
                        ),
                      ),
                  ],
                ),
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(dialogContext, false),
                child: Text(zt('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(dialogContext, true),
                child: Text(zt('Apply Zotero result')),
              ),
            ],
          ),
        );
        if (apply != true) {
          if (mounted) {
            setState(
              () => _notice = zt(
                'Zotero result discarded. The document was kept.',
              ),
            );
          }
          return;
        }
      }
      _write(transaction.apply);
      if (items != null) _selected.clear();
      setState(
        () => _notice = result.hasExportedDocument
            ? zt(
                'The document is prepared for Zotero transfer. Save a copy as DOCX for Word or ODT for LibreOffice, open it in the destination word processor, and use Zotero Refresh to restore active citations. You can undo this operation.',
              )
            : result.hasImportedDocument
            ? zt(
                'Zotero restored and formatted the transferred references. Save the document to keep the active fields. You can undo the complete import.',
              )
            : zt(
                'Zotero updated the document using its selected style. You can undo the complete operation.',
              ),
      );
    } finally {
      transaction.clearFieldContext();
      if (mounted) {
        setState(() {
          _citingCancellation = null;
          _citingTransaction = null;
        });
      }
    }
  }, closeOnSuccess: widget.closeAfterCommand);

  bool get _isTransferDocument =>
      WordZoteroTransfer.isTransferDocument(_controller.document);

  Widget _desktopTools() => Card(
    key: const ValueKey('zotero-desktop-tools'),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            zt('Zotero desktop citation tools'),
            style: TextStyle(fontWeight: FontWeight.bold),
          ),
          const SizedBox(height: 6),
          Text(
            _isTransferDocument
                ? zt(
                    'This document contains Zotero transfer data. Import the transferred references with Zotero before editing citations. The original document stays intact until the import finishes.',
                  )
                : zt(
                    'Use Zotero’s source picker and installed citation styles. Refresh processes the whole document together, including numbering, disambiguation and style-dependent ibid. / Ebd. with page locators.',
                  ),
          ),
          const SizedBox(height: 8),
          _documentStyleSummary(),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            runSpacing: 6,
            children: [
              FilledButton(
                onPressed: _busy || !_canEdit || _isTransferDocument
                    ? null
                    : () =>
                          _citeWithDesktop(ZoteroCitingCommand.addEditCitation),
                child: Text(zt('Citation in Zotero…')),
              ),
              Tooltip(
                message: zt(
                  'Insert research content at the body or Notes caret, or replace selected ordinary text across paragraphs in the same body section or authored note.',
                ),
                child: OutlinedButton(
                  key: const ValueKey('zotero-add-note'),
                  onPressed: _busy || !_canEdit || _isTransferDocument
                      ? null
                      : () => _citeWithDesktop(ZoteroCitingCommand.addNote),
                  child: Text(zt('Add note from Zotero…')),
                ),
              ),
              Tooltip(
                message: zt(
                  'Insert text, image and ink annotations at the body or Notes caret, or replace selected ordinary text across paragraphs in the same body section or authored note. Requires Zotero 9 or later.',
                ),
                child: OutlinedButton(
                  key: const ValueKey('zotero-add-annotation'),
                  onPressed: _busy || !_canEdit || _isTransferDocument
                      ? null
                      : () =>
                            _citeWithDesktop(ZoteroCitingCommand.addAnnotation),
                  child: Text(zt('Add annotation from Zotero…')),
                ),
              ),
              OutlinedButton(
                onPressed: _busy || !_canEdit || _isTransferDocument
                    ? null
                    : () => _citeWithDesktop(ZoteroCitingCommand.setDocPrefs),
                child: Text(zt('Document style…')),
              ),
              OutlinedButton(
                key: const ValueKey('zotero-refresh-or-import'),
                onPressed: _busy || !_canEdit
                    ? null
                    : () => _citeWithDesktop(ZoteroCitingCommand.refresh),
                child: Text(
                  _isTransferDocument
                      ? zt('Import transferred references…')
                      : zt('Refresh all with Zotero'),
                ),
              ),
              OutlinedButton(
                onPressed: _busy || !_canEdit || _isTransferDocument
                    ? null
                    : () => _citeWithDesktop(
                        ZoteroCitingCommand.addEditBibliography,
                      ),
                child: Text(zt('Bibliography in Zotero…')),
              ),
              Tooltip(
                message: zt(
                  'Convert active citations to Zotero transfer links, then save a DOCX copy for Word or an ODT copy for LibreOffice. Zotero Refresh restores the active fields in the destination.',
                ),
                child: OutlinedButton(
                  key: const ValueKey('zotero-export-document'),
                  onPressed: _busy || !_canEdit || _isTransferDocument
                      ? null
                      : () => _citeWithDesktop(
                          ZoteroCitingCommand.exportDocument,
                        ),
                  child: Text(zt('Prepare document for transfer…')),
                ),
              ),
            ],
          ),
          const SizedBox(height: 8),
          Text(
            zt(
              'Open Zotero on this computer. In Document style, choose a style that uses ibid. and German for Ebd.; the selected style controls punctuation and pages. Footnotes and endnotes are supported. Moving an existing note citation between formats requires a note containing only that citation.',
            ),
            style: TextStyle(fontSize: 12),
          ),
        ],
      ),
    ),
  );

  Widget _documentStyleSummary() {
    if (_isTransferDocument) {
      return Text(
        zt(
          'The transferred style and language will be restored during import.',
        ),
        key: ValueKey('zotero-document-style-summary'),
      );
    }
    ({String id, String? locale, int noteType})? preferences;
    try {
      preferences = WordZoteroDocumentData.stylePreferences(
        WordZoteroDocumentData.read(_controller.document),
      );
    } on FormatException {
      return Text(
        zt(
          'The saved Zotero document style could not be read. Open Document style… to review it.',
        ),
        key: ValueKey('zotero-document-style-summary'),
      );
    }
    if (preferences == null) {
      return Text(
        zt(
          'No document style selected. Insert with Zotero… opens the style chooser before inserting your first catalog citation.',
        ),
        key: ValueKey('zotero-document-style-summary'),
      );
    }
    final id = preferences.id;
    final uri = Uri.tryParse(id);
    final style = uri != null && uri.pathSegments.isNotEmpty
        ? uri.pathSegments.last
        : id;
    final placement = switch (preferences.noteType) {
      1 => zt('Footnotes'),
      2 => zt('Endnotes'),
      _ => zt('In text'),
    };
    return Text(
      '${zt('Document style: {}', [style])}\n'
      '${zt('Language: {}', [preferences.locale ?? zt('Style default')])}'
      ' · $placement',
      key: const ValueKey('zotero-document-style-summary'),
    );
  }

  void _saveFormat() {
    _session.style = _style.text.trim();
    _session.locale = _locale.text.trim();
  }

  Future<void> _bibliography({
    required bool online,
    WmlZoteroField? field,
  }) => _run(() async {
    _checkTarget();
    if (field != null &&
        const ['uncited', 'omitted', 'custom'].any((name) {
          final value = field.metadata?[name];
          return value != null && (value is! List || value.isNotEmpty);
        })) {
      throw UnsupportedError(
        'This bibliography has Zotero additions, exclusions, or custom entries. Update it with Zotero to retain those choices.',
      );
    }
    _saveFormat();
    final items = _documentItems;
    if (items.isEmpty) {
      throw const FormatException(
        'Insert a citation before creating its bibliography.',
      );
    }
    String text;
    ZoteroFormattedText? formattedText;
    if (online) {
      final resolver = ZoteroSourceResolver(
        items,
        local: _client?.isLocal ?? _useLocal,
      );
      final addresses = <String, ZoteroSourceAddress>{};
      for (final item in items) {
        final address = resolver.addressOf(item);
        if (address == null) {
          throw const FormatException(
            'Some sources cannot be resolved through this library connection. Use the basic bibliography or copy embedded CSL JSON.',
          );
        }
        addresses[address.canonicalUri.toString()] = address;
      }
      final first = addresses.values.first;
      if (addresses.values.any((item) => item.scope != first.scope) ||
          addresses.length > 50) {
        throw const FormatException(
          'A Zotero-formatted bibliography needs at most 50 sources in one library. Use basic format or export CSL JSON.',
        );
      }
      formattedText = ZoteroFormattedText.fromHtml(
        await _connectedClient(first).bibliography(
          first.library,
          itemKeys: addresses.values.map((item) => item.key).toList(),
          expectedItemUris: {
            for (final address in addresses.values)
              address.key: address.canonicalUri,
          },
          style: _session.style,
          locale: _session.locale,
        ),
      );
      text = formattedText.plainText;
    } else {
      text = zoteroBasicBibliography(items);
    }
    if (!mounted) return;
    if (text.trim().isEmpty) {
      throw const FormatException('No bibliography text was returned.');
    }
    final reviewed = await _reviewBibliography(
      online ? zt('Review Zotero bibliography') : zt('Basic bibliography'),
      text,
      formattedText: formattedText,
    );
    if (!mounted || reviewed == null) return;
    _write(
      () => field == null
          ? _controller.insertZoteroBibliography(
              text: reviewed.text,
              formattedText: reviewed.formattedText,
            )
          : _controller.updateZoteroBibliography(
              field,
              text: reviewed.text,
              formattedText: reviewed.formattedText,
            ),
    );
  });

  Future<void> _refresh() => _run(() async {
    _checkTarget();
    if (_client == null) throw StateError('Connect a Zotero library first.');
    final allFields = _controller.zoteroFields;
    final fields = allFields
        .where(
          (field) =>
              field.citation != null &&
              field.citation!.properties['qudsFormat'] == 'basic-author-year',
        )
        .toList();
    if (fields.isEmpty) {
      throw const FormatException(
        'No basic author–year citations to refresh. Imported or custom-formatted citations are kept as they are.',
      );
    }
    if (fields.any((field) => !field.canEdit)) {
      throw const FormatException(
        'One or more citations cannot be safely edited.',
      );
    }
    // Validate the whole operation before making a request. In particular, an
    // online connection must not partially fetch a document with local sources.
    // Custom/native citations may declare aliases for a basic source without
    // being eligible for replacement themselves.
    final resolver = ZoteroSourceResolver(
      allFields.expand(
        (field) => field.citation?.items ?? const <ZoteroCitationItem>[],
      ),
      local: _client!.isLocal,
    );
    final addresses = <String, ZoteroSourceAddress>{};
    for (final field in fields) {
      for (final item in field.citation!.items) {
        final address = resolver.addressOf(item);
        if (address == null) continue;
        _connectedClient(address);
        addresses[address.canonicalUri.toString()] = address;
      }
    }
    if (addresses.length > 1000) {
      throw const FormatException(
        'Refresh at most 1,000 distinct linked sources at once.',
      );
    }
    if (addresses.values
            .where((address) => address.isLocal)
            .map((address) => address.scope)
            .toSet()
            .length >
        1) {
      throw const FormatException(
        'These sources belong to different Zotero desktop libraries. Their embedded data was kept.',
      );
    }
    final fetched = <String, Map<String, dynamic>>{};
    final libraries = <String, List<ZoteroSourceAddress>>{};
    for (final address in addresses.values) {
      (libraries[address.scope] ??= []).add(address);
    }
    // Bound the whole operation to 1,000 distinct sources, but apply Zotero's
    // 50-key request limit separately within each durable library scope.
    // Item keys alone are not identities: different libraries can reuse them.
    // Sequential requests respect backoff, and every result stays staged until
    // all batches and the edit target verify. Never combine formatted
    // bibliography batches; this path fetches source metadata only.
    for (final sources in libraries.values) {
      final first = sources.first;
      for (var start = 0; start < sources.length; start += 50) {
        _checkTarget();
        final batch = sources.sublist(start, min(start + 50, sources.length));
        final items = await _connectedClient(first).metadataItems(
          first.library,
          expectedItemUris: {
            for (final address in batch) address.key: address.canonicalUri,
          },
        );
        if (!mounted) return;
        _checkTarget();
        for (final remote in items) {
          if (remote.cslJson == null) {
            throw const FormatException(
              'A source has no CSL data. Existing citations were kept.',
            );
          }
          fetched[remote.canonicalUri.toString()] = remote.cslJson!;
        }
      }
    }
    final updates = <String, ZoteroCitation>{};
    for (final field in fields) {
      final citation = field.citation!;
      final items = <ZoteroCitationItem>[];
      for (final item in citation.items) {
        final address = resolver.addressOf(item);
        final data = address == null
            ? null
            : fetched[address.canonicalUri.toString()];
        items.add(
          data == null
              ? item
              : ZoteroCitationItem.fromJson({
                  ...item.toJson(),
                  'itemData': {...data, 'id': item.id},
                }),
        );
      }
      updates[citation.citationId] = citation.withItems(
        items,
        plainCitation: zoteroBasicCitation(items),
      );
    }
    if (!mounted) return;
    _write(() => _controller.refreshZoteroCitations(updates));
  });

  Future<void> _copySources({ZoteroExportFormat? format}) => _run(() async {
    String text;
    if (format == null) {
      text = const JsonEncoder.withIndent(
        '  ',
      ).convert(WordZotero.embeddedItems(_controller.document));
    } else {
      final addresses = _selected.values.map(_addressOf).toList();
      if (addresses.isEmpty ||
          addresses.any((address) => address == null) ||
          addresses.any(
            (address) => address!.scope != addresses.first!.scope,
          )) {
        throw const FormatException(
          'Select sources from one Zotero library to export.',
        );
      }
      final sources = addresses.whereType<ZoteroSourceAddress>().toList();
      final first = sources.first;
      text = await _connectedClient(first).exportItems(
        first.library,
        sources.map((address) => address.key).toList(),
        expectedItemUris: {
          for (final address in sources) address.key: address.canonicalUri,
        },
        format: format,
      );
    }
    if (!mounted) return;
    await Clipboard.setData(ClipboardData(text: text));
    if (mounted) {
      setState(() => _notice = zt('Reference data copied to the clipboard.'));
    }
  });

  Future<void> _copyStoredSelection() => _run(() async {
    final text = zoteroSelectionCslJson(_selected.values);
    try {
      await Clipboard.setData(ClipboardData(text: text));
    } on PlatformException {
      throw const FormatException(
        'Could not copy stored reference metadata to the clipboard.',
      );
    }
    if (mounted) {
      setState(
        () =>
            _notice = zt('Stored reference metadata copied to the clipboard.'),
      );
    }
  });

  Future<({String text, ZoteroFormattedText? formattedText})?>
  _reviewBibliography(
    String title,
    String initial, {
    ZoteroFormattedText? formattedText,
  }) => _showReview<({String text, ZoteroFormattedText? formattedText})>(
    (_) => _BibliographyReview(
      title: title,
      initial: initial,
      formattedText: formattedText,
    ),
  );

  @override
  Widget build(BuildContext context) {
    if (widget.closeAfterCommand) return _commandDialog();
    final size = MediaQuery.sizeOf(context);
    return PopScope(
      canPop: _citingCancellation == null,
      child: Dialog(
        insetPadding: const EdgeInsets.all(16),
        child: SizedBox(
          width: 980,
          height: max(160, min(760, size.height - 32)),
          child: DefaultTabController(
            length: 3,
            initialIndex: _initialTab.index,
            child: Column(
              children: [
                Padding(
                  padding: const EdgeInsetsDirectional.fromSTEB(20, 12, 8, 0),
                  child: Row(
                    children: [
                      const Icon(Icons.menu_book_outlined),
                      const SizedBox(width: 10),
                      Expanded(
                        child: Text(
                          zt('Zotero references'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(
                            fontSize: 20,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      IconButton(
                        onPressed: _citingCancellation != null
                            ? null
                            : () => Navigator.pop(context),
                        tooltip: zt('Close Zotero'),
                        icon: const Icon(Icons.close),
                      ),
                    ],
                  ),
                ),
                if (_citingCancellation != null)
                  Padding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                    child: Row(
                      children: [
                        Expanded(
                          child: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxHeight: min(96, size.height * 0.18),
                            ),
                            child: SingleChildScrollView(
                              key: ValueKey('zotero-workspace-instructions'),
                              child: Text(
                                zt(
                                  'Finish or cancel the citation/style dialog in Zotero to continue. Changes are staged until the operation finishes.',
                                ),
                              ),
                            ),
                          ),
                        ),
                        TextButton(
                          onPressed: _citingCancellation!.isCancelled
                              ? null
                              : () {
                                  setState(() => _citingCancellation!.cancel());
                                },
                          child: Text(
                            _citingCancellation!.isCancelled
                                ? zt('Cancelling…')
                                : zt('Cancel operation'),
                          ),
                        ),
                      ],
                    ),
                  ),
                TabBar(
                  isScrollable: true,
                  tabAlignment: TabAlignment.start,
                  tabs: [
                    Tab(text: zt('Library')),
                    Tab(text: zt('Document')),
                    Tab(text: zt('Import CSL JSON')),
                  ],
                ),
                if (_busy && !_reviewing)
                  const LinearProgressIndicator(minHeight: 2),
                if (_busy && !_reviewing && _citingTransaction != null)
                  Flexible(
                    fit: FlexFit.loose,
                    child: ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: min(180, size.height * 0.25),
                      ),
                      child: SingleChildScrollView(
                        key: const ValueKey('zotero-workspace-context'),
                        child: WordZoteroFieldContextView(
                          controller: _controller,
                          transaction: _citingTransaction!,
                          isCurrent: widget.isCurrent,
                          compact: true,
                        ),
                      ),
                    ),
                  ),
                if (!_canEdit || _error != null || _notice != null)
                  ConstrainedBox(
                    constraints: BoxConstraints(
                      maxHeight: min(160, size.height * 0.25),
                    ),
                    child: SingleChildScrollView(
                      key: const ValueKey('zotero-workspace-messages'),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          if (!_canEdit)
                            _banner(
                              _controller.document.trackRevisions
                                  ? zt(
                                      'Turn off Track changes to insert or edit citations. Existing fields remain preserved.',
                                    )
                                  : zt(
                                      'This document is read-only. You can browse and export reference data.',
                                    ),
                            ),
                          if (_error != null) _banner(_error!, error: true),
                          if (_notice != null) _banner(_notice!),
                        ],
                      ),
                    ),
                  ),
                Expanded(
                  child: TabBarView(
                    children: [
                      _scrollableTab(
                        _libraryTab(),
                        minHeight: _catalogMinHeight(size),
                      ),
                      _documentTab(),
                      _importTab(),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _commandDialog() {
    final command = widget.initialCommand!;
    final title = switch (command) {
      ZoteroCitingCommand.addEditCitation => zt('Zotero citation'),
      ZoteroCitingCommand.addEditBibliography => zt('Zotero bibliography'),
      ZoteroCitingCommand.addNote => zt('Add note from Zotero'),
      ZoteroCitingCommand.addAnnotation => zt('Add annotation from Zotero'),
      ZoteroCitingCommand.refresh => zt('Refresh Zotero citations'),
      ZoteroCitingCommand.setDocPrefs => zt('Zotero document style'),
      ZoteroCitingCommand.removeCodes => zt('Unlink Zotero citations'),
      ZoteroCitingCommand.exportDocument => zt(
        'Prepare Zotero document transfer',
      ),
    };
    final cancellation = _citingCancellation;
    return PopScope(
      canPop: !_busy && !_reviewing,
      child: AlertDialog(
        key: const ValueKey('zotero-direct-command'),
        title: Text(title),
        scrollable: true,
        content: SizedBox(
          width: 460,
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              if (_busy && !_reviewing) ...[
                const LinearProgressIndicator(),
                const SizedBox(height: 16),
              ],
              Text(
                _error ??
                    _notice ??
                    zt(
                      'Finish or cancel the open dialog in Zotero. You will return to your document when Zotero finishes.',
                    ),
                key: const ValueKey('zotero-command-status'),
              ),
              if (_busy && !_reviewing && _citingTransaction != null)
                WordZoteroFieldContextView(
                  controller: _controller,
                  transaction: _citingTransaction!,
                  isCurrent: widget.isCurrent,
                  compact: true,
                ),
              if (command == ZoteroCitingCommand.addAnnotation) ...[
                const SizedBox(height: 12),
                Text(
                  zt(
                    'Requires Zotero 9 or later. Insert text, image or ink annotations with active citations.',
                  ),
                  key: ValueKey('zotero-annotation-requirements'),
                ),
              ],
            ],
          ),
        ),
        actions: [
          if (cancellation != null)
            TextButton(
              onPressed: cancellation.isCancelled
                  ? null
                  : () => setState(cancellation.cancel),
              child: Text(
                cancellation.isCancelled
                    ? zt('Cancelling…')
                    : zt('Cancel operation'),
              ),
            )
          else
            TextButton(
              onPressed: _busy || _reviewing
                  ? null
                  : () => Navigator.of(context).pop(),
              child: Text(zt('Return to document')),
            ),
        ],
      ),
    );
  }

  Widget _scrollableTab(Widget child, {required double minHeight}) =>
      LayoutBuilder(
        builder: (context, constraints) => SingleChildScrollView(
          child: SizedBox(
            height: max(minHeight, constraints.maxHeight),
            child: child,
          ),
        ),
      );

  double _catalogMinHeight(Size size) {
    final narrow = size.width < 600;
    final textScale = max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
    // Selection review adds another wrapped action row on narrow screens.
    // Keep space for that row as well as the existing results viewport.
    final base = narrow
        ? (widget.localTransport == null ? 876.0 : 1016.0)
        : (widget.localTransport == null ? 660.0 : 800.0);
    if (_session.library == null || !_searchOptionsExpanded) {
      return base * textScale;
    }
    // Expanded options wrap at narrow widths. Preserve a usable results list
    // while keeping the default catalog and its paging controls compact.
    return (base +
            (size.width < 380 ? 520 : (narrow ? 340 : 180)) +
            188 +
            (_tags.isEmpty ? 0 : 220)) *
        textScale;
  }

  Widget _banner(String text, {bool error = false}) => Container(
    width: double.infinity,
    padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 8),
    color: error
        ? Theme.of(context).colorScheme.errorContainer
        : Theme.of(context).colorScheme.surfaceContainerHigh,
    child: Text(text),
  );

  Widget _catalogSearchOptions() {
    final enabled = !_busy && (!_savedSearchMode || _savedSearchKey != null);
    return Padding(
      padding: const EdgeInsets.only(top: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Wrap(
            spacing: 12,
            runSpacing: 10,
            children: [
              SizedBox(
                width: 220,
                child: DropdownButtonFormField<ZoteroSearchMode>(
                  key: const ValueKey('zotero-search-mode'),
                  initialValue: _searchMode,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: zt('Search in'),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: ZoteroSearchMode.titleCreatorYear,
                      child: Text(zt('Titles, creators and years')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroSearchMode.everything,
                      child: Text(zt('Include full text')),
                    ),
                  ],
                  onChanged: !enabled
                      ? null
                      : (value) => _run(() async {
                          if (value == null) return;
                          _searchMode = value;
                          await _loadItems();
                        }),
                ),
              ),
              SizedBox(
                width: 180,
                child: DropdownButtonFormField<String>(
                  key: const ValueKey('zotero-item-type'),
                  initialValue: _itemType ?? '',
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: zt('Reference type'),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem(value: '', child: Text(zt('All types'))),
                    DropdownMenuItem(value: 'book', child: Text(zt('Book'))),
                    DropdownMenuItem(
                      value: 'bookSection',
                      child: Text(zt('Book section')),
                    ),
                    DropdownMenuItem(
                      value: 'journalArticle',
                      child: Text(zt('Journal article')),
                    ),
                    DropdownMenuItem(
                      value: 'conferencePaper',
                      child: Text(zt('Conference paper')),
                    ),
                    DropdownMenuItem(
                      value: 'thesis',
                      child: Text(zt('Thesis')),
                    ),
                    DropdownMenuItem(
                      value: 'report',
                      child: Text(zt('Report')),
                    ),
                    DropdownMenuItem(
                      value: 'webpage',
                      child: Text(zt('Web page')),
                    ),
                  ],
                  onChanged: !enabled
                      ? null
                      : (value) => _run(() async {
                          _itemType = value == '' ? null : value;
                          await _loadItems();
                        }),
                ),
              ),
              SizedBox(
                width: 170,
                child: DropdownButtonFormField<ZoteroItemSort>(
                  key: const ValueKey('zotero-item-sort'),
                  initialValue: _itemSort,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: zt('Sort by'),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: ZoteroItemSort.dateModified,
                      child: Text(zt('Date modified')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroItemSort.dateAdded,
                      child: Text(zt('Date added')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroItemSort.title,
                      child: Text(zt('Title')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroItemSort.creator,
                      child: Text(zt('Creator')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroItemSort.date,
                      child: Text(zt('Publication date')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroItemSort.itemType,
                      child: Text(zt('Reference type')),
                    ),
                  ],
                  onChanged: !enabled
                      ? null
                      : (value) => _run(() async {
                          if (value == null) return;
                          _itemSort = value;
                          await _loadItems();
                        }),
                ),
              ),
              SizedBox(
                width: 140,
                child: DropdownButtonFormField<ZoteroSortDirection>(
                  key: const ValueKey('zotero-sort-direction'),
                  initialValue: _sortDirection,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: zt('Order'),
                    isDense: true,
                  ),
                  items: [
                    DropdownMenuItem(
                      value: ZoteroSortDirection.ascending,
                      child: Text(zt('Ascending')),
                    ),
                    DropdownMenuItem(
                      value: ZoteroSortDirection.descending,
                      child: Text(zt('Descending')),
                    ),
                  ],
                  onChanged: !enabled
                      ? null
                      : (value) => _run(() async {
                          if (value == null) return;
                          _sortDirection = value;
                          await _loadItems();
                        }),
                ),
              ),
            ],
          ),
          const SizedBox(height: 12),
          Row(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('zotero-tag-input'),
                  controller: _tag,
                  enabled: enabled,
                  decoration: InputDecoration(
                    labelText: zt('Filter by tag'),
                    hintText: zt('Enter an exact tag name'),
                    isDense: true,
                    errorText: _tagError,
                    errorMaxLines: 4,
                  ),
                  onChanged: (_) {
                    if (_tagError != null) setState(() => _tagError = null);
                  },
                  onSubmitted: (_) => _addTag(),
                ),
              ),
              IconButton(
                key: const ValueKey('zotero-add-tag'),
                tooltip: zt('Add tag'),
                onPressed: enabled ? _addTag : null,
                icon: const Icon(Icons.add),
              ),
            ],
          ),
          Align(
            alignment: AlignmentDirectional.centerStart,
            child: TextButton.icon(
              key: const ValueKey('zotero-browse-tags'),
              onPressed: enabled && _client != null && _session.library != null
                  ? _browseTags
                  : null,
              icon: const Icon(Icons.label_outline),
              label: Text(zt('Browse tags…')),
            ),
          ),
          Padding(
            padding: EdgeInsets.only(top: 6, bottom: 8),
            child: Text(
              zt(
                'Match every added tag. Press Enter or + to add one. Capitalization is kept as entered.',
              ),
              style: TextStyle(fontSize: 12),
            ),
          ),
          if (_tags.isNotEmpty) ...[
            ConstrainedBox(
              constraints: const BoxConstraints(maxHeight: 160),
              child: SingleChildScrollView(
                child: LayoutBuilder(
                  builder: (context, constraints) => Wrap(
                    spacing: 8,
                    runSpacing: 4,
                    children: [
                      for (final tag in _tags)
                        InputChip(
                          key: ValueKey('zotero-tag-$tag'),
                          label: ConstrainedBox(
                            constraints: BoxConstraints(
                              maxWidth: min(
                                240,
                                max(32, constraints.maxWidth - 80),
                              ),
                            ),
                            child: Text(
                              tag,
                              maxLines: 1,
                              overflow: TextOverflow.ellipsis,
                            ),
                          ),
                          tooltip: tag,
                          deleteButtonTooltipMessage: zt('Remove tag {}', [
                            tag,
                          ]),
                          onDeleted: enabled ? () => _removeTag(tag) : null,
                        ),
                    ],
                  ),
                ),
              ),
            ),
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: TextButton(
                key: const ValueKey('zotero-clear-tags'),
                onPressed: enabled ? _clearTags : null,
                child: Text(zt('Clear tags')),
              ),
            ),
          ],
          Padding(
            padding: EdgeInsets.symmetric(vertical: 8),
            child: Text(
              zt(
                'Options apply to the complete result set. Full-text matches depend on what Zotero has indexed.',
              ),
              style: TextStyle(fontSize: 12),
            ),
          ),
        ],
      ),
    );
  }

  Widget _savedSearchNavigation() => Row(
    children: [
      Expanded(
        child: DropdownButtonFormField<String>(
          key: ValueKey(
            'saved-searches-${_session.library}-$_savedSearchKey-${_savedSearches.length}',
          ),
          initialValue: _savedSearchKey,
          isExpanded: true,
          decoration: InputDecoration(
            labelText: zt('Saved search'),
            isDense: true,
          ),
          hint: Text(
            _savedSearches.isEmpty
                ? zt('No saved searches in this library')
                : zt('Choose a saved search'),
            overflow: TextOverflow.ellipsis,
          ),
          items: _savedSearches
              .map(
                (search) => DropdownMenuItem(
                  value: search.key,
                  child: Text(search.name, overflow: TextOverflow.ellipsis),
                ),
              )
              .toList(),
          onChanged: _busy
              ? null
              : (key) => _run(() async {
                  _savedSearchKey = key;
                  await _loadItems();
                }),
        ),
      ),
      if (_moreSavedSearches != null)
        TextButton(
          onPressed: _busy
              ? null
              : () =>
                    _run(() => _loadSavedSearches(start: _moreSavedSearches!)),
          child: Text(zt('More searches')),
        ),
      IconButton(
        tooltip: zt('Refresh saved searches'),
        onPressed: _busy ? null : () => _run(_loadSavedSearches),
        icon: const Icon(Icons.refresh),
      ),
    ],
  );

  Widget _libraryTab() => Padding(
    padding: const EdgeInsets.all(16),
    child: Column(
      children: [
        if (widget.localTransport != null) ...[
          DropdownButtonFormField<bool>(
            key: const ValueKey('zotero-library-source'),
            initialValue: _useLocal,
            isExpanded: true,
            decoration: InputDecoration(
              labelText: zt('Reference library source'),
              isDense: true,
            ),
            items: [
              DropdownMenuItem(
                value: false,
                child: Text(zt('Online Zotero library')),
              ),
              DropdownMenuItem(
                value: true,
                child: Text(zt('Zotero desktop (this computer)')),
              ),
            ],
            onChanged: _busy
                ? null
                : (local) {
                    if (local != null) _switchSource(local);
                  },
          ),
          const SizedBox(height: 12),
        ],
        if (_useLocal) ...[
          Text(
            zt(
              'Open Zotero on this computer. In Settings → Advanced, enable “Allow other applications on this computer to communicate with Zotero”. No API key is needed.',
            ),
          ),
          const SizedBox(height: 8),
          Wrap(
            spacing: 8,
            children: [
              FilledButton(
                key: const ValueKey('zotero-connect-desktop'),
                onPressed: _busy ? null : _connectLocal,
                child: Text(zt('Connect desktop')),
              ),
              if (_client != null)
                TextButton(
                  onPressed: _busy ? null : _disconnectLocal,
                  child: Text(zt('Disconnect desktop')),
                ),
            ],
          ),
          const SizedBox(height: 8),
        ] else ...[
          Row(
            children: [
              Expanded(
                child: TextField(
                  key: const ValueKey('zotero-api-key'),
                  controller: _key,
                  enabled: !_busy && widget.transport != null,
                  obscureText: true,
                  autocorrect: false,
                  enableSuggestions: false,
                  decoration: InputDecoration(
                    labelText: zt('Read-only Zotero API key'),
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  onSubmitted: (_) {
                    if (!_busy && widget.transport != null) _connect();
                  },
                ),
              ),
              const SizedBox(width: 8),
              FilledButton(
                onPressed: _busy || widget.transport == null ? null : _connect,
                child: Text(zt('Connect')),
              ),
            ],
          ),
          Wrap(
            spacing: 10,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              TextButton(
                onPressed: () => launchUrl(
                  Uri.parse('https://www.zotero.org/settings/keys/new'),
                  mode: LaunchMode.externalApplication,
                ),
                child: Text(zt('Create a read-only key')),
              ),
              if (widget.persistApiKey != null)
                Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Checkbox(
                      value: _session.rememberKey,
                      onChanged: _busy
                          ? null
                          : (value) => _remember(value ?? false),
                    ),
                    Text(zt('Remember key when connecting')),
                  ],
                ),
              if (_session.apiKey != null)
                TextButton(
                  onPressed: _busy ? null : _disconnect,
                  child: Text(zt('Disconnect & forget')),
                ),
            ],
          ),
        ],
        if (!_useLocal && widget.transport == null)
          Text(
            zt(
              'Online access is unavailable in this host. Import CSL JSON to work offline.',
            ),
          ),
        if ((_useLocal && _client != null) ||
            _identity != null ||
            _groups.isNotEmpty)
          Row(
            children: [
              Expanded(
                child: DropdownButtonFormField<ZoteroLibrary>(
                  key: ValueKey('library-${_session.library}'),
                  initialValue: _libraryOptions().containsKey(_session.library)
                      ? _session.library
                      : null,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText: zt('Library'),
                    isDense: true,
                  ),
                  items: _libraryOptions().entries
                      .map(
                        (entry) => DropdownMenuItem(
                          value: entry.key,
                          child: Text(
                            entry.value,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      )
                      .toList(),
                  onChanged: _busy
                      ? null
                      : (library) {
                          if (library != null) {
                            _run(() async {
                              _session.library = library;
                              await _loadLibrary();
                            });
                          }
                        },
                ),
              ),
              if (_moreGroups != null)
                TextButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          final page = await _client!.groups(
                            _useLocal ? 0 : _identity!.userId,
                            start: _moreGroups!,
                          );
                          if (mounted) {
                            setState(() {
                              _groups.addAll(page.items);
                              _moreGroups = page.nextStart;
                            });
                          }
                        }),
                  child: Text(zt('More groups')),
                ),
            ],
          ),
        if (!_useLocal)
          ExpansionTile(
            tilePadding: EdgeInsets.zero,
            title: Text(
              zt('Open a library by ID'),
              style: TextStyle(fontSize: 13),
            ),
            children: [
              Wrap(
                spacing: 10,
                runSpacing: 6,
                crossAxisAlignment: WrapCrossAlignment.center,
                children: [
                  DropdownButton<bool>(
                    value: _publicGroup,
                    items: [
                      DropdownMenuItem(value: true, child: Text(zt('Group'))),
                      DropdownMenuItem(value: false, child: Text(zt('User'))),
                    ],
                    onChanged: _busy
                        ? null
                        : (value) => setState(() => _publicGroup = value!),
                  ),
                  SizedBox(
                    width: 160,
                    child: TextField(
                      controller: _libraryId,
                      enabled: !_busy,
                      keyboardType: TextInputType.number,
                      decoration: InputDecoration(
                        labelText: zt('Numeric library ID'),
                        isDense: true,
                      ),
                    ),
                  ),
                  OutlinedButton(
                    onPressed: _busy || widget.transport == null
                        ? null
                        : _openPublic,
                    child: Text(zt('Open library')),
                  ),
                ],
              ),
              Padding(
                padding: EdgeInsets.only(bottom: 8),
                child: Text(
                  zt(
                    'Public libraries work without a key. Private libraries need read access.',
                  ),
                  style: TextStyle(fontSize: 12),
                ),
              ),
            ],
          ),
        if (_session.library != null) ...[
          if (_useLocal) ...[
            Align(
              alignment: AlignmentDirectional.centerStart,
              child: Wrap(
                spacing: 8,
                children: [
                  ChoiceChip(
                    label: Text(zt('Collections')),
                    selected: !_savedSearchMode,
                    onSelected: _busy ? null : (_) => _showSavedSearches(false),
                  ),
                  ChoiceChip(
                    label: Text(zt('Saved searches')),
                    selected: _savedSearchMode,
                    onSelected: _busy ? null : (_) => _showSavedSearches(true),
                  ),
                ],
              ),
            ),
            const SizedBox(height: 4),
          ],
          if (_savedSearchMode)
            _savedSearchNavigation()
          else
            Row(
              children: [
                Expanded(
                  child: DropdownButtonFormField<String>(
                    key: ValueKey(
                      'collections-${_session.library}-$_collectionKey-${_collections.length}',
                    ),
                    initialValue: _collectionKey ?? '',
                    isExpanded: true,
                    decoration: InputDecoration(
                      labelText: zt('Collection'),
                      isDense: true,
                    ),
                    items: [
                      DropdownMenuItem(value: '', child: Text(zt('All items'))),
                      ..._collections.map(
                        (collection) => DropdownMenuItem(
                          value: collection.key,
                          child: Text(
                            collection.name,
                            overflow: TextOverflow.ellipsis,
                          ),
                        ),
                      ),
                    ],
                    onChanged: _busy
                        ? null
                        : (key) => _run(() async {
                            _collectionKey = key == '' ? null : key;
                            await _loadItems();
                          }),
                  ),
                ),
                if (_moreCollections != null)
                  TextButton(
                    onPressed: _busy ? null : () => _run(_loadMoreCollections),
                    child: Text(zt('More collections')),
                  ),
              ],
            ),
          const SizedBox(height: 8),
          Row(
            children: [
              Expanded(
                child: TextField(
                  controller: _search,
                  enabled:
                      !_busy && (!_savedSearchMode || _savedSearchKey != null),
                  decoration: InputDecoration(
                    labelText: _savedSearchMode
                        ? zt('Search within saved search')
                        : _searchMode == ZoteroSearchMode.everything
                        ? zt('Search references and full text')
                        : zt('Search title, creator, or year'),
                    isDense: true,
                    prefixIcon: const Icon(Icons.search),
                    suffixIcon: IconButton(
                      onPressed:
                          _busy || (_savedSearchMode && _savedSearchKey == null)
                          ? null
                          : () => _run(_loadItems),
                      tooltip: zt('Search'),
                      icon: const Icon(Icons.arrow_forward),
                    ),
                  ),
                  onSubmitted: (_) {
                    if (!_busy) _run(_loadItems);
                  },
                ),
              ),
              IconButton(
                key: const ValueKey('zotero-search-options'),
                tooltip: zt('Search options'),
                isSelected: _searchOptionsExpanded,
                onPressed: () => setState(
                  () => _searchOptionsExpanded = !_searchOptionsExpanded,
                ),
                icon: Badge(
                  isLabelVisible: _tags.isNotEmpty,
                  label: Text('${_tags.length}'),
                  child: const Icon(Icons.tune),
                ),
              ),
            ],
          ),
          if (_searchOptionsExpanded) _catalogSearchOptions(),
        ],
        Expanded(
          child: _page == null
              ? Center(
                  child: Text(
                    _session.library == null
                        ? zt('Connect a Zotero library to browse references.')
                        : _savedSearchMode && _savedSearchKey == null
                        ? zt('Choose a saved search to browse its references.')
                        : _busy
                        ? zt('Loading references…')
                        : zt(
                            'No references loaded. Choose a view or search again.',
                          ),
                  ),
                )
              : _page!.items.where((item) => item.isCitable).isEmpty
              ? Center(child: Text(zt('No citable references on this page.')))
              : ListView.builder(
                  itemCount: _page!.items.length,
                  itemBuilder: (context, index) {
                    final item = _page!.items[index];
                    if (!item.isCitable) return const SizedBox.shrink();
                    return Row(
                      children: [
                        Expanded(
                          child: CheckboxListTile(
                            value: _selected.containsKey(item.sourceId),
                            dense: true,
                            title: Text(
                              zoteroHtmlToPlainText(item.title),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            subtitle: Text(
                              [
                                item.creatorSummary,
                                item.year,
                                zt(item.itemType),
                                if (item.citationUri == null)
                                  zt('Embedded source only'),
                              ].where((text) => text.isNotEmpty).join(' · '),
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                            ),
                            onChanged: _busy
                                ? null
                                : (selected) =>
                                      _selectItem(item, selected ?? false),
                          ),
                        ),
                        IconButton(
                          key: ValueKey('zotero-details-${item.sourceId}'),
                          tooltip: zt('Reference details'),
                          onPressed: _busy
                              ? null
                              : () => _showItemDetails(item),
                          icon: const Icon(Icons.info_outline),
                        ),
                      ],
                    );
                  },
                ),
        ),
        if (_page != null)
          Row(
            mainAxisAlignment: MainAxisAlignment.spaceBetween,
            children: [
              Expanded(
                child: Text(
                  _page!.items.isEmpty
                      ? zt('0 references')
                      : _page!.totalResults == null
                      ? '${_page!.start + 1}–${_page!.start + _page!.items.length}'
                      : zt('{}–{} of {}', [
                          _page!.start + 1,
                          _page!.start + _page!.items.length,
                          _page!.totalResults!,
                        ]),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              Row(
                children: [
                  IconButton(
                    tooltip: zt('Previous page'),
                    onPressed: _busy || _page!.start == 0
                        ? null
                        : () => _run(
                            () => _loadItems(
                              start: max(0, _page!.start - _page!.limit),
                              useSubmittedQuery: true,
                            ),
                          ),
                    icon: const Icon(Icons.chevron_left),
                  ),
                  IconButton(
                    tooltip: zt('Next page'),
                    onPressed: _busy || !_page!.hasMore
                        ? null
                        : () => _run(
                            () => _loadItems(
                              start: _page!.nextStart!,
                              useSubmittedQuery: true,
                            ),
                          ),
                    icon: const Icon(Icons.chevron_right),
                  ),
                ],
              ),
            ],
          ),
        Wrap(
          spacing: 8,
          runSpacing: 4,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            Text(zt('{} selected', [_selected.length])),
            _reviewSelectionButton('zotero-review-library-selection'),
            TextButton(
              onPressed: _busy || _selected.isEmpty
                  ? null
                  : () => setState(_selected.clear),
              child: Text(zt('Clear selection')),
            ),
            if (widget.localTransport != null)
              FilledButton(
                onPressed:
                    _busy ||
                        !_canEdit ||
                        _selected.isEmpty ||
                        _selected.values.any((item) => item.uris.isEmpty)
                    ? null
                    : () => _citeWithDesktop(
                        ZoteroCitingCommand.addEditCitation,
                        items: _selected.values.toList(),
                      ),
                child: Tooltip(
                  message: zt(
                    'Insert selected sources using the document style. Zotero asks for a style when none has been selected.',
                  ),
                  child: Text(zt('Insert with Zotero…')),
                ),
              ),
            if (widget.localTransport != null)
              OutlinedButton.icon(
                onPressed: _busy || !_canEdit || _selected.isEmpty
                    ? null
                    : () => _compose(_selected.values.toList()),
                icon: const Icon(Icons.format_quote),
                label: Text(zt('Insert basic citation')),
              )
            else
              FilledButton.icon(
                onPressed: _busy || !_canEdit || _selected.isEmpty
                    ? null
                    : () => _compose(_selected.values.toList()),
                icon: const Icon(Icons.format_quote),
                label: Text(zt('Insert citation')),
              ),
            PopupMenuButton<_ZoteroSelectionExport>(
              enabled: !_busy && _selected.isNotEmpty,
              tooltip: zt('Copy selected references'),
              onSelected: (choice) {
                final format = choice.format;
                if (format == null) {
                  _copyStoredSelection();
                } else {
                  _copySources(format: format);
                }
              },
              itemBuilder: (_) => [
                PopupMenuItem(
                  value: _ZoteroSelectionExport.stored(),
                  child: Text(zt('Copy stored CSL JSON')),
                ),
                const PopupMenuDivider(),
                for (final format in ZoteroExportFormat.values)
                  PopupMenuItem(
                    value: _ZoteroSelectionExport.connected(format),
                    child: Text(zt('Copy {}', [format.name])),
                  ),
              ],
              child: Padding(
                padding: EdgeInsets.all(10),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Flexible(child: Text(zt('Export selected'))),
                    const Icon(Icons.arrow_drop_down),
                  ],
                ),
              ),
            ),
          ],
        ),
      ],
    ),
  );

  Map<ZoteroLibrary, String> _libraryOptions() => {
    if (_useLocal && _client != null)
      ZoteroLibrary.localUser(): 'My library (desktop)',
    if (_identity?.canReadPersonalLibrary == true)
      ZoteroLibrary.user(_identity!.userId): 'My library',
    for (final group in _groups) group.library: group.name,
  };

  Widget _documentTab() {
    final fields = _initialFields ?? _controller.zoteroFields;
    _initialFields = null;
    final current = _controller.findZoteroFieldAtCaret(fields: fields);
    // The field list already parsed every citation for this build. Reuse it
    // for action availability instead of rescanning the entire document for
    // each button, including while the Library tab is visible.
    final hasDocumentItems = fields.any(
      (field) => field.citation?.items.isNotEmpty ?? false,
    );
    return Padding(
      padding: const EdgeInsets.all(16),
      child: CustomScrollView(
        slivers: [
          SliverToBoxAdapter(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                if (current != null) _currentFieldTools(current),
                if (widget.localTransport != null) _desktopTools(),
                Text(
                  zt(
                    'Citation fields retain source data in DOCX. Basic author–year text supports offline work; Zotero-formatted bibliographies use your selected style.',
                  ),
                ),
                const SizedBox(height: 10),
                Row(
                  children: [
                    Expanded(
                      child: TextField(
                        controller: _style,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: zt('Preview / export style ID'),
                          hintText: 'apa',
                          isDense: true,
                        ),
                      ),
                    ),
                    const SizedBox(width: 12),
                    SizedBox(
                      width: 110,
                      child: TextField(
                        controller: _locale,
                        enabled: !_busy,
                        decoration: InputDecoration(
                          labelText: zt('Locale'),
                          hintText: 'en-US',
                          isDense: true,
                        ),
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 10),
                Wrap(
                  spacing: 8,
                  runSpacing: 6,
                  children: [
                    OutlinedButton.icon(
                      key: const ValueKey('zotero-cited-references'),
                      onPressed: _busy || !hasDocumentItems
                          ? null
                          : _showDocumentSources,
                      icon: const Icon(Icons.library_books_outlined),
                      label: Text(zt('Cited references…')),
                    ),
                    FilledButton(
                      onPressed:
                          _busy ||
                              !_canEdit ||
                              !hasDocumentItems ||
                              _client == null
                          ? null
                          : () => _bibliography(online: true),
                      child: Text(zt('Zotero bibliography')),
                    ),
                    OutlinedButton(
                      onPressed: _busy || !_canEdit || !hasDocumentItems
                          ? null
                          : () => _bibliography(online: false),
                      child: Text(zt('Basic bibliography')),
                    ),
                    OutlinedButton(
                      onPressed: _busy || !_canEdit || _client == null
                          ? null
                          : _refresh,
                      child: Text(zt('Refresh basic citations')),
                    ),
                    TextButton(
                      onPressed: _busy || !hasDocumentItems
                          ? null
                          : () => _copySources(),
                      child: Text(zt('Copy embedded CSL JSON')),
                    ),
                    OutlinedButton.icon(
                      key: const ValueKey('zotero-unlink-all'),
                      onPressed: _busy || !_canEdit || fields.isEmpty
                          ? null
                          : _unlinkAll,
                      icon: const Icon(Icons.link_off),
                      label: Text(zt('Unlink all citations…')),
                    ),
                  ],
                ),
                if (_selected.isNotEmpty) ...[
                  const SizedBox(height: 10),
                  Text(zt('{} selected across all tabs', [_selected.length])),
                  Wrap(
                    spacing: 8,
                    runSpacing: 6,
                    children: [
                      _reviewSelectionButton(
                        'zotero-review-document-selection',
                      ),
                      TextButton.icon(
                        key: const ValueKey('zotero-copy-document-selection'),
                        onPressed: _busy ? null : _copyStoredSelection,
                        icon: const Icon(Icons.copy),
                        label: Text(zt('Copy stored CSL JSON')),
                      ),
                      if (widget.localTransport != null)
                        FilledButton(
                          key: const ValueKey(
                            'zotero-cite-document-selection-native',
                          ),
                          onPressed:
                              _busy ||
                                  !_canEdit ||
                                  _selected.values.any(
                                    (item) => item.uris.isEmpty,
                                  )
                              ? null
                              : () => _citeWithDesktop(
                                  ZoteroCitingCommand.addEditCitation,
                                  items: _selected.values.toList(),
                                ),
                          child: Text(zt('Insert with Zotero…')),
                        ),
                      OutlinedButton(
                        key: const ValueKey('zotero-cite-document-selection'),
                        onPressed: _busy || !_canEdit
                            ? null
                            : () => _compose(_selected.values.toList()),
                        child: Text(zt('Review and insert citation…')),
                      ),
                    ],
                  ),
                ],
                Padding(
                  padding: EdgeInsets.symmetric(vertical: 8),
                  child: Text(
                    zt(
                      'Basic refresh updates only citations created with basic author–year format. Desktop citation tools process the document using Zotero’s selected CSL style; preview/export settings above are separate.',
                    ),
                    style: TextStyle(fontSize: 12),
                  ),
                ),
              ],
            ),
          ),
          if (fields.isEmpty)
            SliverFillRemaining(
              hasScrollBody: false,
              child: Center(
                child: Text(zt('No Zotero fields in this document.')),
              ),
            )
          else
            SliverList.separated(
              itemCount: fields.length,
              separatorBuilder: (_, _) => const Divider(height: 1),
              itemBuilder: (context, index) {
                final field = fields[index];
                final citation = field.citation;
                final nativeResult = _controller.canEditZoteroFieldNatively(
                  field,
                );
                return ListTile(
                  title: Text(
                    field.cachedText.isEmpty
                        ? zt('(Empty cached text)')
                        : field.cachedText,
                    maxLines: 3,
                    overflow: TextOverflow.ellipsis,
                  ),
                  subtitle: Text(
                    [
                      zt(field.kind.name),
                      if (!field.isValid) zt('damaged reference metadata'),
                      if (!nativeResult) zt('preserved, read-only structure'),
                      if (citation != null)
                        zt('{} source(s)', [citation.items.length]),
                    ].join(' · '),
                  ),
                  trailing: PopupMenuButton<String>(
                    key: ValueKey('zotero-reference-actions-$index'),
                    enabled:
                        !_busy &&
                        !_controller.isDisposed &&
                        (field.isValid || nativeResult),
                    tooltip: zt('Reference actions'),
                    onSelected: (action) {
                      if (action == 'reveal') {
                        Navigator.of(context).pop(field);
                      }
                      if (action == 'native') {
                        _citeWithDesktop(
                          field.kind == ZoteroFieldKind.citation
                              ? ZoteroCitingCommand.addEditCitation
                              : ZoteroCitingCommand.addEditBibliography,
                          field: field,
                        );
                      }
                      if (action == 'edit') {
                        _compose(citation!.items, field: field);
                      }
                      if (action == 'basic') {
                        _bibliography(online: false, field: field);
                      }
                      if (action == 'online') {
                        _bibliography(online: true, field: field);
                      }
                      if (action == 'unlink') {
                        _unlinkField(field);
                      }
                    },
                    itemBuilder: (_) => [
                      PopupMenuItem(
                        value: 'reveal',
                        enabled: _controller.canRevealZoteroField(field),
                        child: Text(zt('Go to reference')),
                      ),
                      if (_canEdit &&
                          widget.localTransport != null &&
                          nativeResult)
                        PopupMenuItem(
                          value: 'native',
                          child: Text(
                            field.isValid
                                ? zt('Edit in Zotero…')
                                : zt('Repair in Zotero…'),
                          ),
                        ),
                      if (_canEdit && citation != null && field.canEdit)
                        PopupMenuItem(
                          value: 'edit',
                          child: Text(zt('Edit citation')),
                        ),
                      if (_canEdit &&
                          field.kind == ZoteroFieldKind.bibliography &&
                          field.canEdit) ...[
                        PopupMenuItem(
                          value: 'basic',
                          child: Text(zt('Update basic bibliography')),
                        ),
                        if (_client != null)
                          PopupMenuItem(
                            value: 'online',
                            child: Text(zt('Update Zotero bibliography')),
                          ),
                      ],
                      if (_canEdit &&
                          !field.locked &&
                          !field.nested &&
                          (field.isValid || nativeResult))
                        PopupMenuItem(
                          value: 'unlink',
                          child: Text(zt('Convert to text (undoable)')),
                        ),
                    ],
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  Widget _currentFieldTools(WmlZoteroField field) => Card(
    key: const ValueKey('zotero-current-field'),
    child: Padding(
      padding: const EdgeInsets.all(12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Text(
            field.kind == ZoteroFieldKind.citation
                ? zt('Citation at the caret')
                : zt('Bibliography at the caret'),
            style: const TextStyle(fontWeight: FontWeight.bold),
          ),
          if (!field.isValid) ...[
            const SizedBox(height: 8),
            Text(
              _controller.canEditZoteroFieldNatively(field)
                  ? zt(
                      'Stored reference metadata is damaged. Repair it with Zotero or convert this reference to keep its visible text.',
                    )
                  : zt(
                      'This damaged reference has a structure that cannot be repaired safely here. Its original text and metadata are preserved.',
                    ),
              key: const ValueKey('zotero-current-field-damaged'),
            ),
          ],
          if (_controller.canEditZoteroFieldNatively(field)) ...[
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              runSpacing: 6,
              children: [
                if (widget.localTransport != null)
                  FilledButton(
                    key: const ValueKey('zotero-edit-current-native'),
                    onPressed: _busy || !_canEdit
                        ? null
                        : () => _citeWithDesktop(
                            field.kind == ZoteroFieldKind.citation
                                ? ZoteroCitingCommand.addEditCitation
                                : ZoteroCitingCommand.addEditBibliography,
                            field: field,
                          ),
                    child: Text(
                      field.isValid
                          ? zt('Edit current reference in Zotero…')
                          : zt('Repair current reference in Zotero…'),
                    ),
                  ),
                if (field.citation != null && field.canEdit)
                  OutlinedButton(
                    key: const ValueKey('zotero-edit-current'),
                    onPressed: _busy || !_canEdit
                        ? null
                        : () => _compose(field.citation!.items, field: field),
                    child: Text(zt('Edit current citation…')),
                  ),
                if (!field.isValid)
                  OutlinedButton(
                    key: const ValueKey('zotero-unlink-current-damaged'),
                    onPressed: _busy || !_canEdit
                        ? null
                        : () => _unlinkField(field),
                    child: Text(zt('Convert to text…')),
                  ),
              ],
            ),
          ],
        ],
      ),
    ),
  );

  void _filterImportedReferences({bool clear = false}) {
    setState(() {
      if (clear) _importSearch.clear();
    });
    if (_importResultsScroll.hasClients) _importResultsScroll.jumpTo(0);
  }

  void _loadReferences(List<ZoteroCitationItem> items) {
    final references = [
      for (final (index, item) in items.indexed)
        ZoteroImportedReference(index: index, item: item),
    ];
    setState(() {
      _selected.removeWhere((key, _) => key.startsWith('import:'));
      _imported
        ..clear()
        ..addAll(references);
      _importSearch.clear();
      _notice = zt('{} references loaded. Search or choose sources below.', [
        items.length,
      ]);
    });
    if (_importResultsScroll.hasClients) _importResultsScroll.jumpTo(0);
  }

  Future<void> _openPortableLibrary() => _run(() async {
    final document = _controller.document;
    bool current() =>
        mounted &&
        !_controller.isDisposed &&
        (widget.isCurrent?.call() ?? true) &&
        identical(document, _controller.document);
    final library = await (_session.pickPortableLibrary ?? pickZoteroArchive)();
    if (!mounted || library == null || !current()) return;
    final options = library.collectionChoices;
    final key = await showDialog<String>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(zt('Choose references')),
        content: SizedBox(
          width: 440,
          height: 320,
          child: ListView.builder(
            itemCount: options.length,
            itemBuilder: (context, index) {
              final choice = options[index];
              final enabled = choice.count > 0 && choice.count <= 500;
              return ListTile(
                key: ValueKey('zotero-zip-${choice.key}'),
                title: Text(choice.key.isEmpty ? zt(choice.name) : choice.name),
                subtitle: Text(
                  [
                    if (choice.key.isNotEmpty) choice.key,
                    if (choice.count > 500)
                      zt('Select up to 500 records with the CLI first'),
                  ].join(' · '),
                ),
                trailing: Text('${choice.count}'),
                enabled: enabled,
                onTap: enabled
                    ? () => Navigator.pop(context, choice.key)
                    : null,
              );
            },
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(zt('Cancel')),
          ),
        ],
      ),
    );
    if (!current() || key == null) return;
    final refs = library.citations(collection: key.isEmpty ? null : key);
    _loadReferences(zoteroImportCslJson(jsonEncode(refs)));
  });

  Future<void> _manageLibrary(Future<String> Function(List<String>) run) =>
      _run(() async {
        final document = _controller.document;
        final csl = await _showReview<String>(
          (context) => ZoteroTransferDialog(run: run, browse: browseZoteroPath),
          barrierDismissible: false,
        );
        if (!mounted ||
            csl == null ||
            _controller.isDisposed ||
            !(widget.isCurrent?.call() ?? true) ||
            !identical(document, _controller.document)) {
          return;
        }
        _loadReferences(zoteroImportCslJson(csl));
      });

  Future<void> _reconnectRestored() => _run(() async {
    _checkTarget();
    final document = _controller.document;
    bool current() =>
        mounted && _canEdit && identical(document, _controller.document);
    Future<bool> confirm(String body, String action) async =>
        await _showReview<bool>(
          (context) => AlertDialog(
            scrollable: true,
            title: Text(zt('Reconnect restored citations')),
            content: Text(body),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context, false),
                child: Text(zt('Cancel')),
              ),
              FilledButton(
                onPressed: () => Navigator.pop(context, true),
                child: Text(zt(action)),
              ),
            ],
          ),
        ) ==
        true;

    final pick = _session.pickPortableLibrary ?? pickZoteroArchive;
    if (!await confirm(
          zt(
            'Choose the ZIP used for restore. Only basic citations with matching original URIs can change.',
          ),
          'Choose original ZIP',
        ) ||
        !current()) {
      return;
    }
    final original = await pick();
    if (original == null || !current()) return;
    if (!await confirm(
          zt('Export the restored library to a new ZIP and choose it here.'),
          'Choose restored ZIP',
        ) ||
        !current()) {
      return;
    }
    final restored = await pick();
    if (restored == null || !current()) return;
    _checkTarget();
    final links = original.restoredCitationLinks(restored);
    final updates = <String, ZoteroCitation>{};
    final prior = <String, String>{};
    var skipped = 0;
    for (final field in _controller.zoteroFields) {
      final citation = field.citation;
      if (citation == null) continue;
      final next = field.canEdit
          ? zoteroRestoredCitation(citation, links)
          : null;
      if (next == null) {
        skipped++;
        continue;
      }
      updates[citation.citationId] = next;
      prior[citation.citationId] = citation.fieldInstruction;
    }
    if (updates.isEmpty) {
      throw const FormatException(
        'No complete basic citations matched both local libraries.',
      );
    }
    final source = Uri.parse(links.keys.first).pathSegments[2];
    final target = Uri.parse(
      links.values.first['id'] as String,
    ).pathSegments[2];
    if (!await confirm(
          zt(
            'Update {} citations from profile {} to {}? {} citations and all bibliographies will stay unchanged.',
            [updates.length, source, target, skipped],
          ),
          'Reconnect',
        ) ||
        !current()) {
      return;
    }
    _checkTarget();
    for (final field in _controller.zoteroFields) {
      final citation = field.citation;
      if (citation != null &&
          prior.containsKey(citation.citationId) &&
          prior[citation.citationId] != citation.fieldInstruction) {
        throw const FormatException(
          'The citations changed. Reopen the dialog and try again.',
        );
      }
    }
    _write(() => _controller.refreshZoteroCitations(updates));
  });

  Widget _importTab() {
    final visible = filterZoteroImportedReferences(
      _imported,
      _importSearch.text,
    );
    final outsideResults =
        _selected.length -
        visible
            .where((entry) => _selected.containsKey(entry.selectionKey))
            .length;
    final textScale = max(1.0, MediaQuery.textScalerOf(context).scale(14) / 14);
    return LayoutBuilder(
      builder: (context, constraints) => SingleChildScrollView(
        key: const ValueKey('zotero-import-scroll'),
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(
              zt(
                'Paste CSL JSON from Zotero or manifest.json from a CrispZotLib ZIP. This imports citation metadata only. Records without a Zotero item URI remain offline references.',
              ),
            ),
            const SizedBox(height: 12),
            SizedBox(
              height: max(160, min(300, constraints.maxHeight * 0.45)),
              child: TextField(
                key: const ValueKey('zotero-csl-import'),
                controller: _import,
                expands: true,
                minLines: null,
                textAlignVertical: TextAlignVertical.top,
                maxLines: null,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: zt('CSL JSON (up to 1 MB / 500 sources)'),
                  alignLabelWithHint: true,
                  border: OutlineInputBorder(),
                ),
              ),
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              crossAxisAlignment: WrapCrossAlignment.center,
              children: [
                OutlinedButton(
                  onPressed: _busy
                      ? null
                      : () => _run(() async {
                          _loadReferences(zoteroImportCslJson(_import.text));
                        }),
                  child: Text(zt('Load references')),
                ),
                OutlinedButton.icon(
                  key: const ValueKey('zotero-open-zip'),
                  onPressed: _busy ? null : _openPortableLibrary,
                  icon: const Icon(Icons.folder_open),
                  label: Text(zt('Open CrispZotLib ZIP')),
                ),
                if (_canEdit &&
                    !_isTransferDocument &&
                    _documentItems.isNotEmpty)
                  OutlinedButton.icon(
                    key: const ValueKey('zotero-reconnect-restored'),
                    onPressed: _busy ? null : _reconnectRestored,
                    icon: const Icon(Icons.link),
                    label: Text(zt('Reconnect restored citations')),
                  ),
                if (zoteroHost case final host?)
                  OutlinedButton.icon(
                    key: const ValueKey('zotero-manage-library'),
                    onPressed: _busy ? null : () => _manageLibrary(host),
                    icon: const Icon(Icons.drive_file_move_outline),
                    label: Text(zt('Manage Zotero libraries')),
                  ),
                _reviewSelectionButton('zotero-review-import-selection'),
                if (_selected.isNotEmpty)
                  TextButton.icon(
                    key: const ValueKey('zotero-copy-import-selection'),
                    onPressed: _busy ? null : _copyStoredSelection,
                    icon: const Icon(Icons.copy),
                    label: Text(zt('Copy stored CSL JSON')),
                  ),
              ],
            ),
            if (_imported.isNotEmpty) ...[
              const SizedBox(height: 8),
              TextField(
                key: const ValueKey('zotero-import-search'),
                controller: _importSearch,
                enabled: !_busy,
                decoration: InputDecoration(
                  labelText: zt('Search imported references'),
                  helperText: zt(
                    'Title, creator, year or DOI. All words must match.',
                  ),
                  helperMaxLines: 3,
                  isDense: true,
                  prefixIcon: const Icon(Icons.search),
                  suffixIcon: _importSearch.text.isEmpty
                      ? null
                      : IconButton(
                          key: const ValueKey('zotero-clear-import-search'),
                          tooltip: zt('Clear imported reference search'),
                          onPressed: _busy
                              ? null
                              : () => _filterImportedReferences(clear: true),
                          icon: const Icon(Icons.clear),
                        ),
                ),
                onChanged: (_) => _filterImportedReferences(),
              ),
              const SizedBox(height: 8),
              Text(
                [
                  zt('{} of {} shown', [visible.length, _imported.length]),
                  if (outsideResults == 0)
                    zt('{} selected', [_selected.length])
                  else
                    zt('{} selected ({} outside these results)', [
                      _selected.length,
                      outsideResults,
                    ]),
                ].join(' · '),
                key: const ValueKey('zotero-import-result-count'),
              ),
              const SizedBox(height: 4),
              SizedBox(
                height: 160 * textScale,
                child: visible.isEmpty
                    ? Center(
                        child: Text(
                          zt('No imported references match this search.'),
                          key: ValueKey('zotero-import-no-matches'),
                        ),
                      )
                    : ListView.builder(
                        key: const ValueKey('zotero-import-results'),
                        controller: _importResultsScroll,
                        itemCount: visible.length,
                        itemBuilder: (context, index) {
                          final entry = visible[index];
                          final key = entry.selectionKey;
                          return Row(
                            children: [
                              Expanded(
                                child: CheckboxListTile(
                                  key: ValueKey(key),
                                  dense: true,
                                  value: _selected.containsKey(key),
                                  title: Text(
                                    entry.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                  ),
                                  subtitle: entry.subtitle.isEmpty
                                      ? null
                                      : Text(
                                          entry.subtitle,
                                          maxLines: 2,
                                          overflow: TextOverflow.ellipsis,
                                        ),
                                  onChanged: _busy
                                      ? null
                                      : (value) => setState(() {
                                          _error = null;
                                          if (value == false) {
                                            _selected.remove(key);
                                          } else if (_selected.length < 20) {
                                            _selected[key] = entry.item;
                                          } else {
                                            _error = zt(
                                              'Select at most 20 sources per citation.',
                                            );
                                          }
                                        }),
                                ),
                              ),
                              IconButton(
                                key: ValueKey('zotero-import-details-$key'),
                                tooltip: zt('Stored reference details'),
                                onPressed: _busy
                                    ? null
                                    : () => _showStoredReferenceDetails(
                                        entry.item,
                                      ),
                                icon: const Icon(Icons.info_outline),
                              ),
                            ],
                          );
                        },
                      ),
              ),
            ],
            FilledButton(
              onPressed: _busy || !_canEdit || _selected.isEmpty
                  ? null
                  : () => _compose(_selected.values.toList()),
              child: Text(
                zt('Insert {} selected source(s)', [_selected.length]),
              ),
            ),
          ],
        ),
      ),
    );
  }
}

class _BibliographyReview extends StatefulWidget {
  const _BibliographyReview({
    required this.title,
    required this.initial,
    this.formattedText,
  });

  final String title;
  final String initial;
  final ZoteroFormattedText? formattedText;

  @override
  State<_BibliographyReview> createState() => _BibliographyReviewState();
}

class _BibliographyReviewState extends State<_BibliographyReview> {
  late final TextEditingController _text;
  late bool _keepFormatting;

  @override
  void initState() {
    super.initState();
    _text = TextEditingController(text: widget.initial);
    _keepFormatting = widget.formattedText != null;
  }

  @override
  void dispose() {
    _text.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final formatted = widget.formattedText;
    return AlertDialog(
      title: Text(widget.title),
      scrollable: true,
      content: SizedBox(
        width: 620,
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            if (formatted != null) ...[
              CheckboxListTile(
                key: const ValueKey('zotero-keep-formatting'),
                contentPadding: EdgeInsets.zero,
                title: Text(zt('Keep Zotero formatting')),
                subtitle: Text(
                  zt('Turn off to edit the bibliography as plain text.'),
                ),
                value: _keepFormatting,
                onChanged: (value) => setState(() => _keepFormatting = value!),
              ),
              if (_keepFormatting && formatted.unsupportedFormatting.isNotEmpty)
                Padding(
                  padding: const EdgeInsets.only(bottom: 12),
                  child: Text(
                    zt('Some source formatting is simplified: {}.', [
                      formatted.unsupportedFormatting.map(zt).join(', '),
                    ]),
                  ),
                ),
            ],
            if (_keepFormatting && formatted != null)
              ConstrainedBox(
                constraints: BoxConstraints(
                  maxHeight: max(120, MediaQuery.sizeOf(context).height * 0.45),
                ),
                child: SingleChildScrollView(
                  child: _ZoteroFormattedPreview(formatted: formatted),
                ),
              )
            else
              TextField(
                key: const ValueKey('zotero-bibliography-text'),
                controller: _text,
                minLines: 3,
                maxLines: 10,
                decoration: InputDecoration(
                  labelText: zt('Review before inserting'),
                ),
              ),
          ],
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: Text(zt('Cancel')),
        ),
        FilledButton(
          onPressed: () {
            final result = _keepFormatting ? formatted : null;
            final text = result?.plainText ?? _text.text;
            if (text.trim().isNotEmpty) {
              Navigator.pop(context, (text: text, formattedText: result));
            }
          },
          child: Text(zt('Use bibliography')),
        ),
      ],
    );
  }
}

/// Only the inert span model reaches Flutter. No HTML widget or external
/// resource is involved in the preview.
class _ZoteroFormattedPreview extends StatelessWidget {
  const _ZoteroFormattedPreview({required this.formatted});

  final ZoteroFormattedText formatted;

  @override
  Widget build(BuildContext context) {
    final base = DefaultTextStyle.of(context).style;
    final size = base.fontSize ?? 14;
    return Text.rich(
      TextSpan(
        children: [
          for (final span in formatted.spans) _previewSpan(span, base, size),
        ],
      ),
      key: const ValueKey('zotero-formatted-preview'),
      semanticsLabel: formatted.plainText,
    );
  }

  InlineSpan _previewSpan(ZoteroTextSpan span, TextStyle base, double size) {
    final style = base.copyWith(
      color: span.color == null
          ? null
          : Color(0xff000000 | int.parse(span.color!, radix: 16)),
      backgroundColor: span.highlight == null
          ? null
          : span.highlight == 'none'
          ? Colors.transparent
          : Color(0xff000000 | int.parse(span.highlight!, radix: 16)),
      fontWeight: span.bold ? FontWeight.bold : FontWeight.normal,
      fontStyle: span.italic ? FontStyle.italic : FontStyle.normal,
      decoration: TextDecoration.combine([
        if (span.underline) TextDecoration.underline,
        if (span.strike) TextDecoration.lineThrough,
      ]),
    );
    TextSpan content(double scale) => span.smallCaps
        ? TextSpan(
            style: style,
            children: [
              for (final segment in WordSmallCaps.segments(span.text))
                TextSpan(
                  text: segment.text,
                  style: style.copyWith(fontSize: size * scale * segment.scale),
                ),
            ],
          )
        : TextSpan(
            text: span.text,
            style: style.copyWith(fontSize: size * scale),
          );
    if (span.verticalAlign == WmlVertAlign.baseline) {
      return content(1);
    }
    return WidgetSpan(
      alignment: PlaceholderAlignment.baseline,
      baseline: TextBaseline.alphabetic,
      child: Transform.translate(
        offset: Offset(
          0,
          span.verticalAlign == WmlVertAlign.superscript
              ? -size * 0.35
              : size * 0.14,
        ),
        child: Text.rich(content(0.65)),
      ),
    );
  }
}
