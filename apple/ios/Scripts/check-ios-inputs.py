#!/usr/bin/env python3
"""Read-only selected-gate prerequisites and built-bundle audit. Never invokes Cargo."""
import ast
import hashlib
import importlib.util
import json
from pathlib import Path
import plistlib
import re
import subprocess
import sys

# -I intentionally excludes the script directory from sys.path.
RESOURCE_SPEC = importlib.util.spec_from_file_location(
    "ios_dictionary_resources", Path(__file__).resolve().with_name("ios_dictionary_resources.py"))
if RESOURCE_SPEC is None or RESOURCE_SPEC.loader is None:
    raise ImportError("cannot load repository dictionary resource checker")
RESOURCE_CONTRACT = importlib.util.module_from_spec(RESOURCE_SPEC)
RESOURCE_SPEC.loader.exec_module(RESOURCE_CONTRACT)

ROOT = Path(__file__).resolve().parents[3]
IOS = ROOT / "apple/ios"
EVIDENCE = ROOT / "docs/eval/assets/2026-11-07-ios27-production-canvas"
CREDENTIALS = (r"SecItem|Keychain|\bSecurity\b|SecKey|SecAccessControl|kSecAttr|"
               r"SecRequestSharedWebCredential|SecAddSharedWebCredential|"
               r"ASAuthorizationPasswordProvider|(?:NS)?URLCredentialStorage|sharedCredentialStorage")
CLIPBOARD = r"UIPasteboard|NSPasteboard"
RECORDING = (r"AVAudio|AVFAudio|AVFoundation|SFSpeech|Speech(?:Analyzer|Transcriber|Recognizer)|"
             r"(?-i:\bSpeech\b)|AudioToolbox|AudioUnit|AudioQueue|AudioComponent|AudioSession")
NETWORK = (r"(?<![A-Za-z])(?:NS)?URLSession|NSURLConnection|CFNetwork|FoundationNetworking|"
           r"(?-i:\bNetwork\b)|NWConnection|NWListener|std\s*::\s*net|TcpStream|UdpSocket")
NETWORK_OWNER = "apple/ios/Sources/LingxiIOSAI/IOSBoundedURLSessionTransport.swift"
SOURCE_SUFFIXES = {".swift", ".h", ".c", ".m", ".mm", ".rs",
                   ".cpp", ".cc", ".cxx", ".hpp", ".hh", ".hxx"}
IOS_TARGETS = {"LingxiIOSShared", "CLingxiTrackA", "CLingxiVoice", "LingxiIOSRustBridge",
               "LingxiIOSLayout", "LingxiIOSAI", "LingxiIOSVoice"}
SHARED_TARGETS = {"LingxiAIShared", "LingxiVoiceContracts", "LingxiDictionaryStorage", "LingxiDictionaryDistribution"}


def output(*args: str) -> str:
    return subprocess.check_output(args, text=True, cwd=ROOT, stderr=subprocess.STDOUT)


def sha256(path: Path) -> str:
    return hashlib.sha256(path.read_bytes()).hexdigest()


def verify_files(root: Path, files: dict[str, str]) -> None:
    for relative, expected in files.items():
        path = root / relative
        if not path.is_file():
            raise ValueError(f"missing prerequisite {relative}; see run-ios-gates.sh --help")
        if sha256(path) != expected:
            raise ValueError(f"SHA256 mismatch: {relative}; do not admit stale/unreviewed artifacts")


def verify_shared_dictionary_source(root: Path) -> None:
    for name in ["base.lx", "domain.lx", "NOTICE-base.txt", "NOTICE-domain.txt"]:
        path = root / name
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"missing complete shared dictionary input: {path}")


def verify_complete_dictionary(root: Path, source: Path | None = None) -> None:
    RESOURCE_CONTRACT.verify_no_bundled_dictionaries(root)


