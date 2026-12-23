import 'package:crisp/adapters/cli_storage_client.dart';
import 'package:test/test.dart';

void main() {
  test('ordinary file constructors and JSON remain compatible', () {
    const item = CliFileItem(
      name: 'readme.txt',
      path: '/readme.txt',
      isDirectory: false,
      size: 12,
      modifiedAt: '2026-01-02T03:04:05Z',
    );
    expect(item.isSymlink, isFalse);
    expect(item.symlinkTarget, isNull);
    expect(item.toJson(), {
      'name': 'readme.txt',
      'path': '/readme.txt',
      'type': 'file',
      'size': 12,
      'modified': '2026-01-02T03:04:05Z',
    });
  });

  test('ordinary directories do not gain optional link fields', () {
    const item = CliFileItem(name: 'books', path: '/books', isDirectory: true);
    expect(item.toJson(), {
      'name': 'books',
      'path': '/books',
      'type': 'folder',
    });
  });

  test('directory links retain both their target type and link identity', () {
    const item = CliFileItem(
      name: 'books',
      path: '/books',
      isDirectory: true,
      isSymlink: true,
      symlinkTarget: '../library',
    );
    expect(item.toJson(), {
      'name': 'books',
      'path': '/books',
      'type': 'folder',
      'isSymlink': true,
      'symlinkTarget': '../library',
    });
  });

  test('links without readable target metadata still identify themselves', () {
    const item = CliFileItem(
      name: 'unavailable',
      path: '/unavailable',
      isDirectory: false,
      isSymlink: true,
    );
    expect(item.toJson(), {
      'name': 'unavailable',
      'path': '/unavailable',
      'type': 'file',
      'isSymlink': true,
    });
  });
}
