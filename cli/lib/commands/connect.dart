// lib/commands/connect.dart
//
// crisp connect <type> <identity>
//   --secret <secret>   credential secret (password / secret key)
//   --name <name>       provider alias (default: type + index)
//   --default           set as the default provider after connecting
//
// Examples:
//   crisp connect s3 AKID@s3.amazonaws.com/mybucket --secret wJal... --name prod-s3 --default
//   crisp connect sftp user@my.server.com --secret pass123 --name home-sftp
//   crisp connect webdav alice@https://dav.example.com --secret pw --name dav

import 'dart:convert';
import 'dart:io';
import 'dart:math';

import 'package:args/command_runner.dart';
import 'package:crisp_oauth/crisp_oauth.dart';
import 'package:crisp_storage/crisp_storage.dart' show parseSmbBackend;
import 'package:path/path.dart' as p;

import '../adapters/cli_adapter_factory.dart';
import '../adapters/oauth_drive_adapter.dart';
import '../adapters/s3_adapter.dart';
import '../adapters/smb_adapter.dart';
import '../adapters/sftp_adapter.dart';
import '../adapters/webdav_adapter.dart';
import '../config/cli_config.dart';
import '../config/oauth_token_store.dart';

class ConnectCommand extends Command<int> {
  @override
  final String name = 'connect';

  @override
  final String description =
      'Connect a cloud storage provider and save its credentials.';

  @override
  String get invocation =>
      '${runner?.executableName ?? 'crispcloud'} connect <type> <identity>';

  final CliConfig config;

  ConnectCommand(this.config) {
    argParser
      ..addFlag(
        'no-browser',
        negatable: false,
        help: 'OAuth: print the login URL without launching a browser.',
      )
      ..addOption(
        'client-secret-env',
        defaultsTo: 'CRISP_GOOGLE_CLIENT_SECRET',
        help: 'Google desktop client secret environment variable, if required.',
      )
      ..addOption(
        'smb-backend',
        allowed: ['libsmb2', 'rust', 'auto'],
        defaultsTo: 'rust',
        help:
            'Bundled Rust SMB transport; old libsmb2/auto aliases migrate to Rust.',
      )
      ..addFlag(
        'require-encryption',
        defaultsTo: true,
        help: 'Require SMB3 encryption (SMB only).',
      )
      ..addOption(
        'secret',
        abbr: 's',
        help: 'Credential secret: password (SFTP/WebDAV) or secret key (S3).',
      )
      ..addOption(
        'host-key',
        help:
            'Expected SFTP SHA256 host-key fingerprint (required for non-interactive first connections).',
      )
      ..addOption(
        'name',
        abbr: 'n',
        help: 'Alias for this provider (used in subsequent commands).',
      )
      ..addOption(
        'engine',
        allowed: ['default', 'dart', 'rust'],
        help: 'Internxt storage engine. The CLI default is Rust.',
      )
      ..addOption(
        'two-factor',
        help: 'Filen/Internxt: one-time 2FA code for the first sign-in.',
      )
      ..addFlag(
        'default',
        abbr: 'd',
        negatable: false,
        help: 'Set as the default provider.',
      );
  }