def verify_platform(load_commands: str, *, simulator: bool) -> None:
    if simulator:
        platforms = re.findall(r"^\s*platform (\S+)", load_commands, re.M)
        if not platforms or any(p not in ("7", "IOSSIMULATOR") for p in platforms):
            raise ValueError("archive platform is not exclusively iOS Simulator (7)")
        if "LC_VERSION_MIN_MACOSX" in load_commands or "LC_VERSION_MIN_IPHONEOS" in load_commands:
            raise ValueError("native/device archive platform rejected for simulator")
    elif "LC_VERSION_MIN_IPHONEOS" not in load_commands and not re.search(r"platform (2|IOS)\s", load_commands):
        raise ValueError("archive platform is not iOS device")


def verify_symbols(text: str, *, network: bool = False, recording: bool = False) -> None:
    patterns = [CREDENTIALS, CLIPBOARD]
    if not network:
        patterns.append(NETWORK)
    if not recording:
        patterns.append(RECORDING)
    match = re.search("|".join(patterns), text, re.I)
    if match:
        raise ValueError(f"forbidden dependency/API symbol: {match.group()}")


def source_text(path: Path) -> str:
    # Keep strings (including dynamic API names), but not capability names in comments.
    text = re.sub(r'"(?:[^"\\]|\\.)*"|//[^\n]*|/\*.*?\*/',
                  lambda match: match.group() if match.group().startswith('"') else "",
                  path.read_text(), flags=re.S)
    # Disabling URLSession credential storage is not using a credential service.
    return re.sub(r"\.urlCredentialStorage\s*=\s*nil\b", "", text)


def verify_group(entitlements: dict) -> None:
    if entitlements.get("com.apple.security.application-groups") != ["group.com.lingxi.shared"]:
        raise ValueError("App Group must be exactly group.com.lingxi.shared")


def manifest_literals(text: str) -> dict:
    """Parse only the reviewed declarative Swift subset; never execute Package.swift."""
    tokens = []
    pattern = r'\s+|//[^\n]*|/\*.*?\*/|"(?:[^"\\]|\\.)*"|[A-Za-z_][A-Za-z_0-9]*|[.:[\](),=]'
    position = 0
    for match in re.finditer(pattern, text, re.S):
        if match.start() != position:
            raise ValueError("uninspected SwiftPM launch chain: nonliteral manifest")
        position = match.end()
        token = match.group()
        if token.isspace() or token.startswith(("//", "/*")):
            continue
        if token.startswith('"'):
            json.loads(token)
        tokens.append(token)
    if position != len(text) or tokens[:5] != ["import", "PackageDescription", "let", "package", "="]:
        raise ValueError("uninspected SwiftPM launch chain: manifest declaration")
    expression = " ".join("=" if t == ":" else t for t in tokens[5:] if t != ".")

    def literal(node: ast.AST) -> object:
        if isinstance(node, ast.Constant) and isinstance(node.value, str):
            return node.value
        if isinstance(node, ast.List):
            return [literal(value) for value in node.elts]
        if isinstance(node, ast.Name) and node.id in {"static", "v6"}:
            return "." + node.id
        if isinstance(node, ast.Call) and isinstance(node.func, ast.Name):
            allowed = {"Package", "iOS", "macOS", "library", "package", "target", "testTarget", "product"}
            keys = [arg.arg for arg in node.keywords]
            if node.func.id in allowed and None not in keys and len(set(keys)) == len(keys):
                return {"_call": node.func.id, "_args": [literal(a) for a in node.args],
                        **{arg.arg: literal(arg.value) for arg in node.keywords}}
        raise ValueError("uninspected SwiftPM launch chain: executable/plugin/unsupported expression")

    try:
        return literal(ast.parse(expression, mode="eval").body)
    except (SyntaxError, TypeError) as error:
        raise ValueError("uninspected SwiftPM launch chain: nonliteral manifest") from error


def declaration(value: object, kind: str, allowed: set[str], required: set[str]) -> dict:
    if (not isinstance(value, dict) or value.get("_call") != kind or value.get("_args")
            or not required <= value.keys() or value.keys() - allowed - {"_call", "_args"}):
        raise ValueError(f"uninspected SwiftPM launch chain: unsupported {kind} declaration")
    return value


