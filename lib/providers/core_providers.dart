// lib/providers/core_providers.dart
//
// Base dependencies injected via ProviderScope overrides in main.dart.

import 'dart:ui' show Locale;

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:shared_preferences/shared_preferences.dart';

import '../models/panel_side.dart';
import '../services/app_bundle_integrity.dart';
import '../services/audit_service.dart';
import '../services/date_format_preference.dart';
import '../services/directory_cache_service.dart';
import 'panel_cache_provider.dart';
import '../services/file_cache_service.dart';
import '../services/local_file_service.dart';
import '../services/thumbnail_service.dart';
import '../services/theme_service.dart';
import '../services/proxy_service.dart';
import '../services/secure_storage_service.dart';
import '../utils/formatters.dart';

/// Platform secure storage — overridden in main.dart with the real instance.
final secureStorageProvider = Provider<SecureStorage>((ref) {
  throw UnimplementedError('secureStorageProvider must be overridden');
});

/// Platform-specific config path — overridden in main.dart.
final configPathProvider = Provider<String>((ref) {
  throw UnimplementedError('configPathProvider must be overridden');
});

/// Singleton local file service.
final localFileServiceProvider = Provider<LocalFileService>((ref) {
  return LocalFileService();
});

/// Whether macOS can still verify this process's code on disk. Folder grants
/// and the folder picker stop working once the bundle is deleted or replaced.
final appBundleIntegrityProvider = Provider<AppBundleIntegrity>(
  (ref) => AppBundleIntegrity.current(),
);

/// In-memory directory listing cache for instant source switching.
final directoryCacheProvider = Provider<DirectoryCacheService>((ref) {
  return DirectoryCacheService(
    maxItems: ref.watch(panelCacheSettingsProvider).maxItems,
  );
});

/// User-selected locale override (null = use system locale).
///
/// The choice is persisted so it survives app restarts and updates. Keeping
/// this in Riverpod lets the whole MaterialApp rebuild immediately.
final localeProvider = StateNotifierProvider<LocaleNotifier, Locale?>(
  (ref) => LocaleNotifier(),
);

class LocaleNotifier extends StateNotifier<Locale?> {
  LocaleNotifier({Locale? initialLocale, bool load = true})
    : super(initialLocale) {
    if (load) _load();
  }

  static const _prefsKey = 'app_locale';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final code = prefs.getString(_prefsKey);
      if (code == null || code == 'system' || code.isEmpty) return;
      final parts = code.split(RegExp(r'[-_]'));
      state = Locale(parts.first, parts.length > 1 ? parts[1] : null);
    } catch (_) {
      // A missing/broken preference simply means "system default".
    }
  }

  Future<void> setLocale(Locale? locale) async {
    state = locale;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
        _prefsKey,
        locale == null ? 'system' : locale.toLanguageTag(),
      );
    } catch (_) {
      // The in-memory selection still applies for this session.
    }
  }
}

/// Application theme state. Riverpod is the sole ownership boundary.
final themeProvider = ChangeNotifierProvider<ThemeService>(
  (ref) => ThemeService(),
);

/// Which panel is active (Local / Remote).
final activePanelProvider = StateProvider<PanelSide>((ref) => PanelSide.local);

/// Whether the preview pane is visible.
final showPreviewProvider = StateProvider<bool>((ref) => false);

/// Whether to show dual panels (true) or single panel (false).
final showDualPanelProvider = StateProvider<bool>((ref) => true);

/// Whether the tree sidebar is visible.
final showTreeSidebarProvider = StateProvider<bool>((ref) => false);

/// Show the selection action bar inside the panel (touch/tablet mode).
/// Default false: DC-mode uses status bar + F-keys + keyboard shortcuts only.
final showSelectionBarProvider = StateProvider<bool>((ref) => false);

/// Panel split ratio (0.0–1.0, left panel share).
final panelSplitRatioProvider = StateProvider<double>((ref) => 0.5);

/// File view mode per panel.
enum ViewMode { list, grid, column, tiles, gallery }

extension ViewModeCycle on ViewMode {
  ViewMode get next => switch (this) {
    ViewMode.list => ViewMode.grid,
    ViewMode.grid => ViewMode.tiles,
    ViewMode.tiles => ViewMode.gallery,
    ViewMode.gallery => ViewMode.column,
    ViewMode.column => ViewMode.list,
  };
}

