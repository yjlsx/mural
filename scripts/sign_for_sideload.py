"""Give the packaged test app the keychain entitlements a signing certificate would normally supply."""

import argparse
from pathlib import Path
import plistlib
import re
import subprocess
import sys
import tempfile
from xml.parsers.expat import ExpatError


CODESIGN = '/usr/bin/codesign'


def sideload_entitlements(bundle_id):
    if not isinstance(bundle_id, str) or re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', bundle_id) is None:
        raise ValueError('Mural.app/Info.plist has no usable CFBundleIdentifier')
    return {'application-identifier': bundle_id, 'keychain-access-groups': [bundle_id]}


def bundle_identifier(app):
    with (app / 'Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    return info.get('CFBundleIdentifier') if isinstance(info, dict) else None


def embedded_entitlements(app):
    shown = subprocess.run([CODESIGN, '--display', '--entitlements', '-', '--xml', str(app)],
                           stdout=subprocess.PIPE, check=True)
    try:
        return plistlib.loads(shown.stdout)
    except (plistlib.InvalidFileException, ExpatError) as error:
        raise ValueError('Signed app does not expose readable entitlements') from error


def sign_for_sideload(app):
    expected = sideload_entitlements(bundle_identifier(app))
    with tempfile.TemporaryDirectory() as folder:
        request = Path(folder) / 'sideload.entitlements'
        with request.open('wb') as stream:
            plistlib.dump(expected, stream)
        subprocess.run([CODESIGN, '--force', '--sign', '-', '--entitlements', str(request), str(app)], check=True)
    subprocess.run([CODESIGN, '--verify', '--strict', str(app)], check=True)
    if embedded_entitlements(app) != expected:
        raise ValueError('Signed app entitlements differ from the requested keychain access')
    return expected


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('app', type=Path)
    args = parser.parse_args()
    try:
        granted = sign_for_sideload(args.app)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
    print('Ad hoc signature carries keychain access for ' + granted['application-identifier']
          + '. It is not an Apple certificate signature.')


if __name__ == '__main__':
    main()