def package_graph(text: str, *, shared: bool) -> tuple[dict, dict]:
    package = declaration(manifest_literals(text), "Package",
                          {"name", "platforms", "products", "dependencies", "targets", "swiftLanguageModes"},
                          {"name", "platforms", "products", "targets", "swiftLanguageModes"})
    dependencies = package.get("dependencies", [])
    expected = [] if shared else [{"_call": "package", "_args": [], "path": "../shared"}]
    if dependencies != expected:
        raise ValueError("uninspected SwiftPM launch chain: only repository-local ../shared is admitted")
    if package["swiftLanguageModes"] != [".v6"]:
        raise ValueError("uninspected SwiftPM launch chain: language mode")
    for platform in package["platforms"]:
        if platform not in [{"_call": p, "_args": ["26.0"]} for p in ["iOS", "macOS"]]:
            raise ValueError("uninspected SwiftPM launch chain: platform")
    graph = {}
    known = SHARED_TARGETS if shared else IOS_TARGETS
    for target in package["targets"]:
        kind = target.get("_call") if isinstance(target, dict) else None
        if kind not in {"target", "testTarget"}:
            raise ValueError("uninspected SwiftPM launch chain: target kind")
        declaration(target, kind, {"name", "dependencies", "path", "publicHeadersPath", "exclude"}, {"name"})
        name = target["name"]
        if target.get("exclude", []) != (["http_fixture.py"] if name == "LingxiDictionaryDistributionTests" else []):
            raise ValueError("uninspected SwiftPM launch chain: unreviewed excluded source")
        if name not in known | {n + "Tests" for n in known} or name in graph:
            raise ValueError("uninspected SwiftPM launch chain: unreviewed/duplicate target")
        if target.get("path", "Sources/" + name) != "Sources/" + name:
            raise ValueError("uninspected SwiftPM launch chain: foreign target path")
        if target.get("publicHeadersPath", "include") != "include":
            raise ValueError("uninspected SwiftPM launch chain: foreign header path")
        edges = []
        for dependency in target.get("dependencies", []):
            if isinstance(dependency, str) and dependency in known:
                edges.append(dependency)
            elif (not shared and isinstance(dependency, dict)
                  and dependency in [{"_call": "product", "_args": [], "name": n, "package": "shared"}
                                     for n in SHARED_TARGETS]):
                edges.append(dependency["name"])
            else:
                raise ValueError("uninspected SwiftPM launch chain: foreign target dependency")
        graph[name] = edges
    if not known <= graph.keys():
        raise ValueError("uninspected SwiftPM launch chain: missing production target")
    products = {}
    for product in package["products"]:
        declaration(product, "library", {"name", "type", "targets"}, {"name", "targets"})
        name = product["name"]
        if (name not in known or name in products or product["targets"] != [name]
                or product.get("type", ".static") != ".static"
                or name in {"LingxiIOSRustBridge", "LingxiIOSAI", "LingxiIOSVoice"}
                and product.get("type") != ".static"):
            raise ValueError("uninspected SwiftPM launch chain: unreviewed product")
        products[name] = product["targets"]
    return graph, products


def reachable(graph: dict, roots: list[str], active: tuple[str, ...] = ()) -> set[str]:
    result = set()
    for name in roots:
        if name in active or name not in graph:
            raise ValueError(f"uninspected launch chain: cycle/missing dependency {name}")
        result |= {name} | reachable(graph, graph[name], (*active, name))
    return result


def project_objects(text: str) -> dict:
    try:
        return plistlib.loads(text.encode())["objects"]
    except plistlib.InvalidFileException:
        converted = subprocess.run(["plutil", "-convert", "json", "-o", "-", "-"],
                                   input=text, text=True, capture_output=True, check=True)
        return json.loads(converted.stdout)["objects"]