  @override
  Future<int> run() async {
    final args = argResults!;
    final rest = args.rest;

    if (rest.length < 2) {
      usageException('Usage: crisp connect <type> <identity>');
    }

    final type = rest[0].toLowerCase();
    final engine = args['engine'] as String?;
    if (engine != null && type != 'internxt') {
      usageException('--engine applies only to Internxt.');
    }
    final identity = rest[1];
    final secret = args['secret'] as String?;
    final makeDefault = args['default'] as bool;

    if (['gdrive', 'google-drive', 'onedrive'].contains(type)) {
      if (secret != null) {
        usageException(
          'OAuth uses browser consent, not --secret. For Google use --client-secret-env.',
        );
      }
      return _connectOAuth(
        type == 'onedrive' ? DriveProvider.microsoft : DriveProvider.google,
        identity,
        args['name'] as String?,
        makeDefault,
      );
    }

    if (secret == null || secret.isEmpty) {
      // Read from stdin if not provided
      stderr.write('Enter secret (password/secret-key): ');
      String? input;
      final interactive = stdin.hasTerminal;
      final oldEcho = interactive ? stdin.echoMode : true;
      try {
        if (interactive) stdin.echoMode = false;
        input = stdin.readLineSync();
      } finally {
        if (interactive) {
          stdin.echoMode = oldEcho;
          stderr.writeln();
        }
      }
      if (input == null || input.isEmpty) {
        stderr.writeln('Error: secret is required.');
        return 1;
      }
      return _doConnect(
        type,
        identity,
        input,
        args['name'] as String?,
        makeDefault,
        engine,
      );
    }

    return _doConnect(
      type,
      identity,
      secret,
      args['name'] as String?,
      makeDefault,
      engine,
    );
  }

  Future<int> _doConnect(
    String type,
    String identity,
    String secret,
    String? aliasArg,
    bool makeDefault,
    String? engine,
  ) async {
    Map<String, dynamic> providerMap;

    switch (type) {
      case 'smb':
        providerMap = {
          'type': 'smb',
          ...SmbCliAdapter.parseIdentity(identity, secret),
          'smbBackend': parseSmbBackend(argResults!['smb-backend'])!.name,
          'requireEncryption': argResults!['require-encryption'],
        };
        break;
      case 's3':
        final parsed = S3CliAdapter.parseIdentity(identity, secret);
        providerMap = {'type': 's3', ...parsed};
        break;
      case 'sftp':
        final parsed = SftpCliAdapter.parseIdentity(identity, secret);
        providerMap = {
          'type': 'sftp',
          ...parsed,
          if (argResults?['host-key'] != null)
            'hostKey': argResults!['host-key'],
        };
        break;
      case 'webdav':
        final parsed = WebDavCliAdapter.parseIdentity(identity, secret);
        providerMap = {'type': 'webdav', ...parsed};
        break;
      case 'filen':
      case 'internxt':
        // The CLI signs in on first use.
        providerMap = {
          'type': type,
          'email': identity,
          'password': secret,
          if (engine != null) 'engine': engine,
          if (argResults?['two-factor'] != null)
            'twoFactorCode': argResults!['two-factor'],
        };
        break;
      default:
        stderr.writeln(
          'Unknown provider type: $type. '
          'Supported: s3, sftp, smb, webdav, filen, internxt, gdrive, onedrive',
        );
        return 2;
    }

    // Derive a name
    final existingNames = config.providerNames();
    final alias = aliasArg ?? _uniqueName(type, existingNames);

    if (type == 'sftp') {
      // Trust belongs to the endpoint, including when adding another alias.
      final host = (providerMap['host'] as String).toLowerCase();
      final port = '${providerMap['port'] ?? 22}';
      final pins = <String>{};
      for (final name in config.providerNames()) {
        final previous = config.providerConfig(name);
        if (previous != null &&
            previous['type'] == 'sftp' &&
            (previous['host'] as String?)?.toLowerCase() == host &&
            '${previous['port'] ?? 22}' == port &&
            previous['hostKey'] is String) {
          pins.add(previous['hostKey'] as String);
        }
      }
      if (pins.length > 1 ||
          (pins.isNotEmpty &&
              providerMap['hostKey'] != null &&
              !pins.contains(providerMap['hostKey']))) {
        stderr.writeln(
          'The saved SSH host key differs. Verify the server and explicitly remove the old profile before replacing its key.',
        );
        return 1;
      }
      if (pins.isNotEmpty) providerMap['hostKey'] = pins.single;
    }

    // Validate the connection
    stdout.write('Testing connection to $type/$alias...');
    try {
      final adapter = createAdapter(alias, providerMap);
      if (adapter is SftpCliAdapter && stdin.hasTerminal) {
        adapter.confirmHostKey = (endpoint, fingerprint) async {
          stderr.writeln(
            'SSH server $endpoint\nHost key: $fingerprint\nVerify this fingerprint with your server.',
          );
          stderr.write('Trust this server? [yes/no] ');
          return stdin.readLineSync()?.trim().toLowerCase() == 'yes';
        };
      }
      try {
        await adapter.list('/');
        if (adapter is SftpCliAdapter) {
          providerMap['hostKey'] = adapter.trustedHostKey;
        }
      } finally {
        await adapter.dispose();
      }
      stdout.writeln(' OK');
    } catch (e) {
      stdout.writeln(' FAILED');
      stderr.writeln('Connection test failed: $e');
      return 1;
    }

    config.saveProvider(alias, providerMap);
    stdout.writeln('Provider "$alias" saved to ${config.configPath}');

    if (makeDefault) {
      config.defaultProvider = alias;
      stdout.writeln('"$alias" is now the default provider.');
    }

    return 0;
  }

