#!/usr/bin/env python3
"""Insert the watch target into Runner.xcodeproj without changing iPhone signing."""
from pathlib import Path

PBX = Path(__file__).resolve().parents[1] / "Runner.xcodeproj" / "project.pbxproj"
text = PBX.read_text()
if "ONEFitnessWatch.app" in text:
    print("Watch target already present")
    raise SystemExit(0)

# Stable IDs so rebuilds stay reviewable.
IDS = {
    "watch_target": "A10F17E55A7C400100000001",
    "watch_product": "A10F17E55A7C400100000002",
    "watch_sources": "A10F17E55A7C400100000003",
    "watch_frameworks": "A10F17E55A7C400100000004",
    "watch_resources": "A10F17E55A7C400100000005",
    "watch_group": "A10F17E55A7C400100000006",
    "kit_group": "A10F17E55A7C400100000007",
    "embed_phase": "A10F17E55A7C400100000008",
    "embed_file": "A10F17E55A7C400100000009",
    "dep": "A10F17E55A7C40010000000A",
    "proxy": "A10F17E55A7C40010000000B",
    "watch_debug": "A10F17E55A7C40010000000C",
    "watch_release": "A10F17E55A7C40010000000D",
    "watch_profile": "A10F17E55A7C40010000000E",
    "watch_configs": "A10F17E55A7C40010000000F",
    "bridge_ref": "A10F17E55A7C400100000010",
    "bridge_build": "A10F17E55A7C400100000011",
    "wc_runner_ref": "A10F17E55A7C400100000012",
    "wc_runner_build": "A10F17E55A7C400100000013",
    "hk_watch_ref": "A10F17E55A7C400100000014",
    "hk_watch_build": "A10F17E55A7C400100000015",
    "wc_watch_ref": "A10F17E55A7C400100000016",
    "wc_watch_build": "A10F17E55A7C400100000017",
    "assets_ref": "A10F17E55A7C400100000018",
    "assets_build": "A10F17E55A7C400100000019",
    "info_ref": "A10F17E55A7C40010000001A",
    "ent_ref": "A10F17E55A7C40010000001B",
}

sources = [
    ("Models.swift", "ONEFitnessWorkoutKit/Sources/ONEFitnessWorkoutKit/Models.swift"),
    ("Rules.swift", "ONEFitnessWorkoutKit/Sources/ONEFitnessWorkoutKit/Rules.swift"),
    ("SessionEngine.swift", "ONEFitnessWorkoutKit/Sources/ONEFitnessWorkoutKit/SessionEngine.swift"),
    ("SampleData.swift", "ONEFitnessWorkoutKit/Sources/ONEFitnessWorkoutKit/SampleData.swift"),
    ("ONEFitnessWatchApp.swift", "ONEFitnessWatch/ONEFitnessWatchApp.swift"),
    ("Theme.swift", "ONEFitnessWatch/Theme.swift"),
    ("WatchSessionStore.swift", "ONEFitnessWatch/WatchSessionStore.swift"),
    ("HomeViews.swift", "ONEFitnessWatch/HomeViews.swift"),
    ("WorkoutViews.swift", "ONEFitnessWatch/WorkoutViews.swift"),
    ("KeychainStore.swift", "ONEFitnessWatch/KeychainStore.swift"),
    ("BackendClient.swift", "ONEFitnessWatch/BackendClient.swift"),
    ("WatchConnectivityBridge.swift", "ONEFitnessWatch/WatchConnectivityBridge.swift"),
    ("HealthWorkoutController.swift", "ONEFitnessWatch/HealthWorkoutController.swift"),
]
fonts = [
    "Montserrat-Regular.ttf",
    "Montserrat-Medium.ttf",
    "Montserrat-SemiBold.ttf",
    "Montserrat-Bold.ttf",
    "BebasNeue-Regular.ttf",
]

file_refs = []
build_files = []
source_entries = []
resource_entries = []
kit_children = []
watch_children = []

for i, (name, path) in enumerate(sources, start=1):
    ref = f"A10F17E55A7C4002000000{i:02X}"
    build = f"A10F17E55A7C4003000000{i:02X}"
    file_refs.append(
        f'\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; name = {name}; path = {path}; sourceTree = SOURCE_ROOT; }};'
    )
    build_files.append(
        f"\t\t{build} /* {name} in Sources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};"
    )
    source_entries.append(f"\t\t\t\t{build} /* {name} in Sources */,")
    if path.startswith("ONEFitnessWorkoutKit"):
        kit_children.append(f"\t\t\t\t{ref} /* {name} */,")
    else:
        watch_children.append(f"\t\t\t\t{ref} /* {name} */,")