def verify_launch_chain(project: str, package: str, *, root: Path | None = None) -> tuple[dict, dict, dict]:
    if any(t in project for t in ["PBXShellScriptBuildPhase", "PBXBuildRule", "shellScript"]):
        raise ValueError("uninspected Xcode launch chain: new build script/rule")
    verify_symbols(project, network=True, recording=True)
    shared_path = (root or ROOT) / "apple/shared"
    if shared_path.is_symlink() or (shared_path / "Package.swift").is_symlink():
        raise ValueError("uninspected SwiftPM launch chain: foreign shared path")
    graph, products = package_graph(package, shared=False)
    shared_graph, shared_products = package_graph((shared_path / "Package.swift").read_text(), shared=True)
    graph = {**graph, **shared_graph}
    products = {**products, **shared_products}
    objects = project_objects(project)
    for obj in objects.values():
        kind = obj.get("isa", "")
        if "SwiftPackage" in kind:
            if kind == "XCLocalSwiftPackageReference" and obj.get("relativePath") in {".", "../shared"}:
                continue
            if (kind == "XCSwiftPackageProductDependency" and obj.get("productName") in products
                    and ("package" not in obj or objects[obj["package"]].get("relativePath") in {".", "../shared"})):
                continue
            raise ValueError("uninspected Xcode launch chain: foreign package reference/product")
        if (obj.get("baseConfigurationReference") or "Synchronized" in kind
                or kind in {"PBXAggregateTarget", "PBXLegacyTarget"}):
            raise ValueError("uninspected Xcode launch chain: external configuration/target")
        if kind == "PBXFrameworksBuildPhase":
            for file in obj.get("files", []):
                if "productRef" not in objects[file]:
                    raise ValueError("uninspected Xcode launch chain: foreign linked framework/archive")
        if kind == "XCBuildConfiguration":
            settings = obj["buildSettings"]
            for key, value in settings.items():
                name = key.partition("[")[0]
                if (name in {"SWIFT_EXEC", "CC", "CXX", "LD", "LIBTOOL", "GCC_PREFIX_HEADER",
                             "SWIFT_OBJC_BRIDGING_HEADER", "MODULEMAP_FILE", "SWIFT_INCLUDE_PATHS"}
                        or name.endswith("_SEARCH_PATHS") and name != "LD_RUNPATH_SEARCH_PATHS"):
                    raise ValueError("uninspected Xcode launch chain: compiler/tool/search path override")
                if key.startswith("OTHER_") and (key != "OTHER_LDFLAGS" or value != ["$(inherited)", "$(LINGXI_IOS_FFI_ARCHIVE)"]):
                    raise ValueError("uninspected Xcode launch chain: compiler/linker flags")
                if key.startswith("LINGXI_IOS_FFI_ARCHIVE"):
                    target = "aarch64-apple-ios-sim" if "iphonesimulator" in key else "aarch64-apple-ios"
                    if value != f"$(SRCROOT)/../../core/target/{target}/release/libffi.a":
                        raise ValueError("uninspected Xcode launch chain: foreign native archive")
    return graph, products, objects


def source_digest() -> tuple[str, int]:
    paths = sorted(p for p in output("git", "ls-files", "-z", "--", "core", "Cargo.toml", "Cargo.lock", ".cargo").split("\0") if p)
    digest = hashlib.sha256()
    for path in paths:
        digest.update(path.encode() + b"\0" + (ROOT / path).read_bytes() + b"\0")
    return digest.hexdigest(), len(paths)


def plist(path: Path) -> dict:
    with path.open("rb") as file:
        return plistlib.load(file)


