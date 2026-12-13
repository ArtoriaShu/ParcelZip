#!/usr/bin/env python3
"""Generate a relocatable Xcode project with stable object IDs and a shared scheme."""
import hashlib
import json
from pathlib import Path
import re
import xml.etree.ElementTree as ET

ROOT = Path(__file__).resolve().parents[1]
PROJECT = ROOT / "ParcelZip.xcodeproj"
APP = "ParcelZip"
EXT = "ParcelZipFinderSync"


def identifier(key):
    return hashlib.sha256(key.encode()).hexdigest()[:24].upper()


def encode(value, indent=0):
    pad = "\t" * indent
    if isinstance(value, list):
        if not value:
            return "()"
        entries = "".join("\n" + pad + "\t" + encode(item, indent + 1) + "," for item in value)
        return "(" + entries + "\n" + pad + ")"
    if isinstance(value, dict):
        entries = "".join("\n" + pad + "\t" + encode(key) + " = " + encode(item, indent + 1) + ";"
                          for key, item in value.items())
        return "{" + entries + "\n" + pad + "}"
    if isinstance(value, int):
        return str(value)
    return value if re.fullmatch(r"[\w./]+", value, re.ASCII) else json.dumps(value, ensure_ascii=False)


def generate():
    objects = {}

    def add(key, isa, **fields):
        ref = identifier(key)
        if ref in objects:
            raise ValueError(f"duplicate project object {key}")
        objects[ref] = dict(isa=isa, **fields)
        return ref

    def group(name, children):
        return add("group:" + name, "PBXGroup", name=name, children=children, sourceTree="<group>")

    def product(name, suffix, kind):
        return add("product:" + name, "PBXFileReference", explicitFileType=kind, includeInIndex=0,
                   path=name + suffix, sourceTree="BUILT_PRODUCTS_DIR")

    products = {APP: product(APP, ".app", "wrapper.application"), EXT: product(EXT, ".appex", "wrapper.app-extension")}
    files = {}
    sources = {}
    groups = []

    def file(path, kind):
        ref = add("file:" + path, "PBXFileReference", lastKnownFileType=kind, path=path, sourceTree="SOURCE_ROOT")
        files[path] = ref
        return ref

    for directory in ("Shared", APP, EXT):
        swift_paths = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / directory).rglob("*.swift"))
        c_paths = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / directory).rglob("*.c"))
        h_paths = sorted(p.relative_to(ROOT).as_posix() for p in (ROOT / directory).rglob("*.h"))
        sources[directory] = swift_paths + c_paths
        children = (
            [file(path, "sourcecode.swift") for path in swift_paths]
            + [file(path, "sourcecode.c.c") for path in c_paths]
            + [file(path, "sourcecode.c.h") for path in h_paths]
        )
        if directory != "Shared":
            children += [file(f"{directory}/Info.plist", "text.plist.xml"),
                         file(f"{directory}/{directory}.entitlements", "text.plist.entitlements")]
        groups.append(group(directory, children))
    bin_path, sfx_path, icon_path = "Resources/Bin/7zz", "Resources/Bin/7z.sfx", "Resources/AppIcon.icns"
    lproj_dirs = sorted(
        p.relative_to(ROOT).as_posix()
        for p in (ROOT / "Resources" / "Localization").glob("*.lproj")
        if p.is_dir()
    )
    # highlight.js + ParcelZip entry point, shared with the Windows WebUI (same tokens and colours).
    highlight_paths = ["../shared/vendor/highlight/highlight.min.js", "../shared/vendor/highlight/parcel-highlight.js"]
    resource_children = [file(bin_path, "compiled.mach-o.executable"), file(sfx_path, "file"),
                         file(icon_path, "image.icns")]
    resource_children += [file(path, "sourcecode.javascript") for path in highlight_paths]
    for lproj in lproj_dirs:
        resource_children.append(file(lproj, "folder"))
    groups.append(group("Resources", resource_children))
    frameworks = {name: add("framework:" + name, "PBXFileReference", lastKnownFileType="wrapper.framework",
                            name=name + ".framework", path=f"System/Library/Frameworks/{name}.framework", sourceTree="SDKROOT")
                  for name in ("Cocoa", "FinderSync", "AVKit", "AVFoundation", "PDFKit", "Quartz", "WebKit", "CoreText", "JavaScriptCore")}
    groups.append(group("Frameworks", list(frameworks.values())))
    product_group = group("Products", list(products.values()))
    groups.append(product_group)
    main_group = group("ParcelZip Workspace", groups)

    def config_list(owner, options):
        configs = []
        for variant in ("Debug", "Release"):
            settings = dict(options)
            if owner == "Project":
                if variant == "Debug":
                    settings.update(SWIFT_OPTIMIZATION_LEVEL="-Onone", DEBUG_INFORMATION_FORMAT="dwarf",
                                    SWIFT_ACTIVE_COMPILATION_CONDITIONS="$(inherited) DEBUG", ENABLE_TESTABILITY="YES")
                else:
                    settings.update(SWIFT_COMPILATION_MODE="wholemodule", SWIFT_OPTIMIZATION_LEVEL="-O",
                                    GCC_OPTIMIZATION_LEVEL="3",
                                    DEBUG_INFORMATION_FORMAT="dwarf-with-dsym")
            configs.append(add(f"config:{owner}:{variant}", "XCBuildConfiguration", buildSettings=settings, name=variant))
        return add("configuration-list:" + owner, "XCConfigurationList", buildConfigurations=configs,
                   defaultConfigurationIsVisible=0, defaultConfigurationName="Release")

    config = config_list("Project", dict(ARCHS="arm64", SDKROOT="macosx", MACOSX_DEPLOYMENT_TARGET="14.0",
                                        SWIFT_VERSION="6.0",
                                        CLANG_ENABLE_MODULES="YES", CLANG_ENABLE_OBJC_ARC="YES"))
    project_id = identifier("project")
    ext_target = identifier("target:" + EXT)
    proxy = add("extension:proxy", "PBXContainerItemProxy", containerPortal=project_id, proxyType=1,
                remoteGlobalIDString=ext_target, remoteInfo=EXT)
    dependency = add("extension:dependency", "PBXTargetDependency", target=ext_target, targetProxy=proxy)

    def build_file(owner, key, ref, **fields):
        return add(f"build-file:{owner}:{key}", "PBXBuildFile", fileRef=ref, **fields)

    def phase(owner, kind, key, entries, **fields):
        return add(f"phase:{owner}:{key}", kind, buildActionMask=2147483647, files=entries,
                   runOnlyForDeploymentPostprocessing=0, **fields)

    targets = []
    for name in (APP, EXT):
        is_app = name == APP
        paths = sources["Shared"] + sources[name]
        source_entries = [build_file(name, path, files[path]) for path in paths]
        app_frameworks = {"Cocoa", "AVKit", "AVFoundation", "PDFKit", "Quartz", "WebKit", "CoreText", "JavaScriptCore"}
        ext_frameworks = {"Cocoa", "FinderSync"}
        links = [build_file(name, fw, ref) for fw, ref in frameworks.items()
                 if fw in (app_frameworks if is_app else ext_frameworks)]
        phases = [phase(name, "PBXSourcesBuildPhase", "Sources", source_entries),
                  phase(name, "PBXFrameworksBuildPhase", "Frameworks", links)]
        lproj_build_files = [build_file(name, lproj, files[lproj]) for lproj in lproj_dirs]
        if is_app:
            phases.append(phase(name, "PBXResourcesBuildPhase", "Resources", [build_file(name, icon_path, files[icon_path])]
                                + [build_file(name, path, files[path]) for path in highlight_paths] + lproj_build_files))
            phases.append(phase(name, "PBXCopyFilesBuildPhase", "Engine",
                                [build_file(name, bin_path, files[bin_path]), build_file(name, sfx_path, files[sfx_path])],
                                dstPath="Bin", dstSubfolderSpec=7, name="Copy 7zz"))
            embed = build_file(name, EXT, products[EXT], settings=dict(ATTRIBUTES=["CodeSignOnCopy", "RemoveHeadersOnCopy"]))
            phases.append(phase(name, "PBXCopyFilesBuildPhase", "Extensions", [embed],
                                dstPath="", dstSubfolderSpec=13, name="Embed App Extensions"))
        else:
            if lproj_build_files:
                phases.append(phase(name, "PBXResourcesBuildPhase", "Resources", lproj_build_files))
        settings = dict(PRODUCT_NAME=name, PRODUCT_BUNDLE_IDENTIFIER="com.parcelzip.app" + ("" if is_app else ".FinderSync"),
                        INFOPLIST_FILE=f"{name}/Info.plist", GENERATE_INFOPLIST_FILE="NO",
                        CODE_SIGN_ENTITLEMENTS=f"{name}/{name}.entitlements", CODE_SIGN_IDENTITY="-", CODE_SIGN_STYLE="Manual",
                        SKIP_INSTALL="NO" if is_app else "YES", ENABLE_APP_SANDBOX="NO" if is_app else "YES",
                        LD_RUNPATH_SEARCH_PATHS=["$(inherited)", "@executable_path/../Frameworks"])
        if is_app:
            settings["OTHER_LDFLAGS"] = ["$(inherited)", "-lz"]
            settings["SWIFT_OBJC_BRIDGING_HEADER"] = "ParcelZip/Core/FastZipAccel.h"
        else:
            settings["APPLICATION_EXTENSION_API_ONLY"] = "YES"
            settings["LD_RUNPATH_SEARCH_PATHS"].append("@executable_path/../../../../Frameworks")
        targets.append(add("target:" + name, "PBXNativeTarget", buildConfigurationList=config_list(name, settings),
                           buildPhases=phases, buildRules=[], dependencies=[dependency] if is_app else [], name=name,
                           productName=name, productReference=products[name],
                           productType="com.apple.product-type." + ("application" if is_app else "app-extension")))
    add("project", "PBXProject", attributes=dict(LastSwiftUpdateCheck="1600", LastUpgradeCheck="1600",
        BuildIndependentTargetsInParallel="YES"), buildConfigurationList=config, compatibilityVersion="Xcode 14.0",
        developmentRegion="en", hasScannedForEncodings=0,
        knownRegions=["en", "zh-Hans", "zh-Hant", "ja", "ko", "de", "fr", "es", "Base"], mainGroup=main_group,
        productRefGroup=product_group, projectDirPath="", projectRoot="", targets=targets)
    contents = dict(archiveVersion=1, classes={}, objectVersion=56, objects=objects, rootObject=project_id)
    PROJECT.mkdir(exist_ok=True)
    (PROJECT / "project.pbxproj").write_text("// !$*UTF8*$!\n" + encode(contents) + "\n")