  Future<int> _connectOAuth(
    DriveProvider provider,
    String clientId,
    String? aliasArg,
    bool makeDefault,
  ) async {
    if (clientId.trim().isEmpty || clientId.contains('|')) {
      stderr.writeln(
        'A registered desktop application client ID is required. See docs/cli-oauth.md.',
      );
      return 2;
    }
    final alias =
        aliasArg ?? _uniqueName(provider.configType, config.providerNames());
    final nonce = base64UrlEncode(
      List.generate(24, (_) => Random.secure().nextInt(256)),
    ).replaceAll('=', '');
    final tokenFile = p.absolute(
      p.join(p.dirname(config.configPath), 'oauth', '$nonce.json'),
    );
    final providerMap = <String, dynamic>{
      'type': provider.configType,
      'client_id': clientId.trim(),
      'token_file': tokenFile,
      if (provider == DriveProvider.google)
        'client_secret_env': argResults!['client-secret-env'],
    };
    final session = OAuthSession(
      provider: provider,
      clientId: clientId.trim(),
      clientSecret: provider == DriveProvider.google
          ? Platform.environment[argResults!['client-secret-env'] as String]
          : null,
      store: FileOAuthTokenStore(tokenFile),
    );
    final adapter = OAuthDriveCliAdapter(DriveClient(session));
    var saved = false;
    try {
      await session.login((uri) async {
        stderr.writeln('Authorize this application in your browser:\n$uri');
        if (argResults!['no-browser'] as bool) return;
        try {
          final executable = Platform.isMacOS
              ? 'open'
              : Platform.isWindows
              ? 'rundll32'
              : 'xdg-open';
          await Process.start(executable, [
            if (Platform.isWindows) 'url.dll,FileProtocolHandler',
            uri.toString(),
          ], mode: ProcessStartMode.detached);
        } catch (_) {
          stderr.writeln(
            'Could not launch a browser. Open the URL above on this computer.',
          );
        }
      });
      await adapter.list('/');
      config.saveProvider(alias, providerMap);
      saved = true;
      if (makeDefault) config.defaultProvider = alias;
      stdout.writeln('Provider "$alias" connected.');
      return 0;
    } catch (error) {
      stderr.writeln(
        error is DriveException
            ? '$error'
            : 'OAuth connection could not be saved or validated.',
      );
      return 1;
    } finally {
      await adapter.dispose();
      if (!saved) {
        for (final path in [tokenFile, '$tokenFile.lock']) {
          final file = File(path);
          if (await file.exists()) await file.delete();
        }
      }
    }
  }

  String _uniqueName(String type, List<String> existing) {
    if (!existing.contains(type)) return type;
    for (int i = 2; i < 100; i++) {
      final candidate = '$type-$i';
      if (!existing.contains(candidate)) return candidate;
    }
    return '$type-${DateTime.now().millisecondsSinceEpoch}';
  }
}