def xcode_sources(objects: dict, ios: Path) -> dict[str, Path]:
    paths = {}

    def visit(identifier: str, parent: Path) -> None:
        obj = objects[identifier]
        tree = obj.get("sourceTree", "<group>")
        if tree not in {"<group>", "SOURCE_ROOT", "BUILT_PRODUCTS_DIR"}:
            raise ValueError("uninspected Xcode launch chain: foreign source tree")
        path = (ios if tree == "SOURCE_ROOT" else parent) / obj.get("path", "")
        if obj["isa"] == "PBXGroup":
            for child in obj.get("children", []):
                visit(child, path)
        else:
            paths[identifier] = path

    groups = {key for key, obj in objects.items() if obj.get("isa") == "PBXGroup"}
    children = {child for obj in objects.values() for child in obj.get("children", [])}
    for key in groups - children:
        visit(key, ios)
    for key, obj in objects.items():
        if obj.get("isa") == "PBXFileReference" and obj.get("sourceTree") == "SOURCE_ROOT":
            visit(key, ios)
    return paths


def native_graph(objects: dict, products: dict, graph: dict) -> dict:
    native = {key: obj for key, obj in objects.items() if obj.get("isa") == "PBXNativeTarget"}
    edges = {key: [objects[d]["target"] for d in obj.get("dependencies", [])]
             for key, obj in native.items()}
    roots = {}
    for name in ["LingxiApp", "LingxiKeyboard"]:
        matches = [key for key, obj in native.items() if obj["name"] == name]
        if len(matches) != 1:
            raise ValueError("uninspected Xcode launch chain: missing/duplicate native target")
        reached = reachable(edges, matches)
        package_roots = []
        for key in reached:
            obj = native[key]
            refs = set(obj.get("packageProductDependencies", []))
            for phase in obj["buildPhases"]:
                phase_obj = objects[phase]
                if phase_obj["isa"] not in {"PBXSourcesBuildPhase", "PBXFrameworksBuildPhase",
                                            "PBXResourcesBuildPhase", "PBXCopyFilesBuildPhase"}:
                    raise ValueError("uninspected Xcode launch chain: build phase")
                if phase_obj["isa"] == "PBXFrameworksBuildPhase":
                    for file in phase_obj.get("files", []):
                        build = objects[file]
                        if "productRef" not in build:
                            raise ValueError("uninspected Xcode launch chain: foreign linked framework/archive")
                        refs.add(build["productRef"])
            for reference in refs:
                package_roots.extend(products[objects[reference]["productName"]])
        roots[name] = (reached, reachable(graph, package_roots))
    if "LingxiDictionaryDistribution" in roots["LingxiKeyboard"][1]:
        raise ValueError("keyboard transitively links App-only dictionary update networking")
    if not {"LingxiIOSVoice", "LingxiIOSAI"} <= roots["LingxiKeyboard"][1]:
        raise ValueError("keyboard voice path is not linked through reviewed voice targets")
    if not {"LingxiIOSVoice", "LingxiIOSAI"} <= roots["LingxiApp"][1]:
        raise ValueError("uninspected Xcode launch chain: missing App voice/provider product")
    return roots