/// Persist the visual layout per panel without resetting navigation/selection.
class FileViewModeController extends StateController<ViewMode> {
  FileViewModeController(this.side) : super(ViewMode.list) {
    _load();
  }
  final PanelSide side;
  int _changes = 0;
  Future<void> _tail = Future.value();
  String get _key => 'file_layout_${side.name}_v1';

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final saved = prefs.getString(_key);
      if (mounted && _changes == 0) {
        super.state = ViewMode.values.firstWhere(
          (mode) => mode.name == saved,
          orElse: () => ViewMode.list,
        );
      }
    } catch (_) {
      /* Keep the usable default if storage is unavailable. */
    }
  }

  @override
  set state(ViewMode value) {
    _changes++;
    super.state = value;
    _tail = _tail
        .then((_) async {
          final prefs = await SharedPreferences.getInstance();
          await prefs.setString(_key, value.name);
        })
        .catchError((Object _) {});
  }
}

final localViewModeProvider =
    StateNotifierProvider<FileViewModeController, ViewMode>(
      (ref) => FileViewModeController(PanelSide.local),
    );
final remoteViewModeProvider =
    StateNotifierProvider<FileViewModeController, ViewMode>(
      (ref) => FileViewModeController(PanelSide.remote),
    );

/// Proxy service — overridden in main.dart with the loaded instance.
final proxyServiceProvider = Provider<ProxyService>((ref) {
  return ProxyService(); // Default: no proxy
});

/// File cache service — overridden in main.dart with initialized instance.
final fileCacheProvider = Provider<FileCacheService>((ref) {
  return FileCacheService();
});

/// Thumbnail service — overridden in main.dart with initialized instance.
final thumbnailServiceProvider = Provider<ThumbnailService>((ref) {
  return ThumbnailService();
});

/// Audit service — overridden in main.dart with initialized instance.
final auditServiceProvider = Provider<AuditService>((ref) {
  return AuditService();
});

// ---------------------------------------------------------------------------
// Layout Presets
// ---------------------------------------------------------------------------

/// Available layout presets.
enum LayoutPreset {
  /// Two-panel Commander-style layout (default).
  commander,

  /// Single panel with tree sidebar always visible.
  explorer,

  /// Single panel, grid view forced.
  gallery,
}

// ---------------------------------------------------------------------------
// Font Settings
// ---------------------------------------------------------------------------

/// Configurable font size for file lists (default 13.0).
final fontSizeProvider = StateNotifierProvider<_FontSizeNotifier, double>(
  (ref) => _FontSizeNotifier(),
);

class _FontSizeNotifier extends StateNotifier<double> {
  _FontSizeNotifier() : super(13.0) {
    _load();
  }
  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final size = prefs.getDouble('font_size');
      if (size != null) state = size;
    } catch (e) {
      // Silently ignored
    }
  }

  Future<void> setSize(double size) async {
    state = size.clamp(10.0, 20.0);
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setDouble('font_size', state);
    } catch (e) {
      // Silently ignored
    }
  }
}

/// Configurable font family (default 'system', options: system, monospace, serif, sansSerif).
final fontFamilyProvider = StateNotifierProvider<_FontFamilyNotifier, String>(
  (ref) => _FontFamilyNotifier(),
);

class _FontFamilyNotifier extends StateNotifier<String> {
  _FontFamilyNotifier() : super('system') {
    _load();
  }
  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state = prefs.getString('font_family') ?? 'system';
    } catch (e) {
      // Silently ignored
    }
  }

  Future<void> setFamily(String family) async {
    state = family;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('font_family', state);
    } catch (e) {
      // Silently ignored
    }
  }
}

// ---------------------------------------------------------------------------
// Date/Time Format
// ---------------------------------------------------------------------------

/// Pattern used for dates in the file list (default [defaultDateTimePattern]).
///
/// The notifier mirrors the value into [DateTimeDisplay] so plain formatters
/// render dates with the user's choice.
final dateTimeFormatProvider =
    StateNotifierProvider<_DateTimeFormatNotifier, String>(
      (ref) => _DateTimeFormatNotifier(),
    );

class _DateTimeFormatNotifier extends StateNotifier<String> {
  _DateTimeFormatNotifier() : super(defaultDateTimePattern) {
    _load();
  }

  int _revision = 0;

  Future<void> _load() async {
    final pattern = await DateFormatPreference.read();
    if (!mounted || _revision > 0) return;
    DateTimeDisplay.pattern = pattern;
    state = pattern;
  }

