"""Check the built app, not the source templates, before distribution."""

import argparse
import ipaddress
from pathlib import Path
import plistlib
import re
import subprocess
import sys
from urllib.parse import urlsplit
from xml.parsers.expat import ExpatError


def matches_minimum_os(value):
    return isinstance(value, str) and re.fullmatch(r'17(?:\.0){0,2}', value) is not None


def executable_slices(header_report):
    lines = header_report.splitlines()
    slices = []
    for index, line in enumerate(lines):
        if line.strip() != 'Mach header':
            continue
        if index + 2 >= len(lines) or lines[index + 1].split()[:5] != ['magic', 'cputype', 'cpusubtype', 'caps', 'filetype']:
            raise ValueError('Unrecognized Mach-O header in app executable')
        fields = lines[index + 2].split()
        if len(fields) < 5 or fields[0:2] != ['MH_MAGIC_64', 'ARM64'] or fields[4] != 'EXECUTE':
            raise ValueError('Every slice of Mural must be a 64-bit ARM executable, not a simulator architecture, library or object')
        arch = {'ALL': 'arm64', 'E': 'arm64e', 'ARM64E': 'arm64e'}.get(fields[2])
        if not arch or arch in slices:
            raise ValueError('Unsupported or duplicate ARM64 slice in Mural')
        slices.append(arch)
    if 'arm64' not in slices:
        raise ValueError('Missing generic arm64 executable slice')
    return slices


def binary_errors(report, arch='arm64'):
    errors = []
    if re.findall(r'^.* \[([^\]\r\n]+)\]:[ \t]*$', report, re.MULTILINE) != [arch]:
        errors.append(f'Expected exactly one {arch} slice in the dyld report')
    platform = re.search(r'^\s*iOS\s+(\d+(?:\.\d+){0,2})\s+(\d+(?:\.\d+){0,2})\s*$', report, re.MULTILINE | re.IGNORECASE)
    if not platform:
        errors.append('Missing iOS device build version (simulator binaries cannot ship)')
    else:
        def version(value):
            parts = tuple(int(part) for part in value.split('.'))
            return parts + (0,) * (3 - len(parts))
        if not matches_minimum_os(platform.group(1)):
            errors.append('Executable does not match the promised iOS 17.0 minimum')
        if version(platform.group(2)) < (26, 1, 0):
            errors.append('Archive was not built with the required iOS 26.1+ SDK')
    framework = '/System/Library/Frameworks/Translation.framework/Translation'
    links = [line.split() for line in report.splitlines() if line.strip().endswith(framework)]
    if not links or any(not {'weak-link', 'weak-import', 'weak_import', 'weak'}.intersection(link[:-1]) for link in links):
        errors.append('Apple Translation must be weak-linked for devices running iOS 17.0–17.3')
    return errors


def symbol_uuids(report):
    identifiers = {}
    pattern = r'UUID:\s+([0-9A-Fa-f]{8}(?:-[0-9A-Fa-f]{4}){3}-[0-9A-Fa-f]{12})\s+\(([^()\s]+)\)\s+.+'
    for line in report.splitlines():
        match = re.fullmatch(pattern, line.strip())
        if not match or match[2] in identifiers or not int(match[1].replace('-', ''), 16):
            raise ValueError('Invalid or duplicate slice in dwarfdump UUID report')
        identifiers[match[2]] = match[1].upper()
    if not identifiers:
        raise ValueError('Missing Mach-O UUIDs')
    return identifiers


def verify_archive_symbols(archive, binary, arches):
    symbols = archive / 'dSYMs/Mural.app.dSYM/Contents/Resources/DWARF/Mural'
    if not symbols.is_file():
        raise ValueError('Missing Mural.app.dSYM in archive; keep the symbols from the same Release build')

    def report(*args):
        return subprocess.run(['xcrun', *args], check=True, capture_output=True, text=True).stdout

    expected = symbol_uuids(report('dwarfdump', '--uuid', str(binary)))
    actual = symbol_uuids(report('dwarfdump', '--uuid', str(symbols)))
    if set(expected) != set(arches) or actual != expected:
        raise ValueError('Mural.app.dSYM UUIDs must match every archived executable slice')
    for arch in arches:
        layout = report('otool', '-arch', arch, '-hv', '-l', str(symbols))
        header = re.search(r'^\s*MH_MAGIC_64\s+ARM64\s+\S+\s+\S+\s+DSYM\s', layout, re.MULTILINE)
        sizes = re.findall(r'^\s*sectname __debug_info\s+segname __DWARF\s+addr 0x[\da-fA-F]+\s+size (0x[\da-fA-F]+)\s', layout, re.MULTILINE)
        if not header or len(sizes) != 1 or not int(sizes[0], 16):
            raise ValueError(f'{arch}: Mural.app.dSYM must contain DWARF debug information, not just a matching UUID')