for i, name in enumerate(fonts, start=1):
    ref = f"A10F17E55A7C4004000000{i:02X}"
    build = f"A10F17E55A7C4005000000{i:02X}"
    file_refs.append(
        f'\t\t{ref} /* {name} */ = {{isa = PBXFileReference; lastKnownFileType = file; name = {name}; path = ONEFitnessWatch/Fonts/{name}; sourceTree = SOURCE_ROOT; }};'
    )
    build_files.append(
        f"\t\t{build} /* {name} in Resources */ = {{isa = PBXBuildFile; fileRef = {ref} /* {name} */; }};"
    )
    resource_entries.append(f"\t\t\t\t{build} /* {name} in Resources */,")
    watch_children.append(f"\t\t\t\t{ref} /* {name} */,")

file_refs += [
    f'\t\t{IDS["watch_product"]} /* ONEFitnessWatch.app */ = {{isa = PBXFileReference; explicitFileType = wrapper.application; includeInIndex = 0; path = ONEFitnessWatch.app; sourceTree = BUILT_PRODUCTS_DIR; }};',
    f'\t\t{IDS["bridge_ref"]} /* WatchBridge.swift */ = {{isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = WatchBridge.swift; sourceTree = "<group>"; }};',
    f'\t\t{IDS["wc_runner_ref"]} /* WatchConnectivity.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = WatchConnectivity.framework; path = System/Library/Frameworks/WatchConnectivity.framework; sourceTree = SDKROOT; }};',
    f'\t\t{IDS["hk_watch_ref"]} /* HealthKit.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = HealthKit.framework; path = System/Library/Frameworks/HealthKit.framework; sourceTree = SDKROOT; }};',
    f'\t\t{IDS["wc_watch_ref"]} /* WatchConnectivity.framework */ = {{isa = PBXFileReference; lastKnownFileType = wrapper.framework; name = WatchConnectivity.framework; path = System/Library/Frameworks/WatchConnectivity.framework; sourceTree = SDKROOT; }};',
    f'\t\t{IDS["assets_ref"]} /* Assets.xcassets */ = {{isa = PBXFileReference; lastKnownFileType = folder.assetcatalog; name = Assets.xcassets; path = ONEFitnessWatch/Assets.xcassets; sourceTree = SOURCE_ROOT; }};',
    f'\t\t{IDS["info_ref"]} /* Info.plist */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.xml; name = Info.plist; path = ONEFitnessWatch/Info.plist; sourceTree = SOURCE_ROOT; }};',
    f'\t\t{IDS["ent_ref"]} /* ONEFitnessWatch.entitlements */ = {{isa = PBXFileReference; lastKnownFileType = text.plist.entitlements; name = ONEFitnessWatch.entitlements; path = ONEFitnessWatch/ONEFitnessWatch.entitlements; sourceTree = SOURCE_ROOT; }};',
]
build_files += [
    f'\t\t{IDS["bridge_build"]} /* WatchBridge.swift in Sources */ = {{isa = PBXBuildFile; fileRef = {IDS["bridge_ref"]} /* WatchBridge.swift */; }};',
    f'\t\t{IDS["wc_runner_build"]} /* WatchConnectivity.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {IDS["wc_runner_ref"]} /* WatchConnectivity.framework */; }};',
    f'\t\t{IDS["hk_watch_build"]} /* HealthKit.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {IDS["hk_watch_ref"]} /* HealthKit.framework */; }};',
    f'\t\t{IDS["wc_watch_build"]} /* WatchConnectivity.framework in Frameworks */ = {{isa = PBXBuildFile; fileRef = {IDS["wc_watch_ref"]} /* WatchConnectivity.framework */; }};',
    f'\t\t{IDS["assets_build"]} /* Assets.xcassets in Resources */ = {{isa = PBXBuildFile; fileRef = {IDS["assets_ref"]} /* Assets.xcassets */; }};',
    f'\t\t{IDS["embed_file"]} /* ONEFitnessWatch.app in Embed Watch Content */ = {{isa = PBXBuildFile; fileRef = {IDS["watch_product"]} /* ONEFitnessWatch.app */; settings = {{ATTRIBUTES = (RemoveHeadersOnCopy, ); }}; }};',
]

watch_children += [
    f'\t\t\t\t{IDS["assets_ref"]} /* Assets.xcassets */,',
    f'\t\t\t\t{IDS["info_ref"]} /* Info.plist */,',
    f'\t\t\t\t{IDS["ent_ref"]} /* ONEFitnessWatch.entitlements */,',
]

