"""Compare the unsigned test IPA with the device app that passed archive checks."""

import argparse
import os
from pathlib import Path
import stat
import sys
import zipfile


APP = 'Payload/Mural.app/'


def bundle_members(folder, prefix):
    for path in folder.iterdir():
        name = prefix + path.name
        mode = path.lstat().st_mode
        if stat.S_ISDIR(mode):
            yield name + '/', path
            yield from bundle_members(path, name + '/')
        elif stat.S_ISREG(mode):
            yield name, path
        else:
            raise ValueError(f'Unsupported entry in device app: {name}')


def verify_ipa(ipa, archive):
    app = archive / 'Products/Applications/Mural.app'
    expected = {'Payload/': None, APP: app}
    if not stat.S_ISDIR(app.lstat().st_mode):
        raise ValueError('Expected an archived device app directory')
    expected.update(bundle_members(app, APP))
    if APP + 'Mural' not in expected:
        raise ValueError('Archived app is missing its main executable')

    with zipfile.ZipFile(ipa) as package:
        for entry in package.infolist():
            name = entry.orig_filename
            if name not in expected:
                raise ValueError(f'Unexpected or duplicate IPA entry: {name!r}')
            path = expected.pop(name)
            mode = entry.external_attr >> 16
            directory = name.endswith('/')
            if entry.create_system not in (3, 19) or stat.S_IFMT(mode) != (stat.S_IFDIR if directory else stat.S_IFREG):
                raise ValueError(f'Incorrect IPA entry type: {name!r}')
            if path is not None and os.name == 'posix' and stat.S_IMODE(mode) != stat.S_IMODE(path.stat().st_mode):
                raise ValueError(f'IPA permissions differ from the archive: {name!r}')
            if directory:
                if entry.file_size or not mode & stat.S_IXUSR:
                    raise ValueError(f'Invalid IPA directory: {name!r}')
                continue
            if name == APP + 'Mural' and not mode & stat.S_IXUSR:
                raise ValueError('IPA main executable lacks execute permission')
            if path.stat().st_size != entry.file_size:
                raise ValueError(f'IPA file size differs from the archive: {name!r}')
            with path.open('rb') as original, package.open(entry) as packaged:
                while True:
                    chunk = original.read(1024 * 1024)
                    if chunk != packaged.read(1024 * 1024):
                        raise ValueError(f'IPA contents differ from the archive: {name!r}')
                    if not chunk:
                        break
    if expected:
        raise ValueError(f'Missing IPA entry: {min(expected)!r}')


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('ipa', type=Path)
    parser.add_argument('archive', type=Path)
    args = parser.parse_args()
    try:
        verify_ipa(args.ipa, args.archive)
    except (OSError, ValueError, zipfile.BadZipFile) as error:
        sys.exit(str(error))
    print('Unsigned IPA matches the validated device app. Signing and device tests remain separate.')


if __name__ == '__main__':
    main()