def source_audit(root: Path | None = None) -> dict:
    root = root or ROOT
    ios = root / "apple/ios"
    graph, products, objects = verify_launch_chain(
        (ios / "LingxiIOS.xcodeproj/project.pbxproj").read_text(),
        (ios / "Package.swift").read_text(), root=root)
    roots = native_graph(objects, products, graph)
    paths = xcode_sources(objects, ios)
    for name, (native, _) in roots.items():
        for key in native:
            for phase in objects[key]["buildPhases"]:
                if objects[phase]["isa"] != "PBXSourcesBuildPhase":
                    continue
                for file in objects[phase]["files"]:
                    build = objects[file]
                    if build.get("settings"):
                        raise ValueError("uninspected Xcode launch chain: per-file compiler flags")
                    path = paths[build["fileRef"]]
                    relative = path.resolve().relative_to(root.resolve()).as_posix()
                    owner = objects[key]["name"]
                    if (not relative.startswith(f"apple/ios/{owner}/")
                            and relative != "apple/macos/Sources/HostSupport/AsciiStructureContext.swift"):
                        raise ValueError("uninspected Xcode launch chain: foreign compiled source")
                    verify_symbols(source_text(path))
    for relative in ["LingxiIOS.entitlements", "LingxiKeyboard/LingxiKeyboard.entitlements"]:
        verify_group(plist(ios / relative))
    keyboard_info = plist(ios / "LingxiKeyboard/Info.plist")
    info = keyboard_info["NSExtension"]
    if info["NSExtensionPointIdentifier"] != "com.apple.keyboard-service":
        raise ValueError("missing keyboard extension point")
    if info["NSExtensionAttributes"].get("RequestsOpenAccess") is not True:
        raise ValueError("unexpected Full Access declaration")
    if not (isinstance(keyboard_info.get("NSMicrophoneUsageDescription"), str)
            and keyboard_info["NSMicrophoneUsageDescription"].strip()
            and isinstance(keyboard_info.get("NSSpeechRecognitionUsageDescription"), str)
            and keyboard_info["NSSpeechRecognitionUsageDescription"].strip()):
        raise ValueError("keyboard recording usage declarations are missing")
    # Raw corpora, Cargo outputs and the corpus-tool interpreter are not launch sources.
    non_sources = [root / relative for relative in
                   ["core/data/raw", "core/target", "core/tools/corpus/.venv"]]
    for directory in ["apple/ios/Sources", "apple/ios/LingxiKeyboard", "apple/ios/LingxiApp",
                      "apple/shared/Sources", "core"]:
        for path in (root / directory).rglob("*"):
            if any(path.is_relative_to(directory) for directory in non_sources):
                continue
            if path.is_symlink():
                raise ValueError("uninspected launch chain: symlinked source")
            suffix = path.suffix.lower()
            if suffix == ".modulemap":
                raise ValueError("uninspected SwiftPM launch chain: custom module map")
            if suffix not in SOURCE_SUFFIXES:
                continue
            relative = path.relative_to(root).as_posix()
            if path.resolve() != path.absolute():
                raise ValueError("uninspected launch chain: symlinked source")
            recording = relative.startswith("apple/ios/Sources/LingxiIOSVoice/")
            verify_symbols(source_text(path), network=relative in {NETWORK_OWNER, "apple/shared/Sources/LingxiDictionaryDistribution/DictionaryUpdateService.swift"}, recording=recording)
    print("source declarations/transitive dependency audit PASS (not runtime network interception)")
    return {name: sorted(packages) for name, (_, packages) in roots.items()}