def is_public_https_url(value):
    try:
        url = urlsplit(str(value))
        port = url.port
    except ValueError:
        return False
    host = (url.hostname or '').rstrip('.').lower()
    if (url.scheme != 'https' or not host or url.username is not None or url.password is not None
            or '$(' in url.geturl() or port == 0):
        return False
    try:
        ipaddress.ip_address(host)
        return False
    except ValueError:
        pass
    labels = host.split('.')
    valid_label = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
    if (len(labels) < 2 or any(not valid_label.fullmatch(label) for label in labels)
            or not re.search(r'[a-z]', labels[-1])):
        return False
    if (host in {'example.com', 'example.org', 'example.net'}
            or any(label in {'example', 'invalid', 'test', 'local'} for label in labels)
            or host.endswith('.localhost')):
        return False
    return True


def valid_submission_bundle_id(value):
    return (isinstance(value, str) and re.fullmatch(r'[A-Za-z0-9-]+(?:\.[A-Za-z0-9-]+)+', value) is not None
            and not {'example', 'invalid', 'test', 'local'}.intersection(value.lower().split('.')))


def submission_requirement(team_id, bundle_id):
    if not isinstance(team_id, str) or not re.fullmatch(r'[A-Z0-9]{10}', team_id):
        raise ValueError('Set --expected-team-id to the 10-character Apple Developer Team ID')
    if not valid_submission_bundle_id(bundle_id):
        raise ValueError('Set --expected-bundle-id to the registered App Store Bundle ID')
    return f'anchor apple generic and certificate leaf[subject.OU] = "{team_id}" and identifier "{bundle_id}"'


def verify_submission_identity(app, team_id, bundle_id):
    rule = submission_requirement(team_id, bundle_id)
    with (app / 'Info.plist').open('rb') as stream:
        if plistlib.load(stream).get('CFBundleIdentifier') != bundle_id:
            raise ValueError('Archive CFBundleIdentifier does not match --expected-bundle-id')
    codesign = '/usr/bin/codesign'
    subprocess.run([codesign, '--verify', '--deep', '--strict', app], check=True)
    subprocess.run([codesign, '--verify', '--strict', '-R=' + rule, app], check=True)
    displayed = subprocess.run([codesign, '--display', '--entitlements', '-', app], stdout=subprocess.PIPE, check=True)
    try:
        entitlements = plistlib.loads(displayed.stdout)
    except (plistlib.InvalidFileException, ExpatError) as error:
        raise ValueError('Missing or unreadable signing entitlements') from error
    if not isinstance(entitlements, dict) or entitlements.get('com.apple.developer.team-identifier') != team_id:
        raise ValueError('Signed team entitlement does not match --expected-team-id')
    app_id = entitlements.get('application-identifier')
    if not isinstance(app_id, str) or not re.fullmatch(r'[A-Z0-9]{10}\.' + re.escape(bundle_id), app_id):
        raise ValueError('Signed application-identifier entitlement does not match --expected-bundle-id')