  Future<void> setPattern(String pattern) async {
    final value = isValidDateTimePattern(pattern)
        ? pattern
        : defaultDateTimePattern;
    _revision++;
    DateTimeDisplay.pattern = value;
    state = value;
    await DateFormatPreference.write(value);
  }
}

// ---------------------------------------------------------------------------
// Privacy Score
// ---------------------------------------------------------------------------

/// Calculate privacy score for a provider (0-100).
/// E2E encrypted = 100, encrypted-at-rest = 70, encrypted-in-transit = 40, unencrypted = 10
int privacyScore(String providerName) {
  switch (providerName.toLowerCase()) {
    case 'filen':
      return 100; // E2E encrypted
    case 'internxt':
      return 100; // E2E encrypted
    case 's3':
      return 60; // encrypted-at-rest (optional SSE)
    case 'google drive':
    case 'gdrive':
      return 50; // encrypted-at-rest
    case 'onedrive':
      return 50; // encrypted-at-rest
    case 'dropbox':
      return 50; // encrypted-at-rest
    case 'pcloud':
      return 55; // crypto folder option
    case 'nextcloud':
      return 65; // self-hosted, E2E optional
    case 'sftp':
      return 70; // encrypted-in-transit, user controls server
    case 'webdav':
      return 40; // depends on HTTPS config
    case 'ftp':
      return 20; // plain text unless FTPS
    default:
      return 30;
  }
}

/// Privacy score label.
String privacyLabel(int score) {
  if (score >= 90) return 'Excellent';
  if (score >= 70) return 'Good';
  if (score >= 50) return 'Fair';
  if (score >= 30) return 'Low';
  return 'Poor';
}

// ---------------------------------------------------------------------------
// Security: Disable Screenshots (Mobile)
// ---------------------------------------------------------------------------

/// Whether to disable screenshots on mobile (opt-in).
final disableScreenshotsProvider =
    StateNotifierProvider<_DisableScreenshotsNotifier, bool>(
      (ref) => _DisableScreenshotsNotifier(),
    );

class _DisableScreenshotsNotifier extends StateNotifier<bool> {
  _DisableScreenshotsNotifier() : super(false) {
    _load();
  }
  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state = prefs.getBool('disable_screenshots') ?? false;
    } catch (e) {
      // Silently ignored
    }
  }

  Future<void> toggle() async {
    state = !state;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool('disable_screenshots', state);
    } catch (e) {
      // Silently ignored
    }
  }
}

// ---------------------------------------------------------------------------
// External Editor
// ---------------------------------------------------------------------------

const _preferExternalEditorKey = 'prefer_external_editor';

/// When true, "Edit" in the context menu defaults to opening with the system
/// editor instead of the built-in editor.
final preferExternalEditorProvider =
    StateNotifierProvider<PreferExternalEditorNotifier, bool>(
      (ref) => PreferExternalEditorNotifier(),
    );

class PreferExternalEditorNotifier extends StateNotifier<bool> {
  PreferExternalEditorNotifier() : super(false) {
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      state = prefs.getBool(_preferExternalEditorKey) ?? false;
    } catch (e) {
      // Silently ignored
    }
  }

  Future<void> toggle() => setValue(!state);

  Future<void> setValue(bool value) async {
    state = value;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_preferExternalEditorKey, value);
    } catch (e) {
      // Silently ignored
    }
  }
}

// ---------------------------------------------------------------------------

const _layoutPresetKey = 'layout_preset';

/// Currently selected layout preset. Persisted to SharedPreferences.
final layoutPresetProvider =
    StateNotifierProvider<LayoutPresetNotifier, LayoutPreset>(
      (ref) => LayoutPresetNotifier(),
    );

class LayoutPresetNotifier extends StateNotifier<LayoutPreset> {
  LayoutPresetNotifier() : super(LayoutPreset.commander) {
    _load();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final name = prefs.getString(_layoutPresetKey);
      if (name != null) {
        final preset = LayoutPreset.values.firstWhere(
          (p) => p.name == name,
          orElse: () => LayoutPreset.commander,
        );
        state = preset;
      }
    } catch (e) {
      // Silently ignored
    }
  }

  Future<void> setPreset(LayoutPreset preset) async {
    state = preset;
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(_layoutPresetKey, preset.name);
    } catch (e) {
      // Silently ignored
    }
  }
}