def watch_config(name, ident):
    return f"""
		{ident} /* {name} */ = {{
			isa = XCBuildConfiguration;
			buildSettings = {{
				ASSETCATALOG_COMPILER_APPICON_NAME = AppIcon;
				CODE_SIGN_ENTITLEMENTS = ONEFitnessWatch/ONEFitnessWatch.entitlements;
				CODE_SIGN_STYLE = Automatic;
				CURRENT_PROJECT_VERSION = 19;
				DEVELOPMENT_TEAM = F8PFG9JGKF;
				GENERATE_INFOPLIST_FILE = NO;
				INFOPLIST_FILE = ONEFitnessWatch/Info.plist;
				LD_RUNPATH_SEARCH_PATHS = (
					"$(inherited)",
					"@executable_path/Frameworks",
				);
				MARKETING_VERSION = 1.1.4;
				PRODUCT_BUNDLE_IDENTIFIER = com.onefitness.onefitness.watchkitapp;
				PRODUCT_NAME = ONEFitnessWatch;
				SDKROOT = watchos;
				SKIP_INSTALL = YES;
				SWIFT_VERSION = 5.0;
				TARGETED_DEVICE_FAMILY = 4;
				WATCHOS_DEPLOYMENT_TARGET = 10.0;
			}};
			name = {name};
		}};
"""

insert_build = "\n".join(build_files) + "\n"
text = text.replace("/* End PBXBuildFile section */", insert_build + "/* End PBXBuildFile section */")

insert_refs = "\n".join(file_refs) + "\n"
text = text.replace("/* End PBXFileReference section */", insert_refs + "/* End PBXFileReference section */")

text = text.replace(
    "\t\t\t\t74858FB21ED2DC5600515812 /* SocialShare.swift in Sources */,",
    "\t\t\t\t74858FB21ED2DC5600515812 /* SocialShare.swift in Sources */,\n"
    f"\t\t\t\t{IDS['bridge_build']} /* WatchBridge.swift in Sources */,",
)
text = text.replace(
    "\t\t\t\t74858FB31ED2DC5600515812 /* SocialShare.swift */,",
    "\t\t\t\t74858FB31ED2DC5600515812 /* SocialShare.swift */,\n"
    f"\t\t\t\t{IDS['bridge_ref']} /* WatchBridge.swift */,",
)
text = text.replace(
    "\t\t\t\t97C146EE1CF9000F007C117D /* Runner.app */,\n\t\t\t\t331C8081294A63A400263BE5 /* RunnerTests.xctest */,",
    "\t\t\t\t97C146EE1CF9000F007C117D /* Runner.app */,\n"
    "\t\t\t\t331C8081294A63A400263BE5 /* RunnerTests.xctest */,\n"
    f"\t\t\t\t{IDS['watch_product']} /* ONEFitnessWatch.app */,",
)
text = text.replace(
    "\t\t\t\t97C146F01CF9000F007C117D /* Runner */,\n",
    "\t\t\t\t97C146F01CF9000F007C117D /* Runner */,\n"
    f"\t\t\t\t{IDS['kit_group']} /* ONEFitnessWorkoutKit */,\n"
    f"\t\t\t\t{IDS['watch_group']} /* ONEFitnessWatch */,\n",
)
text = text.replace(
    "\t\t\t\t3B06AD1E1E4923F5004D2608 /* Thin Binary */,",
    f"\t\t\t\t{IDS['embed_phase']} /* Embed Watch Content */,\n"
    "\t\t\t\t3B06AD1E1E4923F5004D2608 /* Thin Binary */,",
)
text = text.replace(
    "\t\t\t\t4DDD229A681CBC91E979459F /* Pods_Runner.framework in Frameworks */,",
    "\t\t\t\t4DDD229A681CBC91E979459F /* Pods_Runner.framework in Frameworks */,\n"
    f"\t\t\t\t{IDS['wc_runner_build']} /* WatchConnectivity.framework in Frameworks */,",
)
text = text.replace(
    "\t\t\t\t97C146ED1CF9000F007C117D /* Runner */,\n\t\t\t\t331C8080294A63A400263BE5 /* RunnerTests */,",
    "\t\t\t\t97C146ED1CF9000F007C117D /* Runner */,\n"
    "\t\t\t\t331C8080294A63A400263BE5 /* RunnerTests */,\n"
    f"\t\t\t\t{IDS['watch_target']} /* ONEFitnessWatch */,",
)

groups = f"""
		{IDS["kit_group"]} /* ONEFitnessWorkoutKit */ = {{
			isa = PBXGroup;
			children = (
{chr(10).join(kit_children)}
			);
			name = ONEFitnessWorkoutKit;
			sourceTree = "<group>";
		}};
		{IDS["watch_group"]} /* ONEFitnessWatch */ = {{
			isa = PBXGroup;
			children = (
{chr(10).join(watch_children)}
			);
			name = ONEFitnessWatch;
			sourceTree = "<group>";
		}};
"""
text = text.replace("/* End PBXGroup section */", groups + "/* End PBXGroup section */")