def privacy_errors(privacy):
    if not isinstance(privacy, dict):
        return ['Privacy manifest must be a dictionary']
    errors = []
    if privacy.get('NSPrivacyTracking') is not False:
        errors.append('Unexpected privacy tracking declaration')
    if privacy.get('NSPrivacyTrackingDomains') != []:
        errors.append('Privacy manifest must not declare tracking domains')
    required_api = 'NSPrivacyAccessedAPICategoryUserDefaults'
    api_declarations = privacy.get('NSPrivacyAccessedAPITypes')
    if api_declarations != [{'NSPrivacyAccessedAPIType': required_api, 'NSPrivacyAccessedAPITypeReasons': ['CA92.1']}]:
        errors.append('Required-reason API declarations must contain only UserDefaults with reason CA92.1')
    declarations = privacy.get('NSPrivacyCollectedDataTypes')
    if not isinstance(declarations, list):
        errors.append('Missing collected data type declarations')
        return errors
    expected_type = 'NSPrivacyCollectedDataTypeOtherUserContent'
    found_user_content = False
    for declaration in declarations:
        if not isinstance(declaration, dict):
            errors.append('Invalid collected data type declaration')
            continue
        data_type = declaration.get('NSPrivacyCollectedDataType')
        if data_type != expected_type:
            errors.append(f'Unexpected collected data type identifier: {data_type}; expected only {expected_type}')
            continue
        if found_user_content:
            errors.append(f'Duplicate collected data type: {data_type}')
        found_user_content = True
        if declaration.get('NSPrivacyCollectedDataTypeLinked') is not True:
            errors.append(f'{data_type} must be declared as linked under the current disclosure')
        if declaration.get('NSPrivacyCollectedDataTypeTracking') is not False:
            errors.append(f'{data_type} must declare tracking as false')
        purposes = declaration.get('NSPrivacyCollectedDataTypePurposes')
        if purposes != ['NSPrivacyCollectedDataTypePurposeAppFunctionality']:
            errors.append(f'{data_type} collection purposes must contain only app functionality')
    if not found_user_content:
        errors.append(f'Missing collected data type: {expected_type}')
    return errors


def archive_product_errors(archive, info):
    try:
        with (archive / 'Info.plist').open('rb') as stream:
            manifest = plistlib.load(stream)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
        return ['Missing or unreadable archive Info.plist; recreate the application archive with Xcode']
    product = manifest.get('ApplicationProperties') if isinstance(manifest, dict) else None
    if not isinstance(product, dict):
        return ['Missing ApplicationProperties in archive Info.plist; expected an iOS app archive, not a generic archive']
    errors = []
    if product.get('ApplicationPath') != 'Applications/Mural.app':
        errors.append('Archive ApplicationPath must point to Applications/Mural.app')
    for key in ('CFBundleIdentifier', 'CFBundleShortVersionString', 'CFBundleVersion'):
        value = product.get(key)
        if not isinstance(value, str) or not value.strip() or value != info.get(key):
            errors.append(f'Archive ApplicationProperties.{key} must match the value in Mural.app/Info.plist')
    return errors


def build_components(value):
    if not isinstance(value, str) or re.fullmatch(r'[0-9]+(?:\.[0-9]+){0,2}', value) is None:
        return None
    parts = tuple(int(part) for part in value.split('.'))
    return parts + (0,) * (3 - len(parts))