def current_prerequisites(receipt: Path) -> None:
    spec = importlib.util.spec_from_file_location(
        "ios_current_provenance", Path(__file__).resolve().with_name("ios_current_provenance.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    module.verify(ROOT, receipt)
    source_audit()
    print(f"current guarded offline receipt/archive/resource provenance PASS: {receipt}")
    print("No Cargo executed; simulator availability is checked by the selected Xcode destination")


def prerequisites() -> None:
    manifest = json.loads((EVIDENCE / "inputs.json").read_text())
    verify_files(ROOT, manifest["files"])
    verify_shared_dictionary_source(ROOT / "core/data/out")
    if source_digest() != (manifest["rustInputsSHA256"], manifest["rustInputsFileCount"]):
        raise ValueError("Rust inputs changed: existing archive provenance no longer admitted")
    installed = output("rustup", "target", "list", "--installed").splitlines()
    for target in ["aarch64-apple-ios", "aarch64-apple-ios-sim"]:
        if target not in installed:
            raise ValueError(f"missing installed Rust target {target}; no automatic installation")
        archive = str(ROOT / "core/target" / target / "release/libffi.a")
        if output("xcrun", "lipo", "-archs", archive).strip() != "arm64":
            raise ValueError(f"wrong archive architecture: {target}")
        verify_platform(output("xcrun", "otool", "-l", archive), simulator=target.endswith("-sim"))
    source_audit()
    devices = json.loads(output("xcrun", "simctl", "list", "devices", "available", "--json"))["devices"]
    matches = [(runtime, d) for runtime, ds in devices.items() for d in ds
               if d["udid"] == "C43F405F-6C9F-4CFA-BEC9-5E479DC987CD"]
    if len(matches) != 1 or "iOS-27-2" not in matches[0][0]:
        raise ValueError("required existing iOS27.2 simulator unavailable; do not download a runtime")
    print(f"reused archive/resource provenance PASS; Rust inputs {manifest['rustInputsSHA256']}")
    print("Rust target/platform/architecture checks PASS; no Cargo executed")
    print(output("xcodebuild", "-version").strip())


def verify_results(summary: dict, tests: dict) -> None:
    if summary.get("result") != "Passed" or summary.get("failedTests") != 0 or summary.get("skippedTests") != 0:
        raise ValueError("selected results failed/skipped; not an automated pass")
    def nodes(value: object) -> list[dict]:
        if isinstance(value, dict):
            return [value] + [n for v in value.values() for n in nodes(v)]
        if isinstance(value, list):
            return [n for v in value for n in nodes(v)]
        return []
    all_nodes = nodes(tests)
    for name, minimum in {"KeyboardFlowIntegrationTests": 9, "KeyboardVisualEvidenceTests": 1,
                          "RustFFISmokeTests": 2, "BuildConfigurationTests": 9}.items():
        suite = next((n for n in all_nodes if n.get("nodeType") == "Test Suite" and n.get("name") == name), {})
        cases = [n for n in nodes(suite) if n.get("nodeType") == "Test Case"]
        if len(cases) < minimum or any(n.get("result") != "Passed" for n in cases):
            raise ValueError(f"selected suite missing/incomplete: {name}; expected >={minimum} passing declarations")


def results(path: Path) -> None:
    summary = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "summary", "--path", str(path)))
    tests = json.loads(output("xcrun", "xcresulttool", "get", "test-results", "tests", "--path", str(path)))
    verify_results(summary, tests)
    print(f"selected suite inventory PASS; {summary['passedTests']} declarations, 0 failed/skipped")
    print(f"runtime warnings: {len(summary.get('runtimeWarnings', []))}")


def signed_bundle(app: Path) -> None:
    if not app.is_dir():
        raise ValueError(f"archive application bundle is missing: {app}")
    verify_bundle(app)
    output("codesign", "--verify", "--deep", "--strict", "--verbose=2", str(app))
    print(f"signed device/archive resource/embed/metadata/capability/signature audit PASS: {app}")


def verify_binary(executable: Path, app: Path, *, network: bool = False,
                  recording: bool = False) -> None:
    """Follow embedded images too, including Xcode's debug dylib indirection."""
    visited = set()

    def inspect(image: Path, inherited: tuple[Path, ...] = ()) -> None:
        image = image.resolve()
        if image in visited:
            return
        if not image.is_relative_to(app.resolve()) or not image.is_file():
            raise ValueError(f"unresolved/foreign embedded binary: {image}")
        visited.add(image)
        host_image = image in {executable.resolve(), executable.with_suffix(".debug.dylib").resolve()}
        if not host_image:
            product = re.fullmatch(r"(\w+)_-?[A-Fa-f0-9]+_PackageProduct", image.name)
            pure = SHARED_TARGETS | {"LingxiIOSShared", "LingxiIOSLayout"}
            if not product or product[1] not in pure or (product[1] == "LingxiDictionaryDistribution" and not network):
                raise ValueError(f"unreviewed embedded binary product: {image.name}")
        runpaths = []
        commands = output("xcrun", "otool", "-l", str(image))
        allowed = {"@executable_path", "@loader_path", "@executable_path/Frameworks",
                   "@loader_path/Frameworks", "@executable_path/../../Frameworks",
                   str(app.parent / "PackageFrameworks"), "/usr/lib/swift"}
        for path in re.findall(r"^\s*path (.+?) \(offset \d+\)", commands, re.M):
            if path not in allowed:
                raise ValueError(f"unreviewed binary rpath: {path}")
            if path.startswith("@executable_path"):
                resolved = executable.parent / path.removeprefix("@executable_path").lstrip("/")
            elif path.startswith("@loader_path"):
                resolved = image.parent / path.removeprefix("@loader_path").lstrip("/")
            else:
                resolved = Path(path)
            runpaths.append(resolved)
        imports = output("xcrun", "otool", "-L", str(image))
        verify_symbols(output("xcrun", "nm", "-u", str(image)) + imports,
                       network=network and (host_image or image.name.startswith("LingxiDictionaryDistribution_")), recording=recording and host_image)
        for dependency in re.findall(r"^\s+(.+?)\s+\(compatibility", imports, re.M):
            if dependency.startswith(("/System/Library/", "/usr/lib/")):
                continue
            if dependency.startswith("@rpath/"):
                suffix = dependency.removeprefix("@rpath/")
                candidates = [path / suffix for path in (*runpaths, *inherited)]
            elif dependency.startswith("@loader_path/"):
                candidates = [image.parent / dependency.removeprefix("@loader_path/")]
            elif dependency.startswith("@executable_path/"):
                candidates = [executable.parent / dependency.removeprefix("@executable_path/")]
            else:
                candidates = [Path(dependency)]
            matches = {p.resolve() for p in candidates if p.is_file()}
            embedded = {p for p in matches if p.is_relative_to(app.resolve())}
            if len(embedded) != 1 or len({sha256(p) for p in matches}) != 1:
                raise ValueError(f"unresolved/ambiguous embedded dependency (or debug shadow): {dependency}")
            inspect(embedded.pop(), (*runpaths, *inherited))

    inspect(executable)


