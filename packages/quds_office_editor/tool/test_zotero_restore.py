"""Round-trip a synthetic 501-item library through a local Zotero 11 installation."""
import argparse
import itertools
import json
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import zipfile

EDITOR = Path(__file__).resolve().parents[1]


def exercise(host, work):
    def run(library, command, *args):
        print(f'{library} {command}', flush=True)
        result = subprocess.run(
            [sys.executable, host, '--timeout', '900', '--library', work / library,
             command, *args], check=True, stdout=subprocess.PIPE)
        return json.loads(result.stdout)

    records = work / 'records.json'
    records.write_text(json.dumps([
        dict(title='Selected study', authors=['Example, Alex'], year='2026', format='Book')
    ]))
    [seed] = run('source', 'import', records)['records']
    key = seed['key']
    pdf = work / 'Research.pdf'
    shutil.copyfile(EDITOR / 'example/test/fixtures/pdf_navigation/source.pdf', pdf)
    attachment = run('source', 'attach', key, pdf)['attachment']['key']
    source = work / 'export.zip'
    run('source', 'export', source)

    # The CLI creates only root collections. Add a hierarchy to the archive
    # before restoring it, preserving Zotero's own records and attachment.
    nested = work / 'nested.zip'
    with zipfile.ZipFile(source) as src, zipfile.ZipFile(nested, 'x') as out:
        manifest = json.loads(src.read('manifest.json'))
        manifest['collections'] = [
            dict(key='DDDDDDDD', name='Library', parent=None),
            dict(key='CCCCCCCC', name='Research', parent='DDDDDDDD'),
        ]
        # Expand the seed with 500 independent books in the same schema.
        # Zotero must save them all and produce its own CSL data on readback.
        [item] = manifest['records']
        item['collections'] = ['CCCCCCCC']
        suffixes = itertools.product('23456789', repeat=3)
        keys = ('STUDY' + ''.join(suffix) for suffix in suffixes)
        for candidate in keys:
            if candidate in (key, attachment):
                continue
            index = len(manifest['records'])
            manifest['records'].append(dict(item, key=candidate,
                                            title=f'Other study {index}', collections=[]))
            if index == 500:
                break
        out.writestr('manifest.json', json.dumps(manifest))
        out.writestr('files/' + attachment, src.read('files/' + attachment))

    if not run('restored', 'restore', nested)['verified']:
        raise ValueError('Zotero could not verify the restored library')
    restored = work / 'restored.zip'
    run('restored', 'export', restored)
    with zipfile.ZipFile(restored) as bundle:
        doc = json.loads(bundle.read('manifest.json'))
        if (len(doc['records']) != 501 or len(doc.get('csl', {})) != 501 or
                bundle.read('files/' + attachment) != pdf.read_bytes() or
                doc['attachments'][0]['parentItem'] != key):
            raise ValueError('Incomplete Zotero readback')
    subprocess.run([
        'flutter', 'test', '--no-pub', '-r', 'expanded',
        f'--dart-define=CRISPZOT_NESTED_ARCHIVE={restored}',
        'test/word_zotero_dialog_test.dart', '--plain-name', 'ZIP imports a nested',
    ], cwd=EDITOR, check=True)


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('host', type=Path, help='CrispZotLib scripts/zotero-cli.py with built XPI')
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix='studio-restore-') as tmp:
        exercise(args.host.resolve(strict=True), Path(tmp).resolve())