def metadata_errors(archive, submission=False, last_uploaded_build=None, expected_version=None):
    app = archive / 'Products' / 'Applications' / 'Mural.app'
    errors = []
    for name in ('Mural', 'Assets.car', 'PrivacyInfo.xcprivacy', 'Info.plist'):
        if not (app / name).is_file():
            errors.append(f'Missing bundled file: {name}')
    if (app / 'Frameworks' / 'WebRTC.framework').exists():
        errors.append('Archived legacy WebRTC framework')
    if errors:
        return errors
    with (app / 'Info.plist').open('rb') as stream:
        info = plistlib.load(stream)
    if not isinstance(info, dict):
        return ['Mural.app/Info.plist must be a dictionary']
    errors.extend(archive_product_errors(archive, info))
    with (app / 'PrivacyInfo.xcprivacy').open('rb') as stream:
        privacy = plistlib.load(stream)
    errors.extend(privacy_errors(privacy))
    if not matches_minimum_os(info.get('MinimumOSVersion')):
        errors.append('MinimumOSVersion must match the promised iOS 17.0 minimum')
    if info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
        errors.append('CFBundleSupportedPlatforms must contain only iPhoneOS')
    families = info.get('UIDeviceFamily')
    if families != [1] or type(families[0]) is not int:
        errors.append('UIDeviceFamily must contain only the iPhone family (integer 1)')
    if info.get('CFBundleExecutable') != 'Mural':
        errors.append('CFBundleExecutable must name the bundled Mural executable')
    if info.get('CFBundlePackageType') != 'APPL':
        errors.append('CFBundlePackageType must be APPL')
    primary_icon = info.get('CFBundleIcons', {}).get('CFBundlePrimaryIcon', {})
    if primary_icon.get('CFBundleIconName') != 'AppIcon':
        errors.append('Missing compiled AppIcon declaration')
    for key in ('NSMicrophoneUsageDescription', 'NSSpeechRecognitionUsageDescription', 'NSLocalNetworkUsageDescription'):
        value = info.get(key)
        if (not isinstance(value, str) or not any(char.isprintable() and not char.isspace() for char in value)
                or any(marker in value for marker in ('$(', '${', '\x00'))):
            errors.append(f'{key} must be a nonempty user-facing string without unresolved build settings or NUL characters')
    transport_security = info.get('NSAppTransportSecurity', {})
    if (not isinstance(transport_security, dict) or set(transport_security) != {'NSAllowsLocalNetworking'}
            or transport_security['NSAllowsLocalNetworking'] is not True):
        errors.append('App Transport Security must contain only NSAllowsLocalNetworking with the plist boolean true')
    version = info.get('CFBundleShortVersionString')
    if not isinstance(version, str) or not re.fullmatch(r'[0-9]+\.[0-9]+\.[0-9]+', version):
        errors.append('Invalid CFBundleShortVersionString')
    candidate = build_components(info.get('CFBundleVersion'))
    if candidate is None:
        errors.append('Invalid CFBundleVersion')
    if submission:
        if expected_version is not None and version != expected_version:
            errors.append(f'Archived CFBundleShortVersionString {version!r} does not match the intended App Store version {expected_version!r}; check the selected archive and upload history')
        elif last_uploaded_build is not None:
            previous = build_components(last_uploaded_build)
            if previous is None:
                errors.append('Invalid --last-uploaded-build: enter the highest uploaded numeric build for this app version')
            elif candidate is not None and candidate <= previous:
                errors.append(f'Archived CFBundleVersion {info["CFBundleVersion"]} must be higher than the uploaded build {last_uploaded_build}; increase MURAL_BUILD_NUMBER and archive again')
        bundle_id = info.get('CFBundleIdentifier', '')
        if not valid_submission_bundle_id(bundle_id):
            errors.append('Set the registered MURAL_BUNDLE_ID')
        for key in ('MuralPrivacyURL', 'MuralSupportURL'):
            if not is_public_https_url(info.get(key, '')):
                errors.append(f'Set a public HTTPS {key} in the archive')
    return errors


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('archive', type=Path)
    parser.add_argument('--submission', action='store_true')
    parser.add_argument('--expected-team-id', help='Apple Developer Team ID for this submission')
    parser.add_argument('--expected-bundle-id', help='Bundle ID of the intended App Store listing')
    parser.add_argument('--expected-version', help='Marketing version of the intended App Store release')
    baseline = parser.add_mutually_exclusive_group()
    baseline.add_argument('--last-uploaded-build', help='Highest build already uploaded for this iOS app and marketing version')
    baseline.add_argument('--first-upload', action='store_true', help='Confirm no builds have been uploaded for this iOS app and marketing version')
    args = parser.parse_args()
    if args.submission and not (args.expected_team_id and args.expected_bundle_id):
        parser.error('--submission requires --expected-team-id and --expected-bundle-id')
    if args.submission and not args.expected_version:
        parser.error('--submission requires --expected-version from the intended App Store release')
    has_baseline = args.first_upload or args.last_uploaded_build is not None
    if args.submission and not has_baseline:
        parser.error('--submission requires --last-uploaded-build or --first-upload')
    if not args.submission and (args.expected_team_id or args.expected_bundle_id or args.expected_version is not None or has_baseline):
        parser.error('Signing identity and upload history checks require --submission')
    try:
        errors = metadata_errors(args.archive, args.submission, args.last_uploaded_build, args.expected_version)
        if errors:
            sys.exit('\n'.join(errors))
        binary = args.archive / 'Products/Applications/Mural.app/Mural'
        headers = subprocess.run(['xcrun', 'otool', '-arch', 'all', '-hv', str(binary)],
                                 check=True, capture_output=True, text=True)
        arches = executable_slices(headers.stdout)
        for arch in arches:
            report = subprocess.run(['xcrun', 'dyld_info', '-arch', arch, '-platform', '-linked_dylibs', str(binary)],
                                    check=True, capture_output=True, text=True)
            errors = binary_errors(report.stdout, arch)
            if errors:
                sys.exit(f'{arch}: ' + '\n'.join(errors))
        verify_archive_symbols(args.archive, binary, arches)
        if args.submission:
            verify_submission_identity(binary.parent, args.expected_team_id, args.expected_bundle_id)
    except (OSError, ValueError, plistlib.InvalidFileException, subprocess.CalledProcessError) as error:
        sys.exit(str(error))
    print('Archive checks passed. App Store validation and device checks are separate.')


if __name__ == '__main__':
    main()
