import 'widgets/credential_content_gate.dart';
import 'providers/notification_provider.dart';
import 'widgets/app_scaffold_messenger.dart';
import 'widgets/dialog_escape_scope.dart';

// lib/main.dart
import 'package:flutter/material.dart';
import 'package:dart_pdf_editor_assets/dart_pdf_editor_assets.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import 'l10n/app_localizations.dart';
import 'l10n/web_vault_strings.dart';
import 'l10n/biometric_vault_strings.dart';
import 'l10n/settings_strings.dart';
import 'l10n/startup_failure_strings.dart';
import 'l10n/provider_operation_strings.dart';

import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter/foundation.dart'
    show kIsWeb, LicenseRegistry, LicenseEntryWithLineBreaks;
import 'package:crisp_storage/crisp_storage.dart' show smbLicense;
import 'package:cryptography/cryptography.dart' show Cryptography;
import 'package:cryptography_flutter/cryptography_flutter.dart';
import 'package:flutter/services.dart' show BrowserContextMenu;
import 'package:path_provider/path_provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:path/path.dart' as p;

import 'dart:io';
import 'dart:async';

import 'models/panel_side.dart';
import 'providers/providers.dart';
import 'screens/file_browser_screen.dart';
import 'services/windows_integration_service.dart';
import 'services/external_open_service.dart';
import 'services/cloud_storage_interface.dart';
import 'services/dropbox_config_service.dart';
import 'services/filen_config_service.dart';
import 'services/ftp_config_service.dart';
import 'services/gdrive_config_service.dart';
import 'services/internxt_flutter/secure_config_storage.dart';
import 'services/onedrive_config_service.dart';
import 'services/s3_config_service.dart';
import 'services/nextcloud_config_service.dart';
import 'services/pcloud_config_service.dart';
import 'services/sftp_config_service.dart';
import 'services/webdav_config_service.dart';
import 'services/smb_config_service.dart';
import 'services/azure_config_service.dart';
import 'services/b2_config_service.dart';
import 'services/app_lock_service.dart';
import 'services/audit_service.dart';
import 'services/background_sync_service.dart';
import 'services/cert_pinning_service.dart';
import 'services/crash_reporting_service.dart';
import 'services/date_format_preference.dart';
import 'services/file_cache_service.dart';
import 'services/log_service.dart';
import 'services/installation_identity.dart';
import 'services/locale_preference.dart';
import 'services/thumbnail_service.dart';
import 'services/proxy_service.dart';
import 'services/pdf_font_licenses.dart';
import 'services/platform_runtime_licenses.dart';
import 'services/app_legal_notices.dart';

import 'package:dart_pdf_printing/dart_pdf_printing.dart'
    show DartPdfPrintingLocalizations;

import 'services/terminal_licenses.dart';
import 'services/file_viewer_binary_license.dart';
import 'services/mesh_preview_license.dart';
import 'services/catalogue_licenses.dart';
import 'services/archive_lzfse_license.dart';
import 'services/file_viewer_lrc_license.dart';
import 'services/file_viewer_documents_license.dart';
import 'services/ebook_licenses.dart';
import 'services/legacy_doc_licenses.dart';
import 'services/office_proofing_licenses.dart';
import 'services/office_spacy.dart';
import 'services/secure_storage_service.dart';
import 'services/secure_storage_web.dart';
import 'services/biometric_vault_unlock.dart';
import 'services/secure_storage_file.dart';
import 'services/secure_storage_macos_keychain.dart';
import 'services/credential_storage_bootstrap.dart';
import 'services/credential_storage_diagnostics.dart';
import 'widgets/credential_storage_diagnostics.dart';
import 'services/credential_storage_config.dart';
import 'services/credential_storage_recovery.dart';
import 'services/credential_storage_first_setup.dart';
import 'services/credential_storage_first_setup_io.dart';
import 'widgets/credential_storage_setup.dart';
import 'widgets/lock_screen.dart';
import 'services/app_bundle_integrity.dart';
import 'services/media_video_backend.dart' show registerMediaVideoLicenses;
import 'utils/formatters.dart' show DateTimeDisplay;

/// Displays initialization failures without depending on app providers.
class StartupFailureApp extends StatelessWidget {
  const StartupFailureApp({
    super.key,
    required this.error,
    this.locale,
    this.onRetry,
    this.onRestoreStorageAccess,
    this.onChooseStorage,
  });

  final Object error;
  final Locale? locale;
  final VoidCallback? onRetry;
  final VoidCallback? onRestoreStorageAccess;

  /// Receives an explicit, confirmed choice of a different credential store.
  /// The caller persists it and retries startup with that store.
  final ValueChanged<CredentialStorageSetupResult>? onChooseStorage;