def verify_bundle(app: Path) -> None:
    extension = app / "PlugIns/LingxiKeyboard.appex"
    info = plist(extension / "Info.plist")
    if info["CFBundleIdentifier"] != plist(app / "Info.plist")["CFBundleIdentifier"] + ".keyboard":
        raise ValueError("built app/extension identifiers do not match containment")
    if info["NSExtension"]["NSExtensionPointIdentifier"] != "com.apple.keyboard-service":
        raise ValueError("built keyboard extension metadata missing")
    if (extension / "Resources").exists() or (extension / "Contents").exists():
        raise ValueError("reserved flat bundle resource directory")
    verify_complete_dictionary(extension / "Dictionaries", ROOT / "core/data/out")
    capabilities = source_audit()
    for directory, target in [(app, "LingxiApp"), (extension, "LingxiKeyboard")]:
        executable = directory / plist(directory / "Info.plist")["CFBundleExecutable"]
        verify_binary(executable, app, network="LingxiIOSAI" in capabilities[target],
                      recording=target in {"LingxiApp", "LingxiKeyboard"} and "LingxiIOSVoice" in capabilities[target])


def bundle(app: Path) -> None:
    verify_bundle(app)
    print("built resource/embed/metadata/imported-symbol audit PASS; simulator bundle")
    print("Source entitlements checked; device signing/provisioning and runtime interception NOT RUN")


if __name__ == "__main__":
    try:
        if sys.argv[1:] == ["prerequisites"]:
            prerequisites()
        elif len(sys.argv) == 4 and sys.argv[1:3] == ["prerequisites", "--current-receipt"]:
            current_prerequisites(Path(sys.argv[3]))
        elif len(sys.argv) == 3 and sys.argv[1] == "bundle":
            bundle(Path(sys.argv[2]))
        elif len(sys.argv) == 3 and sys.argv[1] == "signed":
            signed_bundle(Path(sys.argv[2]))
        elif len(sys.argv) == 3 and sys.argv[1] == "results":
            results(Path(sys.argv[2]))
        else:
            raise ValueError("usage: check-ios-inputs.py prerequisites [--current-receipt RECEIPT] | bundle APP_PATH | signed APP_PATH | results XCRESULT")
    except (ValueError, OSError, KeyError, subprocess.CalledProcessError) as error:
        sys.exit(f"iOS gate prerequisite/audit FAILED: {error}")
