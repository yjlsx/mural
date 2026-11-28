import contextlib
import io
from pathlib import Path
import runpy
import shutil
import tempfile
import unittest
import xml.etree.ElementTree as ET


GENERATOR = Path(__file__).resolve().parents[1] / "generate_project.py"


class ProjectGenerationTests(unittest.TestCase):
    def test_app_ships_without_remote_sdks(self):
        objects = self.generate()
        packages = [v for v in objects.values() if v['isa'] == 'XCRemoteSwiftPackageReference']
        self.assertEqual(packages, [])
        app = self.target(objects, 'Mural')
        products = [objects[k]['productName'] for k in app['packageProductDependencies']]
        self.assertEqual(products, ['MuralCore'])

    def test_project_supports_ios_17_devices(self):
        objects = self.generate()
        settings = [value['buildSettings'] for value in objects.values()
                    if value['isa'] == 'XCBuildConfiguration'
                    and 'IPHONEOS_DEPLOYMENT_TARGET' in value['buildSettings']]
        self.assertTrue(settings)
        self.assertTrue(all(value['IPHONEOS_DEPLOYMENT_TARGET'] == '17.0'
                            for value in settings))

    def test_translation_framework_is_weak_linked_for_ios_17(self):
        objects = self.generate()
        for target_name in ('Mural', 'MuralTests'):
            target = self.target(objects, target_name)
            configs = objects[target['buildConfigurationList']]['buildConfigurations']
            for config in configs:
                flags = objects[config]['buildSettings']['OTHER_LDFLAGS']
                self.assertIn('-weak_framework', flags)
                self.assertIn('Translation', flags)

    def setUp(self):
        self.workspace = tempfile.TemporaryDirectory()
        self.addCleanup(self.workspace.cleanup)
        root = Path(self.workspace.name)
        self.generator = root / "scripts" / "generate_project.py"
        self.generator.parent.mkdir()
        shutil.copyfile(GENERATOR, self.generator)
        self.ios = root / "apps" / "ios"
        (self.ios / "App").mkdir(parents=True)
        (self.ios / "AppTests").mkdir()
        (self.ios / "UITests").mkdir()
        (self.ios / "Legacy" / "App").mkdir(parents=True)
        (self.ios / "App" / "Screen.swift").write_text("import SwiftUI\n")
        (self.ios / "Legacy" / "App" / "RetiredScreen.swift").write_text("import SwiftUI\n")
        (self.ios / "AppTests" / "StoreTests.swift").write_text("import XCTest\n")
        (self.ios / "UITests" / "SmokeTests.swift").write_text("import XCTest\n")

    def generate(self):
        with contextlib.redirect_stdout(io.StringIO()):
            result = runpy.run_path(str(self.generator))
        return result["objects"]

    @staticmethod
    def target(objects, name):
        return next(
            (value for value in objects.values()
             if value["isa"] == "PBXNativeTarget" and value["name"] == name),
            None,
        )

    @staticmethod
    def source_paths(objects, target):
        phases = [objects[key] for key in target["buildPhases"]]
        phase = next(value for value in phases if value["isa"] == "PBXSourcesBuildPhase")
        return [objects[objects[key]["fileRef"]]["path"] for key in phase["files"]]

    def test_app_sources_are_relative_and_exclude_native_tests(self):
        objects = self.generate()
        app = self.target(objects, "Mural")
        self.assertEqual(self.source_paths(objects, app), ["App/Screen.swift"])
        self.assertNotIn("Legacy/App/RetiredScreen.swift", self.source_paths(objects, app))

    def test_native_tests_have_separate_hosted_target_and_sources(self):
        objects = self.generate()
        tests = self.target(objects, "MuralTests")
        self.assertIsNotNone(tests, "Native tests are missing from the Xcode project")
        self.assertEqual(tests["productType"], "com.apple.product-type.bundle.unit-test")
        self.assertEqual(self.source_paths(objects, tests), ["AppTests/StoreTests.swift"])
        configs = objects[tests["buildConfigurationList"]]["buildConfigurations"]
        for key in configs:
            settings = objects[key]["buildSettings"]
            self.assertEqual(settings["TEST_HOST"], "$(BUILT_PRODUCTS_DIR)/Mural.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Mural")
            self.assertEqual(settings["BUNDLE_LOADER"], "$(TEST_HOST)")
        dependency = objects[tests["dependencies"][0]]
        self.assertEqual(objects[dependency["target"]]["name"], "Mural")

    def test_all_native_test_sources_are_in_the_test_target_only(self):
        objects = self.generate()
        app = self.target(objects, "Mural")
        tests = self.target(objects, "MuralTests")
        expected = sorted(str(path.relative_to(self.ios)).replace("\\", "/") for path in (self.ios / "AppTests").rglob("*.swift"))
        self.assertEqual(sorted(self.source_paths(objects, tests)), expected)
        self.assertNotIn("AppTests/StoreTests.swift", self.source_paths(objects, app))

    def test_ui_tests_launch_real_app_without_host_injection(self):
        objects = self.generate()
        ui_tests = self.target(objects, 'MuralUITests')
        self.assertEqual(ui_tests['productType'], 'com.apple.product-type.bundle.ui-testing')
        self.assertEqual(self.source_paths(objects, ui_tests), ['UITests/SmokeTests.swift'])
        self.assertEqual(objects[objects[ui_tests['dependencies'][0]]['target']]['name'], 'Mural')
        for config in objects[ui_tests['buildConfigurationList']]['buildConfigurations']:
            settings = objects[config]['buildSettings']
            self.assertEqual(settings['TEST_TARGET_NAME'], 'Mural')
            self.assertNotIn('TEST_HOST', settings)
            self.assertNotIn('BUNDLE_LOADER', settings)

    def test_project_contains_only_app_and_test_targets(self):
        objects = self.generate()
        project = next(value for value in objects.values() if value["isa"] == "PBXProject")
        targets = [objects[key] for key in project["targets"]]
        self.assertEqual(sorted(target["name"] for target in targets), ["Mural", "MuralTests", "MuralUITests"])

    def test_shared_scheme_runs_both_test_bundles_but_archives_only_app(self):
        objects = self.generate()
        scheme = ET.parse(self.ios / "Mural.xcodeproj" / "xcshareddata" / "xcschemes" / "Mural.xcscheme")
        testables = scheme.findall("./TestAction/Testables/TestableReference")
        self.assertEqual(len(testables), 2)
        enabled = set()
        for testable in testables:
            self.assertEqual(testable.attrib['skipped'], 'NO')
            reference = testable.find('BuildableReference')
            target = objects[reference.attrib['BlueprintIdentifier']]
            self.assertEqual(reference.attrib['BuildableName'], objects[target['productReference']]['path'])
            enabled.add(target['name'])
        self.assertEqual(enabled, {'MuralTests', 'MuralUITests'})
        archived = scheme.findall("./BuildAction/BuildActionEntries/BuildActionEntry[@buildForArchiving='YES']/BuildableReference")
        self.assertEqual([reference.attrib['BuildableName'] for reference in archived], ['Mural.app'])

    def test_debug_app_supports_testable_import(self):
        objects = self.generate()
        app = self.target(objects, "Mural")
        configs = objects[app["buildConfigurationList"]]["buildConfigurations"]
        debug = next(objects[key] for key in configs if objects[key]["name"] == "Debug")
        self.assertEqual(debug["buildSettings"].get("ENABLE_TESTABILITY"), "YES")

    def test_simulator_conversation_fixture_is_excluded_from_release(self):
        objects = self.generate()

        def configurations(owner):
            keys = objects[owner['buildConfigurationList']]['buildConfigurations']
            return {objects[key]['name']: objects[key]['buildSettings'] for key in keys}

        project = configurations(next(value for value in objects.values() if value['isa'] == 'PBXProject'))
        app = configurations(self.target(objects, 'Mural'))
        self.assertIn('DEBUG', project['Debug']['SWIFT_ACTIVE_COMPILATION_CONDITIONS'].split())
        self.assertNotIn('DEBUG', project['Release'].get('SWIFT_ACTIVE_COMPILATION_CONDITIONS', '').split())
        self.assertEqual(app['Debug']['SWIFT_ACTIVE_COMPILATION_CONDITIONS'], '$(inherited)')
        self.assertNotIn('SimulatorConversation.swift', app['Debug'].get('EXCLUDED_SOURCE_FILE_NAMES', []))
        self.assertIn('SimulatorConversation.swift', app['Release']['EXCLUDED_SOURCE_FILE_NAMES'])

    def test_app_bundles_privacy_manifest_as_resource(self):
        objects = self.generate()
        app = self.target(objects, "Mural")
        phases = [objects[key] for key in app["buildPhases"]]
        resources = next(value for value in phases if value["isa"] == "PBXResourcesBuildPhase")
        paths = [objects[objects[key]["fileRef"]]["path"] for key in resources["files"]]
        self.assertIn("App/PrivacyInfo.xcprivacy", paths)

    def test_regeneration_is_byte_for_byte_deterministic(self):
        self.generate()
        project = self.ios / "Mural.xcodeproj" / "project.pbxproj"
        first = project.read_bytes()
        self.generate()
        self.assertEqual(project.read_bytes(), first)

    def test_generation_never_copies_signing_team_into_local_settings(self):
        project = self.ios / "Mural.xcodeproj" / "project.pbxproj"
        project.parent.mkdir()
        project.write_text("DEVELOPMENT_TEAM = ABC1234567;\n")
        local_settings = self.ios / "Config" / "Local.xcconfig"
        local_settings.parent.mkdir()
        local_settings.write_text("DEVELOPMENT_TEAM = MYTEAM1234\n")

        self.generate()

        self.assertEqual(local_settings.read_text(), "DEVELOPMENT_TEAM = MYTEAM1234\n")

    def test_generated_files_use_utf8_and_lf_on_every_platform(self):
        self.generate()
        for path in [self.ios / "Mural.xcodeproj" / "project.pbxproj",
                     self.ios / "Mural.xcodeproj" / "xcshareddata" / "xcschemes" / "Mural.xcscheme"]:
            with self.subTest(path=path.name):
                content = path.read_bytes()
                content.decode("utf-8")
                self.assertNotIn(b"\r", content)

    def test_app_sources_are_all_covered_and_core_uses_local_package(self):
        objects = self.generate()
        app = self.target(objects, "Mural")
        expected = sorted(str(path.relative_to(self.ios)).replace("\\", "/") for path in (self.ios / "App").rglob("*.swift"))
        self.assertEqual(sorted(self.source_paths(objects, app)), expected)

        project = next(value for value in objects.values() if value["isa"] == "PBXProject")
        package_refs = [objects[key] for key in project["packageReferences"]]
        self.assertTrue(any(ref["isa"] == "XCLocalSwiftPackageReference" and ref["relativePath"] == "." for ref in package_refs))


if __name__ == "__main__":
    unittest.main()