  Future<void> _chooseStorage(BuildContext context) async {
    final strings = StartupFailureStrings(context);
    final l10n = AppLocalizations.of(context)!;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: Text(strings.chooseAnotherStore),
        content: Text(strings.chooseAnotherStoreWarning),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: Text(l10n.cancel),
          ),
          FilledButton(
            key: const ValueKey('startup-choose-store-confirm'),
            onPressed: () => Navigator.pop(dialogContext, true),
            child: Text(strings.chooseAnotherStoreConfirm),
          ),
        ],
      ),
    );
    if (confirmed != true || !context.mounted) return;
    final result = await showCredentialStorageSetupDialog(
      context,
      applyNow: true,
    );
    if (result != null) {
      final callback = onChooseStorage;
      if (callback != null) {
        callback(result);
      } else {
        await _applyAlternativeCredentialStore(result);
      }
    }
  }

  String _message(BuildContext context) {
    final strings = StartupFailureStrings(context);
    if (error is CredentialStorageUnavailable) {
      return (error as CredentialStorageUnavailable).diagnostics?.summary ??
          strings.credentialStorageUnavailable;
    }
    if (error is CredentialStorageRecoveryException) {
      return (error as CredentialStorageRecoveryException).reason ==
              CredentialStorageRecoveryFailure.selectionChanged
          ? strings.credentialSelectionChanged
          : strings.credentialStorageUnavailable;
    }
    return localizedProviderError(context, error);
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    locale: locale,
    supportedLocales: AppLocalizations.supportedLocales,
    localizationsDelegates: AppLocalizations.localizationsDelegates,
    home: Builder(
      builder: (context) => Scaffold(
        body: Center(
          child: SingleChildScrollView(
            padding: const EdgeInsets.all(24),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 800),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    '${StartupFailureStrings(context).title}\n${_message(context)}',
                    style: const TextStyle(color: Colors.red, fontSize: 16),
                    textAlign: TextAlign.center,
                  ),
                  if (error is CredentialStorageUnavailable &&
                      (error as CredentialStorageUnavailable).diagnostics !=
                          null) ...[
                    const SizedBox(height: 16),
                    CredentialStorageDiagnosticsView(
                      diagnostics:
                          (error as CredentialStorageUnavailable).diagnostics!,
                    ),
                  ],
                  ...[
                    const SizedBox(height: 24),
                    ElevatedButton(
                      onPressed:
                          onRetry ??
                          () => unawaited(_restartCredentialProfile()),
                      child: Text(AppLocalizations.of(context)!.retry),
                    ),
                  ],
                  if (onRestoreStorageAccess != null) ...[
                    const SizedBox(height: 12),
                    Text(
                      StartupFailureStrings(context).restoreOriginalKeychain,
                      textAlign: TextAlign.center,
                    ),
                    const SizedBox(height: 8),
                    OutlinedButton(
                      onPressed: onRestoreStorageAccess,
                      child: Text(
                        StartupFailureStrings(context).restoreKeychainAccess,
                      ),
                    ),
                  ],
                  ...[
                    const SizedBox(height: 12),
                    OutlinedButton.icon(
                      key: const ValueKey('startup-choose-store'),
                      onPressed: () => _chooseStorage(context),
                      icon: const Icon(Icons.swap_horiz),
                      label: Text(
                        StartupFailureStrings(context).chooseAnotherStore,
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    ),
  );
}

Future<void> Function()? _restartCredentialSession;
bool _webSessionOnly = false;

final credentialRecoveryRestartProvider = Provider<Future<void> Function()>(
  (ref) => _restartCredentialProfile,
);

Future<void> _restartCredentialProfile() async {
  final restart = _restartCredentialSession;
  if (restart != null) return restart();
  return _startCrispCloud();
}

Future<void> _applyAlternativeCredentialStore(
  CredentialStorageSetupResult choice, {
  Future<void> Function()? restart,
}) async {
  try {
    if (kIsWeb && choice.mode == CredentialStorageMode.sessionOnly) {
      _webSessionOnly = true;
      await (restart ?? _restartCredentialProfile)();
      return;
    }
    _webSessionOnly = false;
    CredentialStorageSelection? previous;
    try {
      previous = await CredentialStorageConfig.readSelection();
    } catch (_) {}
    await CredentialStorageConfig.writeSelection(
      mode: choice.mode,
      customKeychainPath: choice.mode == CredentialStorageMode.systemKeychain
          ? choice.keychainPath
          : previous?.customKeychainPath,
      createFileVault:
          choice.mode == CredentialStorageMode.encryptedFile &&
          previous != null &&
          previous.mode != CredentialStorageMode.encryptedFile,
    );
    await (restart ?? _restartCredentialProfile)();
  } catch (error, stack) {
    runApp(
      StartupFailureApp(
        error: CredentialStorageUnavailable(
          diagnostics: CredentialStorageDiagnostics.capture(
            error,
            stack,
            operation:
                'Save the explicitly selected replacement credential store',
          ),
        ),
      ),
    );
  }
}

const _log = Log('Main');
const _appVersion = String.fromEnvironment(
  'APP_VERSION',
  defaultValue: '1.0.0',
);

Future<void> main([List<String> arguments = const []]) async {
  AppBundleIntegrity.recordLaunch();
  // Files passed on the command line (Windows/Linux "Open with", double-click
  // on a registered type) open once the file browser is shown.
  if (!kIsWeb && (Platform.isWindows || Platform.isLinux)) {
    ExternalOpenService.instance.addArguments(arguments);
  }
  if (!kIsWeb && Platform.isWindows) {
    // Appear under "Open with" (HKCU, no default changes, no admin rights).
    unawaited(
      WindowsIntegrationService().registerFileTypes(externalOpenExtensions),
    );
  }
  if (const bool.fromEnvironment(
        'CRISP_W7_INCLUDE_NATIVE_PROBE',
        defaultValue: false,
      ) &&
      Platform.environment['CRISP_W7_NATIVE_PROBE'] == '1') {
    WidgetsFlutterBinding.ensureInitialized();
    try {
      await runSignedSpacyNativeProbe();
      exit(0);
    } on Object catch (error, stack) {
      stderr.writeln(
        'W7 actual signed app native probe failed: $error\n$stack',
      );
      exit(1);
    }
  }
  await _startCrispCloud();
}

Future<void> _startCrispCloud() async {
  CrashReportingService? crashReporting;
  var applicationMounted = false;
  var backgroundServicesReady = false;
  late Future<void> Function() initialize;
  initialize = () async {
    final startupClock = Stopwatch()..start();
    final startupZone = Zone.current;
    _restartCredentialSession = () => startupZone.run(() async {
      runApp(
        const MaterialApp(
          home: Scaffold(body: Center(child: CircularProgressIndicator())),
        ),
      );
      await WidgetsBinding.instance.endOfFrame;
      applicationMounted = false;
      await initialize();
    });
    WidgetsFlutterBinding.ensureInitialized();
    // First-install evidence must precede all startup preference/log/cache
    // writes. An interrupted storage choice has not exposed a profile yet.
    final browserBackend = kIsWeb && !_webSessionOnly
        ? LocalStorageBackend()
        : null;
    final webSelection = browserBackend == null
        ? null
        : await _initializeWebVaultSelection(browserBackend);
    final firstSetup =
        !kIsWeb &&
        await CredentialStorageFirstSetup.capture(
          profileIsEmpty: (preferences) =>
              nativeCredentialProfileIsEmpty(setupPreferences: preferences),
        );
    final nativeStorage = kIsWeb
        ? null
        : await _initializeNativeSecureStorage(allowFirstSetup: firstSetup);
    final Future<void> Function()? consumeVaultCreation = kIsWeb
        ? (webSelection?.createFileVault == true
              ? () => CredentialStorageConfig.consumeFileVaultCreation(
                  expected: webSelection!,
                )
              : null)
        : nativeStorage?.consumeFileVaultCreation;
    if (!kIsWeb) await CredentialStorageFirstSetup.complete();
    await InstallationIdentityService.instance.initialize();
    registerBundledEditorAssets();
    registerAppLegalNotices();
    registerPdfFontLicenses();
    registerPlatformRuntimeLicenses();
    registerTerminalLicenses();
    registerFileViewerBinaryLicense();
    registerMeshPreviewLicense();
    registerCatalogueLicenses();
    registerArchiveLzfseLicense();
    registerFileViewerLrcLicense();
    registerFileViewerDocumentsLicenses();
    registerEbookLicenses();
    registerLegacyDocLicenses();
    registerOfficeProofingLicenses();
    registerMediaVideoLicenses();
    LicenseRegistry.addLicense(
      () => Stream.value(
        const LicenseEntryWithLineBreaks(['Rust SMB transport'], smbLicense),
      ),
    );

    if (crashReporting == null) {
      crashReporting = CrashReportingService(
        backend: LocalBackend(),
        appVersion: _appVersion,
      );
      await crashReporting!.initialize();
      crashReporting!.installGlobalHandlers();
    }
    crashReporting!.reportBreadcrumb('Flutter binding ready', 'startup');

    // Route AES-GCM to the platform's hardware-accelerated crypto on native
    // (Android Keystore / Apple CryptoKit) — ~1000 MB/s vs ~1-9 MB/s pure-Dart
    // for file encryption. No-op on web (which uses WebCrypto directly).
    if (!kIsWeb) {
      Cryptography.freezeInstance(FlutterCryptography.defaultInstance);
    }

    // Disable browser context menu on web so our custom context menu works.
    if (kIsWeb) {
      BrowserContextMenu.disableContextMenu();
    }

    // Register the Workmanager background task callback (Android/iOS only).
    // Must be called before runApp() so the callback isolate can be spawned.
    if (!backgroundServicesReady) {
      await BackgroundSyncService.initialize();
      backgroundServicesReady = true;
    }
    crashReporting!.reportBreadcrumb('Background services ready', 'startup');

    _log.info('App starting...');

    // Open exactly the selected storage. Unavailable keychains must not
    // silently fall back to a store that lacks the existing app-lock policy.
    final SecureStorage secureStorage;
    var vaultRequired = false;
    var effectiveMode = CredentialStorageMode.systemKeychain;
    if (kIsWeb) {
      secureStorage = _webSessionOnly
          ? InMemorySecureStorage()
          : WebEncryptedStorage(browserBackend!);
      effectiveMode = _webSessionOnly
          ? CredentialStorageMode.sessionOnly
          : CredentialStorageMode.encryptedFile;
      vaultRequired = !_webSessionOnly;
    } else {
      final selected = nativeStorage!;
      secureStorage = selected.storage;
      effectiveMode = selected.mode;
      vaultRequired = selected.requiresUnlock;
      if (effectiveMode != CredentialStorageMode.encryptedFile) {
        // Storage mode changed away from the vault: drop its Touch ID key.
        unawaited(BiometricVaultUnlock().removeIfEnabled());
      }
    }
    crashReporting!.reportBreadcrumb('Secure storage ready', 'startup');

    // Platform-specific config path
    String configPath;
    if (kIsWeb) {
      configPath = 'cloud-storage-config';
    } else if (Platform.isAndroid || Platform.isIOS) {
      final dir = await getApplicationSupportDirectory();
      configPath = p.join(dir.path, '.cloud-storage-config');
    } else {
      final home =
          Platform.environment['HOME'] ??
          Platform.environment['USERPROFILE'] ??
          '.';
      configPath = p.join(home, '.cloud-storage-config');
    }

    _log.info('Config path: $configPath');
    crashReporting!.reportBreadcrumb('Configuration path resolved', 'startup');

    // Load proxy and certificate pinning configuration
    final certPinning = CertPinningService();
    await certPinning.load();

    final proxyService = ProxyService();
    await proxyService.load();
    proxyService.setCertPinning(certPinning);
    proxyService.applyGlobally();
    crashReporting!.reportBreadcrumb('Network policy ready', 'startup');

    // Initialize file cache, thumbnail service, and audit service
    final serviceClock = Stopwatch()..start();
    final fileCache = FileCacheService();
    await fileCache.init();
    final fileCacheMs = serviceClock.elapsedMilliseconds;

    final thumbnailService = ThumbnailService();
    await thumbnailService.init(deferPruning: true);
    final thumbnailMs = serviceClock.elapsedMilliseconds - fileCacheMs;

    final auditService = AuditService();
    await auditService.init();
    final auditMs =
        serviceClock.elapsedMilliseconds - fileCacheMs - thumbnailMs;
    _log.info(
      'Startup services: file cache ${fileCacheMs}ms, '
      'thumbnails ${thumbnailMs}ms, audit ${auditMs}ms',
    );
    crashReporting!.reportBreadcrumb('Caches and audit log ready', 'startup');

    CloudProvider defaultProvider = await _getDefaultProvider();

    if (defaultProvider == CloudProvider.internxt &&
        !CloudStorageFactory.isInternxtSupported) {
      _log.warn(
        'Internxt preference detected but provider is disabled. Forcing Filen.',
      );
      defaultProvider = CloudProvider.filen;
    }

    try {
      final configService = await _createConfigService(
        configPath,
        defaultProvider,
        secureStorage,
      );

      final savedLocale = await LocalePreference.read();
      DateTimeDisplay.pattern = await DateFormatPreference.read();
      runApp(
        ProviderScope(
          overrides: [
            localeProvider.overrideWith(
              (ref) => LocaleNotifier(initialLocale: savedLocale, load: false),
            ),
            secureStorageProvider.overrideWithValue(secureStorage),
            credentialStorageModeProvider.overrideWith((ref) => effectiveMode),
            credentialVaultRequiredProvider.overrideWith(
              (ref) => vaultRequired,
            ),
            credentialVaultCreationProvider.overrideWith(
              (ref) => consumeVaultCreation,
            ),
            configPathProvider.overrideWithValue(configPath),
            proxyServiceProvider.overrideWithValue(proxyService),
            certPinningProvider.overrideWithValue(certPinning),
            fileCacheProvider.overrideWithValue(fileCache),
            thumbnailServiceProvider.overrideWithValue(thumbnailService),
            auditServiceProvider.overrideWithValue(auditService),
            crashReportingServiceProvider.overrideWithValue(crashReporting!),
            authProvider.overrideWith(
              (ref) => AuthNotifier(
                ref,
                initialProvider: defaultProvider,
                config: configService,
                configPath: configPath,
                secureStorage: secureStorage,
              ),
            ),
          ],
          child: const MyApp(),
        ),
      );
      applicationMounted = true;
      crashReporting!.reportBreadcrumb('Application UI mounted', 'startup');
      WidgetsBinding.instance.addPostFrameCallback((_) {
        unawaited(thumbnailService.pruneDisk());
        _log.info(
          'Application shell rendered after '
          '${startupClock.elapsedMilliseconds}ms',
        );
      });
    } catch (e, stack) {
      _log.error('Critical error creating config service', e, stack);
      await crashReporting!.reportError(
        e,
        stack,
        context: const {'origin': 'startup_config'},
      );
      // Show an error screen instead of a black screen
      runApp(
        StartupFailureApp(
          error: e,
          onRetry: () => unawaited(_restartCredentialProfile()),
        ),
      );
    }
  };
  runZonedGuarded(initialize, (error, stack) {
    _log.error('Uncaught error', error, stack);
    final reporter = crashReporting;
    if (reporter != null) {
      unawaited(
        reporter.reportError(
          error,
          stack,
          context: const {'origin': 'root_zone'},
        ),
      );
    }
    // Storage preferences, support-directory lookup, and other early startup
    // work run before the config-service catch. Always render those failures.
    if (!applicationMounted) runApp(StartupFailureApp(error: error));
  });
}

Future<CredentialStorageSelection> _initializeWebVaultSelection(
  WebStorageBackend backend,
) async {
  while (true) {
    if (_webSessionOnly) {
      return const CredentialStorageSelection(
        mode: CredentialStorageMode.sessionOnly,
      );
    }
    try {
      return await CredentialStorageFirstSetup.captureWebVaultCreation(
        readVaultKeys: backend.allKeys,
      );
    } catch (error, stack) {
      final retry = Completer<void>();
      runApp(
        StartupFailureApp(
          error: CredentialStorageUnavailable(
            diagnostics: CredentialStorageDiagnostics.capture(
              error,
              stack,
              store: 'Browser encrypted credential vault',
              location: Uri.base.origin,
              operation: 'Read persisted browser vault metadata',
            ),
          ),
          onRetry: () {
            if (!retry.isCompleted) retry.complete();
          },
          onChooseStorage: (choice) {
            _webSessionOnly = choice.mode == CredentialStorageMode.sessionOnly;
            if (!retry.isCompleted) retry.complete();
          },
        ),
      );
      await retry.future;
    }
  }
}

enum _StartupAction { retry, restoreAccess }

Future<CredentialStorageBootstrapResult> _initializeNativeSecureStorage({
  required bool allowFirstSetup,
}) async {
  await PlatformSecureStorage.detectMacOsKeychain();
  String? firstVaultPassword;
  SecureStorage? attemptedStorage;
  var freshSetupAllowed = allowFirstSetup;
  final bootstrap = CredentialStorageBootstrap(
    openKeychain: (customPath) async {
      if (Platform.isMacOS && customPath != null) {
        final custom = MacOsCustomKeychainStorage(path: customPath);
        attemptedStorage = custom;
        await custom.initialize();
        return custom;
      }
      final keychain = PlatformSecureStorage();
      attemptedStorage = keychain;
      await keychain.verifyAvailable();
      return keychain;
    },
    openFileVault: () async {
      final password = firstVaultPassword;
      firstVaultPassword = null;
      final storage = await createEncryptedFileStorage(
        masterPassword: password,
      );
      attemptedStorage = storage;
      return storage;
    },
  );
  CredentialStorageSetupResult? pendingSelection;
  var showFirstSetup = false;
  while (true) {
    CredentialStorageMode? attemptedMode;
    CredentialStorageSelection? attemptedSelection;
    attemptedStorage = null;
    var operation = 'Read credential storage preferences';
    try {
      final configured = await CredentialStorageConfig.readSelection();
      attemptedSelection = configured;
      if (freshSetupAllowed && (showFirstSetup || configured.mode == null)) {
        pendingSelection ??= await _runFirstRunCredentialSetup();
        showFirstSetup = false;
      }
      final selection = pendingSelection;
      if (selection != null) {
        // The chooser can remain open while another instance establishes a
        // profile. Recheck the fresh-profile evidence before saving its choice.
        freshSetupAllowed = await CredentialStorageFirstSetup.capture(
          profileIsEmpty: (preferences) =>
              nativeCredentialProfileIsEmpty(setupPreferences: preferences),
        );
        if (!freshSetupAllowed) {
          pendingSelection = null;
          firstVaultPassword = null;
          showFirstSetup = false;
          continue;
        }
        // Persist the user's explicit intent before creating a file vault. An
        // interrupted setup then resumes the selected backend's unlock gate.
        // The password never enters preferences and is used at most once.
        await CredentialStorageConfig.writeSelection(
          mode: selection.mode,
          customKeychainPath: selection.keychainPath,
          createFileVault:
              selection.mode == CredentialStorageMode.encryptedFile,
        );
        attemptedSelection = CredentialStorageSelection(
          mode: selection.mode,
          customKeychainPath: selection.keychainPath,
          createFileVault:
              selection.mode == CredentialStorageMode.encryptedFile,
        );
        firstVaultPassword = selection.masterPassword;
        pendingSelection = null;
      }
      final mode =
          selection?.mode ??
          configured.mode ??
          CredentialStorageMode.systemKeychain;
      attemptedMode = mode;
      final customPath = Platform.isMacOS
          ? (selection != null
                ? selection.keychainPath
                : configured.customKeychainPath)
          : null;
      final expectedSelection = attemptedSelection;
      operation = 'Open selected credential store and migrate legacy records';
      final selected = await bootstrap.open(
        mode: mode,
        customKeychainPath: customPath,
        createFileVault: expectedSelection.createFileVault,
        createFileVaultImmediately: firstVaultPassword != null,
        consumeFileVaultCreation: expectedSelection.createFileVault
            ? () => CredentialStorageConfig.consumeFileVaultCreation(
                expected: expectedSelection,
              )
            : null,
      );
      if (!selected.requiresUnlock) {
        operation = 'Read and validate the existing App Lock policy';
        await AppLockService(selected.storage).validateStartupPolicy();
      }
      return selected;
    } catch (error, stack) {
      firstVaultPassword = null;
      final diagnostic = CredentialStorageDiagnostics.capture(
        error,
        stack,
        storage: attemptedStorage,
        store: attemptedMode?.name ?? 'Credential storage preferences',
        location: attemptedSelection?.customKeychainPath,
        operation: operation,
      );
      _log.error('Credential storage startup failed\n${diagnostic.report}');
      if (freshSetupAllowed &&
          attemptedMode == CredentialStorageMode.systemKeychain) {
        // This process has not exposed an initialized profile. Only the
        // independently verified fresh-setup path may choose another backend.
        showFirstSetup = true;
        continue;
      }
      // Access repair must never select an empty replacement store: its absent
      // App Lock policy would open the existing profile without authentication.
      // Only a verified fresh profile above may use the first-run chooser.
      final recovery = attemptedSelection == null
          ? null
          : CredentialStorageRecovery(
              failedSelection: attemptedSelection,
              supportsCustomKeychains: Platform.isMacOS,
              restoreAccess: MacOsCustomKeychainStorage.restoreKeychainAccess,
            );
      Object safeFailure = CredentialStorageUnavailable(
        diagnostics: diagnostic,
      );
      while (true) {
        final action = Completer<Object>();
        runApp(
          StartupFailureApp(
            // Store identity, native status and the original stack are safe
            // diagnostics; credential values and native query data are omitted.
            error: safeFailure,
            onRetry: () {
              if (!action.isCompleted) action.complete(_StartupAction.retry);
            },
            onRestoreStorageAccess:
                diagnostic.needsFileAccessGrant &&
                    recovery?.canRestoreKeychainAccess == true
                ? () {
                    if (!action.isCompleted) {
                      action.complete(_StartupAction.restoreAccess);
                    }
                  }
                : null,
            onChooseStorage: (result) {
              if (!action.isCompleted) action.complete(result);
            },
          ),
        );
        final chosen = await action.future;
        if (chosen == _StartupAction.retry) break;
        if (chosen is CredentialStorageSetupResult) {
          // The user explicitly confirmed leaving the unavailable store. Its
          // saved credentials and App Lock policy stay untouched there; the
          // new store starts without them (see docs/credential-storage.md).
          // Like the authenticated Settings switch, a file vault is created
          // only through the password gate, and only when leaving another
          // mode. An existing vault is unlocked with its own password.
          try {
            final failedMode =
                attemptedSelection?.mode ??
                CredentialStorageMode.systemKeychain;
            await CredentialStorageConfig.writeSelection(
              mode: chosen.mode,
              customKeychainPath:
                  chosen.mode == CredentialStorageMode.systemKeychain
                  ? chosen.keychainPath
                  : attemptedSelection?.customKeychainPath,
              createFileVault:
                  chosen.mode == CredentialStorageMode.encryptedFile &&
                  (failedMode != CredentialStorageMode.encryptedFile ||
                      attemptedSelection?.createFileVault == true),
            );
            break;
          } catch (error, stack) {
            safeFailure = CredentialStorageUnavailable(
              diagnostics: CredentialStorageDiagnostics.capture(
                error,
                stack,
                storage: attemptedStorage,
                operation: 'Save replacement credential store selection',
              ),
            );
            continue;
          }
        }
        try {
          // A successful grant only retries this store through the ordinary
          // bootstrap and App Lock gates. Cancellation preserves the failure UI.
          if (await recovery!.restoreKeychainAccess()) break;
        } on CredentialStorageRecoveryException catch (failure) {
          safeFailure = failure.diagnostics == null
              ? failure
              : CredentialStorageUnavailable(diagnostics: failure.diagnostics);
        } catch (error, stack) {
          safeFailure = CredentialStorageUnavailable(
            diagnostics: CredentialStorageDiagnostics.capture(
              error,
              stack,
              storage: attemptedStorage,
              operation: 'Restore access to the selected credential store',
            ),
          );
        }
      }
    }
  }
}

Future<CredentialStorageSetupResult> _runFirstRunCredentialSetup() {
  final completer = Completer<CredentialStorageSetupResult>();
  runApp(
    CredentialStorageSetupScreen(
      onComplete: (result) {
        if (!completer.isCompleted) completer.complete(result);
      },
    ),
  );
  // The release startup smoke test must distinguish a healthy first-run
  // chooser from a crashed app that never mounts the main profile.
  WidgetsBinding.instance.addPostFrameCallback((_) {
    _log.info('Credential setup UI rendered');
  });
  return completer.future;
}

Future<CloudProvider> _getDefaultProvider() async {
  try {
    final prefs = await SharedPreferences.getInstance();
    final providerName = prefs.getString('cloud_provider');

    if (providerName == null) return CloudProvider.filen;

    switch (providerName.toLowerCase()) {
      case 'dropbox':
        return CloudProvider.dropbox;
      case 'filen':
        return CloudProvider.filen;
      case 'ftp':
        return CloudProvider.ftp;
      case 'gdrive':
        return CloudProvider.gdrive;
      case 'internxt':
        return CloudProvider.internxt;
      case 'nextcloud':
        return CloudProvider.nextcloud;
      case 'onedrive':
        return CloudProvider.onedrive;
      case 'pcloud':
        return CloudProvider.pcloud;
      case 's3':
        return CloudProvider.s3;
      case 'sftp':
        return CloudProvider.sftp;
      case 'webdav':
        return CloudProvider.webdav;
      case 'smb':
        return CloudProvider.smb;
      default:
        return CloudProvider.filen;
    }
  } catch (e) {
    _log.warn('Error reading provider preference, defaulting to Filen', e);
    return CloudProvider.filen;
  }
}

Future<dynamic> _createConfigService(
  String configPath,
  CloudProvider provider,
  SecureStorage secureStorage,
) async {
  try {
    switch (provider) {
      case CloudProvider.dropbox:
        return DropboxConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.filen:
        return FilenConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.ftp:
        return FTPConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.gdrive:
        return GDriveConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.onedrive:
        return OneDriveConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.s3:
        return S3ConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.nextcloud:
        return NextcloudConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.pcloud:
        return PCloudConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.sftp:
        return SFTPConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.webdav:
        return WebDavConfigService(
          configPath: configPath,
          secureStorage: secureStorage,
        );
      case CloudProvider.smb:
        return SmbConfigService(secureStorage);
      case CloudProvider.internxt:
        if (CloudStorageFactory.isInternxtSupported) {
          return createSecureInternxtConfig(
            configPath: configPath,
            secureStorage: secureStorage,
          );
        } else {
          return FilenConfigService(
            configPath: configPath,
            secureStorage: secureStorage,
          );
        }
      case CloudProvider.azure:
        return AzureConfigService(secureStorage: secureStorage);
      case CloudProvider.b2:
        return B2ConfigService(secureStorage: secureStorage);
    }
  } catch (e) {
    _log.error('Critical error creating config service', e);
    return FilenConfigService(
      configPath: configPath,
      secureStorage: secureStorage,
    );
  }
}

/// App lock service provider.
/// A one-use, persisted creation intent bound to the selection inspected during
/// startup. An absent vault alone must never authorize replacing a profile's
/// unreadable App Lock policy with an empty one.
final credentialVaultCreationProvider = StateProvider<Future<void> Function()?>(
  (ref) => null,
);

final appLockServiceProvider = Provider<AppLockService>((ref) {
  return AppLockService(
    ref.watch(secureStorageProvider),
    beforeSetup: () async {
      if (ref.read(credentialStoragePendingModeProvider) != null ||
          ref.read(credentialStorageKeychainRestartRequiredProvider)) {
        throw StateError(
          'Restart CrispCloud before enabling App Lock after changing credential storage.',
        );
      }
      if (!kIsWeb) {
        // A preference write can reach disk even if its acknowledgement fails,
        // or another process can change it without updating our UI providers.
        // Read failures and differences both block enabling an old-store lock.
        final configured = await CredentialStorageConfig.readSelection();
        final activeMode = ref.read(credentialStorageModeProvider);
        final activeStore = ref.read(secureStorageProvider);
        final activePath = activeStore is MacOsCustomKeychainStorage
            ? activeStore.path
            : null;
        if (configured.createFileVault ||
            (configured.mode ?? CredentialStorageMode.systemKeychain) !=
                activeMode ||
            (Platform.isMacOS &&
                activeMode == CredentialStorageMode.systemKeychain &&
                configured.customKeychainPath != activePath)) {
          throw StateError(
            'Restart CrispCloud before enabling App Lock after changing credential storage.',
          );
        }
      }
    },
  );
});

/// Certificate pinning service provider.
final certPinningProvider = Provider<CertPinningService>((ref) {
  return CertPinningService(); // Overridden in ProviderScope
});

/// Root navigator handle, so the global Escape binding can dismiss the
/// top-most dialog without depending on which widget currently has focus.
final appNavigatorKey = GlobalKey<NavigatorState>();

class MyApp extends ConsumerWidget {
  const MyApp({super.key});

  @override
  Widget build(BuildContext context, WidgetRef ref) {
    final themeService = ref.watch(themeProvider);
    ref.watch(notificationSettingsProvider);
    ref.listen<Locale?>(localeProvider, (_, locale) {
      unawaited(LocalePreference.write(locale));
    });

    return MaterialApp(
      title: 'CrispCloud',
      navigatorKey: appNavigatorKey,
      // Escape closes every dialog and sheet, including routes created with
      // `barrierDismissible: false` that Flutter's own DismissAction ignores.
      builder: (context, child) => DialogEscapeScope(
        navigatorKey: appNavigatorKey,
        child: AppScaffoldMessenger(
          useStatusBar: true,
          child: child ?? const SizedBox.shrink(),
        ),
      ),
      theme: themeService.lightTheme,
      darkTheme: themeService.darkTheme,
      themeMode: themeService.themeMode,
      localizationsDelegates: const [
        AppLocalizations.delegate,
        DartPdfPrintingLocalizations.delegate,
        GlobalMaterialLocalizations.delegate,
        GlobalWidgetsLocalizations.delegate,
        GlobalCupertinoLocalizations.delegate,
      ],
      locale: ref.watch(localeProvider),
      supportedLocales: AppLocalizations.supportedLocales,
      home: ref.watch(credentialVaultRequiredProvider)
          ? const WebMasterPasswordGate()
          : const AppLockGate(),
    );
  }
}

/// Gate widget that shows the lock screen if app lock is enabled.
class AppLockGate extends ConsumerStatefulWidget {
  const AppLockGate({super.key, this.child = const FileBrowserScreen()});

  final Widget child;

  @override
  ConsumerState<AppLockGate> createState() => _AppLockGateState();
}

class _AppLockGateState extends ConsumerState<AppLockGate>
    with WidgetsBindingObserver {
  bool _isLocked = false;
  bool _isChecking = true;
  bool _checkFailed = false;
  CredentialStorageUnavailable? _failure;
  DateTime? _lastPaused;
  DateTime? _lastInactive;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _checkLock();
  }

  Future<void> _checkLock() async {
    if (mounted) {
      setState(() {
        _isChecking = true;
        _checkFailed = false;
      });
    }
    try {
      final storage = ref.read(secureStorageProvider);
      if (storage is MacOsCustomKeychainStorage) storage.allowUnlockRetry();
      final lockService = ref.read(appLockServiceProvider);
      final enabled = await lockService.validateStartupPolicy();
      if (mounted) {
        setState(() {
          _isLocked = enabled;
          _isChecking = false;
        });
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_checkFailed) {
          _log.info('Credential policy ready');
        }
      });
    } catch (error, stack) {
      _failure = CredentialStorageUnavailable(
        diagnostics: CredentialStorageDiagnostics.capture(
          error,
          stack,
          storage: ref.read(secureStorageProvider),
          operation: 'Read and validate the existing App Lock policy',
        ),
      );
      _log.error(
        'Credential policy check failed\n${_failure!.diagnostics!.report}',
      );
      // An unavailable policy is not evidence that app lock is disabled.
      if (mounted) {
        setState(() {
          _checkFailed = true;
          _isChecking = false;
        });
      }
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive) {
      _lastInactive = DateTime.now();
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden) {
      unawaited(
        ref
            .read(fileCacheProvider)
            .flushAccessTimes()
            .catchError(
              (Object error) =>
                  _log.warn('Could not save cache access times', error),
            ),
      );
      _lastPaused = DateTime.now();
      _lastInactive = null;
    } else if (state == AppLifecycleState.resumed) {
      unawaited(_resume());
    }
  }

  Future<void> _resume() async {
    if (_isChecking) return;
    // Consume this background interval once. A later inactive/resumed pair
    // (for example moving a desktop window) is not another background return
    // for the credential gate, but a long inactive interval can still make
    // the visible listings stale.
    final pausedAt = _lastPaused;
    _lastPaused = null;
    final inactiveAt = _lastInactive;
    _lastInactive = null;
    if (pausedAt != null) await _checkAutoLock(pausedAt);
    if (mounted && !_isChecking && !_checkFailed && !_isLocked) {
      await ref.read(transferProvider).refreshBackgroundRecovery();
      final inactiveFor = inactiveAt == null
          ? Duration.zero
          : DateTime.now().difference(inactiveAt);
      if (pausedAt != null || inactiveFor >= const Duration(seconds: 2)) {
        // The panels compare a fresh bounded snapshot/listing and do nothing
        // when nothing changed, so returning to the app does not flash a
        // spinner or rebuild an unchanged pane. Never create a panel just
        // because the app resumed.
        for (final side in PanelSide.values) {
          final provider = panelProvider(side);
          if (!ref.exists(provider)) continue;
          unawaited(ref.read(provider).refreshIfChanged());
        }
      }
    }
  }

  Future<void> _checkAutoLock(DateTime pausedAt) async {
    if (_isLocked) return;
    if (mounted) setState(() => _isChecking = true);
    // Keep the protected browser hidden while a system unlock dialog is pending.
    await WidgetsBinding.instance.endOfFrame;
    if (!mounted) return;
    try {
      final lockService = ref.read(appLockServiceProvider);
      final enabled = await lockService.isEnabled();
      if (!enabled) return;

      final timeout = await lockService.getTimeout();
      final elapsed = DateTime.now().difference(pausedAt).inSeconds;
      if (elapsed >= timeout) {
        if (mounted) setState(() => _isLocked = true);
      }
    } catch (error, stack) {
      _failure = CredentialStorageUnavailable(
        diagnostics: CredentialStorageDiagnostics.capture(
          error,
          stack,
          storage: ref.read(secureStorageProvider),
          operation: 'Recheck App Lock policy after resume',
        ),
      );
      _log.error(
        'Credential policy check failed\n${_failure!.diagnostics!.report}',
      );
      if (mounted) setState(() => _checkFailed = true);
    } finally {
      if (mounted) setState(() => _isChecking = false);
    }
  }

  @override
  Widget build(BuildContext context) => CredentialContentGate(
    barrier: _credentialBarrier(context),
    child: widget.child,
  );

  Widget? _credentialBarrier(BuildContext context) {
    if (_isChecking) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    if (_checkFailed) {
      return _CredentialGateFailure(onRetry: _checkLock, failure: _failure!);
    }

    if (_isLocked) {
      return LockScreen(
        lockService: ref.read(appLockServiceProvider),
        onUnlocked: () => setState(() => _isLocked = false),
        onStorageFailure: (error, stack) {
          _failure = CredentialStorageUnavailable(
            diagnostics: CredentialStorageDiagnostics.capture(
              error,
              stack,
              storage: ref.read(secureStorageProvider),
              operation: 'Read credential policy while unlocking',
            ),
          );
          _log.error(
            'Credential policy check failed\n${_failure!.diagnostics!.report}',
          );
          if (mounted) setState(() => _checkFailed = true);
        },
      );
    }

    return null;
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }
}