def shared_scheme():
    scheme = ET.Element("Scheme", LastUpgradeVersion="1600", version="1.7")

    def reference(parent):
        ET.SubElement(parent, "BuildableReference", BuildableIdentifier="primary", BlueprintIdentifier=identifier("target:" + APP),
                      BuildableName="ParcelZip.app", BlueprintName=APP, ReferencedContainer="container:ParcelZip.xcodeproj")

    build = ET.SubElement(scheme, "BuildAction", parallelizeBuildables="YES", buildImplicitDependencies="YES")
    entries = ET.SubElement(build, "BuildActionEntries")
    entry = ET.SubElement(entries, "BuildActionEntry", **{"buildFor" + k: "YES" for k in
                          ("Testing", "Running", "Profiling", "Archiving", "Analyzing")})
    reference(entry)
    debugger = "Xcode.DebuggerFoundation.Debugger.LLDB"
    launcher = "Xcode.DebuggerFoundation.Launcher.LLDB"
    ET.SubElement(scheme, "TestAction", buildConfiguration="Debug", selectedDebuggerIdentifier=debugger,
                  selectedLauncherIdentifier=launcher, shouldUseLaunchSchemeArgsEnv="YES")
    launch = ET.SubElement(scheme, "LaunchAction", buildConfiguration="Debug", selectedDebuggerIdentifier=debugger,
                           selectedLauncherIdentifier=launcher, launchStyle="0", useCustomWorkingDirectory="NO")
    reference(ET.SubElement(launch, "BuildableProductRunnable", runnableDebuggingMode="0"))
    profile = ET.SubElement(scheme, "ProfileAction", buildConfiguration="Release", shouldUseLaunchSchemeArgsEnv="YES")
    reference(ET.SubElement(profile, "BuildableProductRunnable", runnableDebuggingMode="0"))
    ET.SubElement(scheme, "AnalyzeAction", buildConfiguration="Debug")
    ET.SubElement(scheme, "ArchiveAction", buildConfiguration="Release", revealArchiveInOrganizer="YES")
    ET.indent(scheme)
    schemes = PROJECT / "xcshareddata" / "xcschemes"
    schemes.mkdir(parents=True, exist_ok=True)
    ET.ElementTree(scheme).write(schemes / "ParcelZip.xcscheme", encoding="UTF-8", xml_declaration=True)


if __name__ == "__main__":
    generate()
    shared_scheme()
    print(PROJECT)
