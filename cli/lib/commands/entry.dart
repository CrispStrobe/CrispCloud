import 'dart:io';

import 'package:args/command_runner.dart';
import 'package:crisp_storage/internxt.dart';
import 'package:path/path.dart' as p;

import '../adapters/cli_adapter_factory.dart';
import '../adapters/internxt_dart_adapter.dart';
import '../adapters/rust_cloud_adapter.dart';
import '../config/cli_config.dart';

enum EntryOperation {
  mkdir('mkdir', 'Create a remote directory.', '<path>'),
  move(
    'move',
    'Move a remote file or folder, or multiple Internxt files.',
    '<source> [<source> ...] <destination>',
  ),
  rename('rename', 'Rename a remote file or folder in place.', '<path> <name>'),
  trash('trash', 'Move a remote file or folder to trash.', '<path>');

  const EntryOperation(this.command, this.description, this.arguments);
  final String command;
  final String description;
  final String arguments;
}

class EntryCommand extends Command<int> {
  EntryCommand(this.config, this.operation) {
    argParser.addOption('provider', abbr: 'p', help: 'Provider name to use.');
  }

  final CliConfig config;
  final EntryOperation operation;

  @override
  String get name => operation.command;

  @override
  String get description => operation.description;

  @override
  String get invocation =>
      '${runner?.executableName ?? 'crispcloud'} $name ${operation.arguments} [--provider <name>]';

  @override
  Future<int> run() async {
    final results = argResults!;
    final args = results.rest;
    final expected = switch (operation) {
      EntryOperation.mkdir || EntryOperation.trash => 1,
      EntryOperation.move || EntryOperation.rename => 2,
    };
    final validCount = operation == EntryOperation.move
        ? args.length >= expected
        : args.length == expected;
    if (!validCount || args.any((arg) => arg.isEmpty)) {
      usageException('Usage: $invocation');
    }
    if (operation == EntryOperation.rename &&
        (args[1] == '.' ||
            args[1] == '..' ||
            args[1].contains('/') ||
            args[1].contains(r'\') ||
            args[1].contains('\u0000'))) {
      usageException('Enter a filename without path separators.');
    }
    final provider = config.resolveProviderName(results['provider'] as String?);
    final settings = config.providerConfig(provider);
    if (settings == null) {
      stderr.writeln('Unknown provider: $provider');
      return 1;
    }
    if (operation == EntryOperation.trash &&
        settings['type'] != 'internxt' &&
        settings['type'] != 'filen') {
      stderr.writeln('The trash command is unavailable for this provider.');
      return 1;
    }
    final adapter = createAdapter(provider, settings);
    try {
      final path = args.first;
      switch (operation) {
        case EntryOperation.mkdir:
          await adapter.createDirectory(path);
        case EntryOperation.move:
          if (args.length > 2) {
            if (settings['type'] != 'internxt') {
              usageException(
                'Multiple sources are supported for Internxt only.',
              );
            }
            final batch = switch (adapter) {
              InternxtDartCliAdapter dart => await dart.captureMoveBatch(),
              RustCloudCliAdapter rust => await rust.captureMoveBatch(),
              _ => throw StateError('The Internxt engine is unavailable.'),
            };
            return await _moveBatch(batch, args);
          }
          final target = args[1];
          final current = await adapter.stat(target);
          await adapter.move(
            path,
            current?.isDirectory == true
                ? p.posix.join(target, p.posix.basename(path))
                : target,
          );
        case EntryOperation.rename:
          await adapter.move(
            path,
            p.posix.join(p.posix.dirname(path), args[1]),
          );
        case EntryOperation.trash:
          await adapter.delete(path);
      }
      return 0;
    } catch (error) {
      stderr.writeln('$name failed: $error');
      return 1;
    } finally {
      await adapter.dispose();
    }
  }

  Future<int> _moveBatch(InternxtMoveBatch batch, List<String> args) async {
    final paths = args
        .map((path) => p.posix.normalize(p.posix.join('/', path)))
        .toList();
    final sources = paths.take(paths.length - 1).toList();
    final sourceDirectory = p.posix.dirname(sources.first);
    if (sources.any(
      (source) => source == '/' || p.posix.dirname(source) != sourceDirectory,
    )) {
      usageException('Choose files from a single source directory.');
    }
    final results = await batch.run(sourceDirectory, paths.last, [
      for (final source in sources) InternxtMoveItem(p.posix.basename(source)),
    ]);
    if (results == null) {
      stderr.writeln(
        'Move cancelled because a source changed, a destination name is occupied, or the destination directory is unavailable.',
      );
      return 1;
    }
    var changed = 0;
    for (final result in results) {
      if (result.state == InternxtMoveState.moved) {
        changed++;
      } else {
        stderr.writeln(
          '${result.item.name}: ${result.state == InternxtMoveState.notStarted ? 'not started' : 'move unconfirmed'}',
        );
      }
    }
    stdout.writeln('Moved $changed/${sources.length} files.');
    return changed == sources.length ? 0 : 1;
  }
}