/// Shows a retryable credential failure without exposing the app or treating
/// unreadable lock/vault metadata as an empty new profile.
class _CredentialGateFailure extends ConsumerStatefulWidget {
  const _CredentialGateFailure({required this.onRetry, required this.failure});
  final VoidCallback onRetry;
  final CredentialStorageUnavailable failure;

  @override
  ConsumerState<_CredentialGateFailure> createState() =>
      _CredentialGateFailureState();
}

class _CredentialGateFailureState
    extends ConsumerState<_CredentialGateFailure> {
  CredentialStorageUnavailable? _restoreFailure;
  bool _restoring = false;

  Future<void> _restoreAccess(MacOsCustomKeychainStorage storage) async {
    if (_restoring) return;
    setState(() => _restoring = true);
    try {
      final restored = await MacOsCustomKeychainStorage.restoreKeychainAccess(
        storage.path,
      );
      if (mounted && restored) widget.onRetry();
    } catch (error, stack) {
      if (!mounted) return;
      setState(() {
        _restoreFailure = CredentialStorageUnavailable(
          diagnostics: CredentialStorageDiagnostics.capture(
            error,
            stack,
            storage: storage,
            operation: 'Restore selected keychain access',
          ),
        );
      });
    } finally {
      if (mounted) setState(() => _restoring = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final storage = ref.read(secureStorageProvider);
    return StartupFailureApp(
      locale: Localizations.maybeLocaleOf(context),
      error: _restoreFailure ?? widget.failure,
      onRetry: widget.onRetry,
      onChooseStorage: (choice) => unawaited(
        _applyAlternativeCredentialStore(
          choice,
          restart: ref.read(credentialRecoveryRestartProvider),
        ),
      ),
      onRestoreStorageAccess:
          storage is MacOsCustomKeychainStorage &&
              widget.failure.diagnostics?.needsFileAccessGrant == true
          ? () => unawaited(_restoreAccess(storage))
          : null,
    );
  }
}

/// Prompts for a master password on web and native encrypted-file backends
/// before proceeding to provider authentication or the app-lock gate.
class WebMasterPasswordGate extends ConsumerStatefulWidget {
  const WebMasterPasswordGate({super.key});

  @override
  ConsumerState<WebMasterPasswordGate> createState() =>
      WebMasterPasswordGateState();
}

class WebMasterPasswordGateState extends ConsumerState<WebMasterPasswordGate> {
  final _controller = TextEditingController();
  final _confirmationController = TextEditingController();
  String? _error;
  bool _loading = true;
  bool _isNewVault = false;
  bool _inspectionFailed = false;
  CredentialStorageUnavailable? _inspectionFailure;
  bool _obscurePassword = true;
  bool _obscureConfirmation = true;
  bool _biometricEnabled = false;
  String? _biometricNotice;

  @override
  void initState() {
    super.initState();
    _checkIfGateNeeded();
  }

  /// Touch ID first; any non-success leaves the password prompt in place.
  Future<void> _unlockWithBiometrics() async {
    if (_loading || _inspectionFailed || _isNewVault || !_biometricEnabled) {
      return;
    }
    final strings = BiometricVaultStrings(context);
    setState(() {
      _loading = true;
      _error = null;
    });
    final storage = ref.read(secureStorageProvider) as WebEncryptedStorage;
    var outcome = BiometricUnlockOutcome.notAttempted;
    try {
      outcome = await ref
          .read(biometricVaultUnlockProvider)
          .tryUnlock(storage, strings.reason);
    } catch (_) {
      // Fall back to the master password.
    }
    if (outcome == BiometricUnlockOutcome.unlocked) {
      try {
        await _finishUnlock(storage, offerBiometric: false);
      } catch (error, stack) {
        _handleUnlockFailure(error, stack);
      }
      return;
    }
    if (!mounted) return;
    setState(() {
      _loading = false;
      if (outcome == BiometricUnlockOutcome.invalidated) {
        _biometricEnabled = false;
        _biometricNotice = strings.invalidated;
      }
    });
  }

  /// After a password unlock, offer Touch ID (opt-in). Never blocks unlock.
  Future<void> _offerBiometricUnlock(WebEncryptedStorage storage) async {
    try {
      final biometric = ref.read(biometricVaultUnlockProvider);
      if (!await biometric.shouldOffer() || !mounted) return;
      final strings = BiometricVaultStrings(context);
      final accepted = await showDialog<bool>(
        context: context,
        barrierDismissible: false,
        builder: (dialogContext) => AlertDialog(
          key: const ValueKey('biometric-vault-offer'),
          icon: const Icon(Icons.fingerprint),
          title: Text(strings.offerTitle),
          content: Text(strings.offerBody),
          actions: [
            TextButton(
              onPressed: () => Navigator.of(dialogContext).pop(false),
              child: Text(strings.notNow),
            ),
            FilledButton(
              onPressed: () => Navigator.of(dialogContext).pop(true),
              child: Text(strings.enable),
            ),
          ],
        ),
      );
      if (accepted == true) {
        final failure = await biometric.enable(storage);
        if (failure != null && mounted) {
          ScaffoldMessenger.maybeOf(context)
              ?.showSnackBar(SnackBar(content: Text(strings.enableFailed)));
        }
      } else if (accepted == false) {
        await biometric.declineOffer();
      }
    } catch (_) {
      _log.warn('Touch ID vault unlock offer failed');
    }
  }

  Future<void> _finishUnlock(
    WebEncryptedStorage storage, {
    required bool offerBiometric,
  }) async {
    if (!storage.isInitialized) throw const CredentialStorageUnavailable();
    _isNewVault = false;
    await CredentialMigration.migrateIfNeeded(storage);
    if (offerBiometric) await _offerBiometricUnlock(storage);
    if (mounted) {
      Navigator.of(context).pushReplacement(
        MaterialPageRoute<void>(builder: (_) => const AppLockGate()),
      );
    }
  }

  /// Decide whether to create or unlock a vault before the app saves secrets.
  Future<void> _checkIfGateNeeded() async {
    if (mounted) {
      setState(() {
        _loading = true;
        _inspectionFailed = false;
      });
    }
    try {
      final storage = ref.read(secureStorageProvider) as WebEncryptedStorage;
      _isNewVault = !await storage.hasVault();
      final biometric = ref.read(biometricVaultUnlockProvider);
      if (_isNewVault) {
        // A missing or (re)created vault must not keep a key for a previous
        // one: such a key can never open the vault that comes next.
        await biometric.removeIfEnabled();
        _biometricEnabled = false;
      }
      if (_isNewVault && ref.read(credentialVaultCreationProvider) == null) {
        throw StateError(
          'Credential vault is missing; restore the existing vault or choose another store.',
        );
      }
      if (!_isNewVault) {
        try {
          _biometricEnabled = await biometric.isEnabled();
        } catch (_) {
          _biometricEnabled = false;
        }
      }
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && !_inspectionFailed) {
          _log.info('Credential vault unlock UI ready');
        }
      });
    } catch (error, stack) {
      _inspectionFailure = CredentialStorageUnavailable(
        diagnostics: CredentialStorageDiagnostics.capture(
          error,
          stack,
          storage: ref.read(secureStorageProvider),
          operation: 'Inspect existing encrypted credential vault',
        ),
      );
      _log.error(
        'Credential vault inspection failed\n${_inspectionFailure!.diagnostics!.report}',
      );
      // Corrupt/inaccessible metadata must never lead to a create/overwrite
      // prompt or to provider initialization without an unlocked vault.
      _inspectionFailed = true;
    }
    if (mounted) {
      setState(() {
        _loading = false;
      });
      if (_biometricEnabled && !_inspectionFailed && !_isNewVault) {
        await _unlockWithBiometrics();
      }
    }
  }

  Future<void> _submit() async {
    if (_loading || _inspectionFailed) return;
    final password = _controller.text;
    if (password.isEmpty) return;
    if (_isNewVault && password.length < 8) {
      setState(
        () =>
            _error = SettingsStrings(context)
                .text('Use at least 8 characters for the master password.'),
      );
      return;
    }
    if (_isNewVault && password != _confirmationController.text) {
      setState(() => _error = WebVaultStrings(context).mismatch);
      return;
    }

    setState(() {
      _loading = true;
      _error = null;
    });

    try {
      final storage = ref.read(secureStorageProvider) as WebEncryptedStorage;
      final consumeCreation = ref.read(credentialVaultCreationProvider);
      if (_isNewVault && consumeCreation == null) {
        throw const CredentialStorageUnavailable();
      }
      if (consumeCreation != null) {
        // Consume before writing a vault: a stale or unacknowledged grant must
        // never leave an empty replacement vault that a restart could trust.
        // Neither a failed consume nor a failed creation restores this grant.
        ref.read(credentialVaultCreationProvider.notifier).state = null;
        await consumeCreation();
      }
      await storage.initialize(password, expectedExisting: !_isNewVault);
      await _finishUnlock(storage, offerBiometric: true);
    } catch (error, stack) {
      _handleUnlockFailure(error, stack);
    }
  }

  void _handleUnlockFailure(Object error, StackTrace stack) {
    final wrongPassword =
        error is StateError &&
        (error.message == 'Incorrect master password' ||
            error.message == 'Incorrect master password or damaged vault' ||
            error.message == 'Master password verification failed');
    if (!wrongPassword) {
      _inspectionFailure = CredentialStorageUnavailable(
        diagnostics: CredentialStorageDiagnostics.capture(
          error,
          stack,
          operation: 'Unlock credential vault and read stored profile',
          storage: ref.read(secureStorageProvider),
        ),
      );
      debugPrint(
        '[Main] Credential vault inspection failed\n${_inspectionFailure!.diagnostics!.report}',
      );
    }
    if (mounted) {
      setState(() {
        _inspectionFailed = !wrongPassword;
        _error = wrongPassword ? WebVaultStrings(context).incorrect : null;
        _loading = false;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    // While checking if gate is needed, show a loading screen
    if (_loading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }
    if (_inspectionFailed) {
      return _CredentialGateFailure(
        onRetry: _checkIfGateNeeded,
        failure: _inspectionFailure ?? const CredentialStorageUnavailable(),
      );
    }

    final strings = WebVaultStrings(context);
    return Scaffold(
      body: Center(
        child: SingleChildScrollView(
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 400),
            child: Card(
              margin: const EdgeInsets.all(32),
              child: Padding(
                padding: const EdgeInsets.all(24),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    const Icon(Icons.lock_outline, size: 48),
                    const SizedBox(height: 16),
                    Text(
                      strings.title,
                      style: Theme.of(context).textTheme.titleLarge,
                    ),
                    const SizedBox(height: 8),
                    Text(
                      _isNewVault
                          ? strings.createDescription
                          : strings.unlockDescription,
                      textAlign: TextAlign.center,
                    ),
                    if (_biometricNotice != null) ...[
                      const SizedBox(height: 12),
                      Text(
                        _biometricNotice!,
                        key: const ValueKey('biometric-vault-notice'),
                        textAlign: TextAlign.center,
                        style: TextStyle(
                          color: Theme.of(context).colorScheme.error,
                        ),
                      ),
                    ],
                    const SizedBox(height: 24),
                    TextField(
                      controller: _controller,
                      autocorrect: false,
                      enableSuggestions: false,
                      enableIMEPersonalizedLearning: false,
                      obscureText: _obscurePassword,
                      autofocus: true,
                      decoration: InputDecoration(
                        labelText: strings.password,
                        errorText: _error,
                        border: const OutlineInputBorder(),
                        suffixIcon: IconButton(
                          tooltip: _obscurePassword
                              ? 'Show password'
                              : 'Hide password',
                          icon: Icon(
                            _obscurePassword
                                ? Icons.visibility
                                : Icons.visibility_off,
                          ),
                          onPressed: () => setState(
                            () => _obscurePassword = !_obscurePassword,
                          ),
                        ),
                      ),
                      onSubmitted: (_) => _submit(),
                    ),
                    if (_isNewVault) ...[
                      const SizedBox(height: 16),
                      TextField(
                        controller: _confirmationController,
                        autocorrect: false,
                        enableSuggestions: false,
                        enableIMEPersonalizedLearning: false,
                        obscureText: _obscureConfirmation,
                        decoration: InputDecoration(
                          labelText: strings.confirmation,
                          border: const OutlineInputBorder(),
                          suffixIcon: IconButton(
                            tooltip: _obscureConfirmation
                                ? 'Show password'
                                : 'Hide password',
                            icon: Icon(
                              _obscureConfirmation
                                  ? Icons.visibility
                                  : Icons.visibility_off,
                            ),
                            onPressed: () => setState(
                              () =>
                                  _obscureConfirmation = !_obscureConfirmation,
                            ),
                          ),
                        ),
                        onSubmitted: (_) => _submit(),
                      ),
                    ],
                    const SizedBox(height: 16),
                    SizedBox(
                      width: double.infinity,
                      child: ElevatedButton(
                        onPressed: _loading ? null : _submit,
                        child: _loading
                            ? const SizedBox(
                                width: 20,
                                height: 20,
                                child: CircularProgressIndicator(
                                  strokeWidth: 2,
                                ),
                              )
                            : Text(
                                _isNewVault ? strings.create : strings.unlock,
                              ),
                      ),
                    ),
                    if (_biometricEnabled && !_isNewVault) ...[
                      const SizedBox(height: 8),
                      SizedBox(
                        width: double.infinity,
                        child: OutlinedButton.icon(
                          key: const ValueKey('biometric-vault-unlock'),
                          onPressed: _loading ? null : _unlockWithBiometrics,
                          icon: const Icon(Icons.fingerprint),
                          label: Text(
                            BiometricVaultStrings(context).unlockButton,
                          ),
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  void dispose() {
    _confirmationController.dispose();
    _controller.dispose();
    super.dispose();
  }
}
