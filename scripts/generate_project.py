#!/usr/bin/env python3
"""Generate Mural.xcodeproj using only Python's standard library."""
from pathlib import Path
import hashlib
import json

root = Path(__file__).resolve().parents[1] / 'apps' / 'ios'
objects = {}
def uid(name): return hashlib.sha1(name.encode()).hexdigest()[:24].upper()
def add(identifier, isa, **fields):
    i = uid(identifier); objects[i] = dict(isa=isa, **fields); return i
def encode(value):
    if isinstance(value, dict): return '{ ' + ' '.join(f'{k} = {encode(v)};' for k,v in value.items()) + ' }'
    if isinstance(value, list): return '( ' + ', '.join(encode(v) for v in value) + ', )' if value else '()'
    return json.dumps(str(value), ensure_ascii=False)

refs = []
def swift_sources(directory):
    sources = []
    for file in sorted((root/directory).rglob('*.swift'), key=Path.as_posix):
        path = file.relative_to(root).as_posix()
        ref = add(path, 'PBXFileReference', lastKnownFileType='sourcecode.swift', path=path, sourceTree='<group>')
        refs.append(ref)
        sources.append(add(path+'build', 'PBXBuildFile', fileRef=ref))
    return sources

sources = swift_sources('App')
testSources = swift_sources('AppTests')
uiSources = swift_sources('UITests')
asset = add('assets','PBXFileReference',lastKnownFileType='folder.assetcatalog',path='App/Assets.xcassets',sourceTree='<group>')
refs.append(asset)
privacy = add('privacy','PBXFileReference',lastKnownFileType='text.xml',path='App/PrivacyInfo.xcprivacy',sourceTree='<group>')
refs.append(privacy)
signing = add('signing','PBXFileReference',lastKnownFileType='text.xcconfig',path='Config/Signing.xcconfig',sourceTree='<group>')
refs.append(signing)
product = add('product','PBXFileReference',explicitFileType='wrapper.application',path='Mural.app',sourceTree='BUILT_PRODUCTS_DIR')
testProduct = add('testProduct','PBXFileReference',explicitFileType='wrapper.cfbundle',path='MuralTests.xctest',sourceTree='BUILT_PRODUCTS_DIR')
uiProduct = add('uiProduct','PBXFileReference',explicitFileType='wrapper.cfbundle',path='MuralUITests.xctest',sourceTree='BUILT_PRODUCTS_DIR')
products = add('products','PBXGroup',children=[product,testProduct,uiProduct],name='Products',sourceTree='<group>')
group = add('main','PBXGroup',children=refs+[products],sourceTree='<group>')
corePackage = add('corePackage','XCLocalSwiftPackageReference',relativePath='.')
core = add('core','XCSwiftPackageProductDependency',package=corePackage,productName='MuralCore')
frameworks = add('frameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[add('coreBuild','PBXBuildFile',productRef=core)],runOnlyForDeploymentPostprocessing=0)
sourcePhase = add('sources','PBXSourcesBuildPhase',buildActionMask=2147483647,files=sources,runOnlyForDeploymentPostprocessing=0)
resources = add('resources','PBXResourcesBuildPhase',buildActionMask=2147483647,files=[add('assetsBuild','PBXBuildFile',fileRef=asset),add('privacyBuild','PBXBuildFile',fileRef=privacy)],runOnlyForDeploymentPostprocessing=0)
common = {'SDKROOT':'iphoneos','IPHONEOS_DEPLOYMENT_TARGET':'17.0','SWIFT_VERSION':'5.0','CLANG_ENABLE_MODULES':'YES','CLANG_ENABLE_OBJC_ARC':'YES','SWIFT_STRICT_CONCURRENCY':'targeted'}
targetSettings = {'PRODUCT_BUNDLE_IDENTIFIER':'$(MURAL_BUNDLE_ID)','PRODUCT_NAME':'$(TARGET_NAME)','TARGETED_DEVICE_FAMILY':'1','GENERATE_INFOPLIST_FILE':'NO','INFOPLIST_FILE':'App/Info.plist','CODE_SIGN_STYLE':'Automatic','MARKETING_VERSION':'1.2.0','CURRENT_PROJECT_VERSION':'$(MURAL_BUILD_NUMBER)','ASSETCATALOG_COMPILER_APPICON_NAME':'AppIcon','ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME':'AccentColor','LD_RUNPATH_SEARCH_PATHS':['$(inherited)','@executable_path/Frameworks'],'ENABLE_PREVIEWS':'YES','SUPPORTED_PLATFORMS':'iphoneos iphonesimulator','SWIFT_ACTIVE_COMPILATION_CONDITIONS':'$(inherited)'}
def configs(prefix, settings):
    ids=[]
    for name in ['Debug','Release']:
        s=dict(settings)
        if prefix in ('target', 'tests'): s['OTHER_LDFLAGS'] = ['$(inherited)', '-weak_framework', 'Translation']
        if prefix=='project':
            s.update({'SWIFT_OPTIMIZATION_LEVEL':'-Onone' if name=='Debug' else '-O','DEBUG_INFORMATION_FORMAT':'dwarf' if name=='Debug' else 'dwarf-with-dsym'})
            if name=='Debug': s['SWIFT_ACTIVE_COMPILATION_CONDITIONS']='DEBUG'
        if prefix=='target' and name=='Debug': s['ENABLE_TESTABILITY']='YES'
        if prefix=='target' and name=='Release': s['EXCLUDED_SOURCE_FILE_NAMES']=['$(inherited)', 'SimulatorConversation.swift']
        fields = {'buildSettings':s,'name':name}
        if prefix in ['target', 'tests', 'uiTests']: fields['baseConfigurationReference'] = signing
        ids.append(add(prefix+name,'XCBuildConfiguration',**fields))
    return add(prefix+'configs','XCConfigurationList',buildConfigurations=ids,defaultConfigurationIsVisible=0,defaultConfigurationName='Release')
target=add('target','PBXNativeTarget',buildConfigurationList=configs('target',targetSettings),buildPhases=[sourcePhase,frameworks,resources],buildRules=[],dependencies=[],name='Mural',packageProductDependencies=[core],productName='Mural',productReference=product,productType='com.apple.product-type.application')
testCore = add('testCore','XCSwiftPackageProductDependency',package=corePackage,productName='MuralCore')
testFrameworks = add('testFrameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[add('testCoreBuild','PBXBuildFile',productRef=testCore)],runOnlyForDeploymentPostprocessing=0)
testSourcePhase = add('testSources','PBXSourcesBuildPhase',buildActionMask=2147483647,files=testSources,runOnlyForDeploymentPostprocessing=0)
testResources = add('testResources','PBXResourcesBuildPhase',buildActionMask=2147483647,files=[],runOnlyForDeploymentPostprocessing=0)
appProxy = add('appProxy','PBXContainerItemProxy',containerPortal=uid('project'),proxyType=1,remoteGlobalIDString=target,remoteInfo='Mural')
appDependency = add('appDependency','PBXTargetDependency',target=target,targetProxy=appProxy)
testSettings = {
    'PRODUCT_BUNDLE_IDENTIFIER':'$(MURAL_BUNDLE_ID).tests',
    'PRODUCT_NAME':'$(TARGET_NAME)',
    'GENERATE_INFOPLIST_FILE':'YES',
    'CODE_SIGN_STYLE':'Automatic',
    'TARGETED_DEVICE_FAMILY':'1',
    'TEST_HOST':'$(BUILT_PRODUCTS_DIR)/Mural.app/$(BUNDLE_EXECUTABLE_FOLDER_PATH)/Mural',
    'BUNDLE_LOADER':'$(TEST_HOST)',
    'LD_RUNPATH_SEARCH_PATHS':['$(inherited)','@executable_path/Frameworks','@loader_path/Frameworks'],
    'SUPPORTED_PLATFORMS':'iphoneos iphonesimulator',
}
tests = add('tests','PBXNativeTarget',buildConfigurationList=configs('tests',testSettings),buildPhases=[testSourcePhase,testFrameworks,testResources],buildRules=[],dependencies=[appDependency],name='MuralTests',packageProductDependencies=[testCore],productName='MuralTests',productReference=testProduct,productType='com.apple.product-type.bundle.unit-test')
uiSettings = {key:value for key,value in testSettings.items() if key not in ('TEST_HOST', 'BUNDLE_LOADER')}
uiSettings.update(PRODUCT_BUNDLE_IDENTIFIER='$(MURAL_BUNDLE_ID).uitests', TEST_TARGET_NAME='Mural')
uiSourcePhase = add('uiSources','PBXSourcesBuildPhase',buildActionMask=2147483647,files=uiSources,runOnlyForDeploymentPostprocessing=0)
uiFrameworks = add('uiFrameworks','PBXFrameworksBuildPhase',buildActionMask=2147483647,files=[],runOnlyForDeploymentPostprocessing=0)
uiResources = add('uiResources','PBXResourcesBuildPhase',buildActionMask=2147483647,files=[],runOnlyForDeploymentPostprocessing=0)
uiProxy = add('uiProxy','PBXContainerItemProxy',containerPortal=uid('project'),proxyType=1,remoteGlobalIDString=target,remoteInfo='Mural')
uiDependency = add('uiDependency','PBXTargetDependency',target=target,targetProxy=uiProxy)
uiTests = add('uiTests','PBXNativeTarget',buildConfigurationList=configs('uiTests',uiSettings),buildPhases=[uiSourcePhase,uiFrameworks,uiResources],buildRules=[],dependencies=[uiDependency],name='MuralUITests',packageProductDependencies=[],productName='MuralUITests',productReference=uiProduct,productType='com.apple.product-type.bundle.ui-testing')
project=add('project','PBXProject',attributes={'BuildIndependentTargetsInParallel':'YES','LastUpgradeCheck':'2640','TargetAttributes':{target:{'CreatedOnToolsVersion':'26.4'},tests:{'CreatedOnToolsVersion':'26.4','TestTargetID':target},uiTests:{'CreatedOnToolsVersion':'26.4','TestTargetID':target}}},buildConfigurationList=configs('project',common),compatibilityVersion='Xcode 14.0',developmentRegion='zh-Hans',hasScannedForEncodings=0,knownRegions=['zh-Hans','Base'],mainGroup=group,packageReferences=[corePackage],productRefGroup=products,projectDirPath='',projectRoot='',targets=[target,tests,uiTests])
folder=root/'Mural.xcodeproj';folder.mkdir(exist_ok=True)
folder.joinpath('project.pbxproj').write_text('// !$*UTF8*$!\n'+encode({'archiveVersion':1,'classes':{},'objectVersion':60,'objects':objects,'rootObject':project})+'\n', encoding='utf-8', newline='\n')
scheme=folder/'xcshareddata'/'xcschemes';scheme.mkdir(parents=True,exist_ok=True)
scheme.joinpath('Mural.xcscheme').write_text(f'''<?xml version="1.0" encoding="UTF-8"?>
<Scheme LastUpgradeVersion="2640" version="1.3">
<BuildAction parallelizeBuildables="YES" buildImplicitDependencies="YES"><BuildActionEntries><BuildActionEntry buildForTesting="YES" buildForRunning="YES" buildForProfiling="YES" buildForArchiving="YES" buildForAnalyzing="YES"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Mural.app" BlueprintName="Mural" ReferencedContainer="container:Mural.xcodeproj"/></BuildActionEntry></BuildActionEntries></BuildAction>
<TestAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" shouldUseLaunchSchemeArgsEnv="YES"><Testables><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{tests}" BuildableName="MuralTests.xctest" BlueprintName="MuralTests" ReferencedContainer="container:Mural.xcodeproj"/></TestableReference><TestableReference skipped="NO"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{uiTests}" BuildableName="MuralUITests.xctest" BlueprintName="MuralUITests" ReferencedContainer="container:Mural.xcodeproj"/></TestableReference></Testables></TestAction>
<LaunchAction buildConfiguration="Debug" selectedDebuggerIdentifier="Xcode.DebuggerFoundation.Debugger.LLDB" selectedLauncherIdentifier="Xcode.IDEFoundation.Launcher.LLDB" launchStyle="0" useCustomWorkingDirectory="NO" ignoresPersistentStateOnLaunch="NO" debugDocumentVersioning="YES" allowLocationSimulation="YES"><BuildableProductRunnable runnableDebuggingMode="0"><BuildableReference BuildableIdentifier="primary" BlueprintIdentifier="{target}" BuildableName="Mural.app" BlueprintName="Mural" ReferencedContainer="container:Mural.xcodeproj"/></BuildableProductRunnable></LaunchAction>
<ProfileAction buildConfiguration="Release" shouldUseLaunchSchemeArgsEnv="YES" savedToolIdentifier="" useCustomWorkingDirectory="NO" debugDocumentVersioning="YES"/>
<AnalyzeAction buildConfiguration="Debug"/><ArchiveAction buildConfiguration="Release" revealArchiveInOrganizer="YES"/>
</Scheme>''', encoding='utf-8', newline='\n')
print('Generated Mural.xcodeproj')
