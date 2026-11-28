"""Run the compatibility cases on an installed iOS 17.x iPhone simulator and verify the fresh xcresult."""

import json
from pathlib import Path
import subprocess
import sys
import tempfile

from check_conversation_results import IOS17_BUNDLES, verify
from select_simulator import available_iphone


ROOT = Path(__file__).resolve().parents[1]


def run():
    device = available_iphone((17, 0), ios_major=17)
    build = ROOT / '.build'
    build.mkdir(exist_ok=True)
    result = Path(tempfile.mkdtemp(prefix='ios17-', dir=build)) / 'Mural.xcresult'
    print(f'iOS 17 simulator: {device}\nResult bundle: {result}', flush=True)
    selected = [f'-only-testing:{bundle}/{case.removesuffix("()")}'
                for bundle, _, cases in IOS17_BUNDLES for case in cases]
    subprocess.run([
        'xcodebuild', '-project', 'apps/ios/Mural.xcodeproj', '-scheme', 'Mural', '-configuration', 'Debug',
        '-destination', f'platform=iOS Simulator,id={device}', '-parallel-testing-enabled', 'NO',
        '-derivedDataPath', str(build / 'IOS17DerivedData'), '-resultBundlePath', str(result), *selected,
        'CODE_SIGNING_ALLOWED=YES', 'CODE_SIGN_IDENTITY=-', 'CODE_SIGN_STYLE=Manual', 'DEVELOPMENT_TEAM=', 'test',
    ], cwd=ROOT, check=True)
    report = json.loads(subprocess.check_output(['xcrun', 'xcresulttool', 'get', 'test-results', 'tests', '--path', str(result)]))
    errors = verify(report, ios17=True, expected_device=device)
    if errors:
        raise ValueError('\n'.join(errors))
    print(f"All required compatibility cases passed on iOS {report['devices'][0]['osVersion']} Simulator.")


if __name__ == '__main__':
    try:
        run()
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        sys.exit(f'iOS 17 compatibility check did not pass: {error}')