text = text.replace(
    "/* End PBXFrameworksBuildPhase section */",
    f"""
		{IDS["watch_frameworks"]} /* Frameworks */ = {{
			isa = PBXFrameworksBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{IDS["hk_watch_build"]} /* HealthKit.framework in Frameworks */,
				{IDS["wc_watch_build"]} /* WatchConnectivity.framework in Frameworks */,
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXFrameworksBuildPhase section */
""",
)

text = text.replace(
    "/* End PBXResourcesBuildPhase section */",
    f"""
		{IDS["watch_resources"]} /* Resources */ = {{
			isa = PBXResourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
				{IDS["assets_build"]} /* Assets.xcassets in Resources */,
{chr(10).join(resource_entries)}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXResourcesBuildPhase section */
""",
)

text = text.replace(
    "/* End PBXSourcesBuildPhase section */",
    f"""
		{IDS["watch_sources"]} /* Sources */ = {{
			isa = PBXSourcesBuildPhase;
			buildActionMask = 2147483647;
			files = (
{chr(10).join(source_entries)}
			);
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXSourcesBuildPhase section */
""",
)

text = text.replace(
    "/* End PBXCopyFilesBuildPhase section */",
    f"""
		{IDS["embed_phase"]} /* Embed Watch Content */ = {{
			isa = PBXCopyFilesBuildPhase;
			buildActionMask = 2147483647;
			dstPath = "$(CONTENTS_FOLDER_PATH)/Watch";
			dstSubfolderSpec = 16;
			files = (
				{IDS["embed_file"]} /* ONEFitnessWatch.app in Embed Watch Content */,
			);
			name = "Embed Watch Content";
			runOnlyForDeploymentPostprocessing = 0;
		}};
/* End PBXCopyFilesBuildPhase section */
""",
)

text = text.replace(
    "/* End PBXNativeTarget section */",
    f"""
		{IDS["watch_target"]} /* ONEFitnessWatch */ = {{
			isa = PBXNativeTarget;
			buildConfigurationList = {IDS["watch_configs"]} /* Build configuration list for PBXNativeTarget "ONEFitnessWatch" */;
			buildPhases = (
				{IDS["watch_sources"]} /* Sources */,
				{IDS["watch_frameworks"]} /* Frameworks */,
				{IDS["watch_resources"]} /* Resources */,
			);
			buildRules = (
			);
			dependencies = (
			);
			name = ONEFitnessWatch;
			productName = ONEFitnessWatch;
			productReference = {IDS["watch_product"]} /* ONEFitnessWatch.app */;
			productType = "com.apple.product-type.application";
		}};
/* End PBXNativeTarget section */
""",
)

text = text.replace(
    "/* End PBXContainerItemProxy section */",
    f"""
		{IDS["proxy"]} /* PBXContainerItemProxy */ = {{
			isa = PBXContainerItemProxy;
			containerPortal = 97C146E61CF9000F007C117D /* Project object */;
			proxyType = 1;
			remoteGlobalIDString = {IDS["watch_target"]};
			remoteInfo = ONEFitnessWatch;
		}};
/* End PBXContainerItemProxy section */
""",
)

text = text.replace(
    "\t\t\tdependencies = (\n\t\t\t);\n\t\t\tname = Runner;",
    "\t\t\tdependencies = (\n"
    f"\t\t\t\t{IDS['dep']} /* PBXTargetDependency */,\n"
    "\t\t\t);\n\t\t\tname = Runner;",
)

text = text.replace(
    "/* End PBXTargetDependency section */",
    f"""
		{IDS["dep"]} /* PBXTargetDependency */ = {{
			isa = PBXTargetDependency;
			target = {IDS["watch_target"]} /* ONEFitnessWatch */;
			targetProxy = {IDS["proxy"]} /* PBXContainerItemProxy */;
		}};
/* End PBXTargetDependency section */
""",
)

text = text.replace(
    "/* End XCBuildConfiguration section */",
    watch_config("Debug", IDS["watch_debug"])
    + watch_config("Release", IDS["watch_release"])
    + watch_config("Profile", IDS["watch_profile"])
    + "/* End XCBuildConfiguration section */",
)

text = text.replace(
    "/* End XCConfigurationList section */",
    f"""
		{IDS["watch_configs"]} /* Build configuration list for PBXNativeTarget "ONEFitnessWatch" */ = {{
			isa = XCConfigurationList;
 marbuildConfigurations = (
				{IDS["watch_debug"]} /* Debug */,
				{IDS["watch_release"]} /* Release */,
				{IDS["watch_profile"]} /* Profile */,
			);
			defaultConfigurationIsVisible = 0;
			defaultConfigurationName = Release;
		}};
/* End XCConfigurationList section */
""".replace(" marbuildConfigurations", "\t\t\tbuildConfigurations"),
)

PBX.write_text(text)
print("Watch target inserted")
