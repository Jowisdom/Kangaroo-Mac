"""Build, verify and publish the native macOS app, ZIP and drag-install DMG.

The local path never contacts Apple's notary service. Only --notarize submits
artifacts. Credentials stay in Keychain, never in a file in this repository.
"""
import argparse
import ctypes
import fcntl
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
NATIVE = ROOT / "native-mac"
DIST = ROOT / "dist" / "native-mac"
BUILD = NATIVE / ".build" / "distribution"
APP = "Kangaroo Native"
BUNDLE_ID = "com.wisdom.kangaroo.native-preview"  # Keep preferences and draft ownership across upgrades.
RESOURCES = ("KangarooNative_KangarooCore.bundle", "SwiftMath_SwiftMath.bundle")
TARGET_ARCH = "arm64"


def run(*args, **kwargs):
    return subprocess.run([str(x) for x in args], cwd=ROOT, check=True, **kwargs)


def require(value, message):
    if not value:
        raise SystemExit(message)


def project():
    package = json.loads((ROOT / "package.json").read_text())
    lock = json.loads((ROOT / "package-lock.json").read_text())
    version = package["version"]
    require(re.fullmatch(r"\d+\.\d+\.\d+", version) and
            lock["version"] == lock["packages"][""]["version"] == version,
            "Synchronize package.json and both lockfile versions before packaging.")
    return version, package["build"]["mac"]


def check_version(version):
    filenames = [p.name for p in DIST.glob("Kangaroo-Native-*-mac-*")]
    versions = [tuple(map(int, match.group(1).split("."))) for name in filenames
                if (match := re.match(r"Kangaroo-Native-(\d+\.\d+\.\d+)-mac-", name))]
    require(not versions or tuple(map(int, version.split("."))) > max(versions),
            f"Release {version} is not newer than the latest native package. Update all three version fields.")


def credentials():
    identity = os.environ.get("KANGAROO_SIGNING_IDENTITY", "")
    profile = os.environ.get("KANGAROO_NOTARY_PROFILE", "")
    available = run("security", "find-identity", "-v", "-p", "codesigning",
                    capture_output=True, text=True).stdout
    require(identity.startswith("Developer ID Application: ") and ('"' + identity + '"') in available,
            "Missing valid Developer ID Application identity. Set KANGAROO_SIGNING_IDENTITY to its full Keychain name.")
    require(profile.strip(), "Set KANGAROO_NOTARY_PROFILE to a notarytool Keychain profile.")
    for tool in ("notarytool", "stapler"):
        run("xcrun", "--find", tool, stdout=subprocess.DEVNULL)
    return identity, profile


def compile_product():
    env = dict(os.environ, KANGAROO_DISTRIBUTION="1")
    options = ["swift", "build", "--package-path", NATIVE, "--scratch-path", BUILD,
               "--force-resolved-versions", "-c", "release", "--product", "KangarooNative",
               "--arch", TARGET_ARCH,
               # The app requires macOS 13+, even for dependencies targeting 12.0.
               "-Xswiftc", "-runtime-compatibility-version", "-Xswiftc", "none"]
    run(*options, env=env)
    return Path(run(*options, "--show-bin-path", env=env, capture_output=True, text=True).stdout.strip())


def icon(resources, work):
    # Always derive the icon from tracked project art, even on a clean checkout.
    iconset = work / "Kangaroo.iconset"
    iconset.mkdir()
    for side in (16, 32, 128, 256, 512):
        for scale in (1, 2):
            suffix = "@2x" if scale == 2 else ""
            run("sips", "-z", side * scale, side * scale, ROOT / "build/kangarooicon.png",
                "--out", iconset / f"icon_{side}x{side}{suffix}.png", stdout=subprocess.DEVNULL)
    run("iconutil", "-c", "icns", iconset, "-o", resources / "icon.icns")


def assemble(app, products, version, mac):
    contents = app / "Contents"
    resources = contents / "Resources"
    binary = contents / "MacOS/KangarooNative"
    binary.parent.mkdir(parents=True)
    resources.mkdir()
    shutil.copyfile(products / "KangarooNative", binary)
    binary.chmod(0o755)
    for name in RESOURCES + ("ThirdParty",):
        source = (NATIVE if name == "ThirdParty" else products) / name
        shutil.copytree(source, resources / name, copy_function=shutil.copyfile,
                        ignore=shutil.ignore_patterns("*.py", "._*", ".DS_Store", "__pycache__"))
    shutil.copyfile(ROOT / "LICENSE", resources / "ThirdParty/Kangaroo-LICENSE.txt")
    for folder, source, names in [
        ("theme-assets/luoxiaohei", "theme-assets/luoxiaohei",
         ("scene-2.png", "editor-gif-transparent.gif", "sidebar-gif-transparent.gif")),
        ("pomodoro", "assets/pomodoro", ("tomato-transparent.png", "tomato-mask.png")),
        ("", "build", ("kangarooicon.png",)),
    ]:
        (resources / folder).mkdir(parents=True, exist_ok=True)
        for name in names:
            shutil.copyfile(ROOT / source / name, resources / folder / name)
    icon(resources, app.parent)
    info = dict(mac["extendInfo"], CFBundleName=APP, CFBundleDisplayName=APP,
                CFBundleIdentifier=BUNDLE_ID, CFBundleExecutable="KangarooNative",
                CFBundlePackageType="APPL", CFBundleShortVersionString=version, CFBundleVersion=version,
                LSMinimumSystemVersion="13.0", LSApplicationCategoryType=mac["category"],
                NSHighResolutionCapable=True, NSPrincipalClass="NSApplication",
                KangarooSupportsSafeMode=True,
                CFBundleDevelopmentRegion="zh-Hans", CFBundleLocalizations=["zh-Hans", "en"],
                NSHumanReadableCopyright="© 2026 Wisdom", CFBundleIconFile="icon.icns")
    for doc in info["CFBundleDocumentTypes"]:
        doc["LSHandlerRank"] = "Alternate"
        if "textbundle" in doc["CFBundleTypeExtensions"]:
            doc["CFBundleTypeRole"] = "Viewer"
    info["UTImportedTypeDeclarations"].append(dict(
        UTTypeIdentifier="net.daringfireball.markdown", UTTypeDescription="Markdown Document",
        UTTypeConformsTo=["public.plain-text"],
        UTTypeTagSpecification={"public.filename-extension": ["md", "markdown", "mdown", "mkd"],
                                "public.mime-type": "text/markdown"}))
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))


def sign(path, identity):
    flags = ["--timestamp"] if identity else ["--timestamp=none"]
    if path.suffix == ".app":
        flags += ["--options", "runtime"]
    run("codesign", "--force", "--sign", identity or "-", *flags, path)
    run("codesign", "--verify", "--strict", "--deep", path)


def staple(submission, target, profile):
    response = run("xcrun", "notarytool", "submit", submission, "--keychain-profile", profile,
                   "--wait", "--output-format", "json", capture_output=True, text=True)
    job = json.loads(response.stdout)
    require(job.get("status") == "Accepted", f"Notarization failed for submission {job.get('id')}")
    run("xcrun", "stapler", "staple", target)
    run("xcrun", "stapler", "validate", target)


def make_zip(app, archive):
    run("ditto", "-c", "-k", "--sequesterRsrc", "--keepParent", app, archive)
    run("unzip", "-tq", archive)


def layout_builder(work):
    # These digests match the project's dmg-builder dependency. Never run
    # an unverified executable from an existing extraction or a PATH lookup.
    digests = {
        "arm64": "793404d0c96687e27d5ee40a668d498c92e36a64d6c2906df511031adb33cbeb",
        "x86_64": "1664972f9cc2d6e8fce3b63e42cd30078aff602669c5856939c4519921200433",
    }
    arch = os.uname().machine
    archive = (Path.home() / "Library/Caches/electron-builder/dmg-builder@1.2.5"
               / f"dmgbuild-bundle-{arch}-75c8a6c.tar.gz")
    if not archive.is_file():
        return None
    data = archive.read_bytes()
    require(hashlib.sha256(data).hexdigest() == digests[arch], "Unrecognized dmgbuild archive")
    extracted = work / "LayoutTool"
    extracted.mkdir(mode=0o700)
    run("/usr/bin/tar", "-xzf", "-", "-C", extracted, input=data)
    return extracted / "dmgbuild"


def make_dmg(app, dmg):
    builder = layout_builder(dmg.parent)
    if builder:
        settings = dmg.parent / "layout.py"
        artwork = ROOT / "node_modules/dmg-builder/templates/background.tiff"
        layout = dict(files=[str(app)], symlinks={"Applications": "/Applications"},
                      icon_locations={app.name: (130, 220), "Applications": (410, 220)},
                      icon_size=100, text_size=13, window_rect=((160, 160), (540, 380)),
                      show_status_bar=False, show_toolbar=False, show_sidebar=False,
                      background=str(artwork) if artwork.is_file() else "builtin-arrow",
                      icon=str(app / "Contents/Resources/icon.icns"), format="UDZO")
        settings.write_text("".join(f"{key} = {value!r}\n" for key, value in layout.items()))
        run(builder, "-s", settings, APP, dmg)
    else:
        source = dmg.parent / "Install"
        source.mkdir()
        run("ditto", app, source / app.name)
        (source / "Applications").symlink_to("/Applications")
        run("hdiutil", "create", "-quiet", "-format", "UDZO", "-volname", APP,
            "-fs", "HFS+", "-srcfolder", source, dmg)
    run("hdiutil", "verify", "-quiet", dmg)


def verify_architecture(binary):
    slices = run("lipo", "-archs", binary, capture_output=True, text=True).stdout.split()
    require(slices == [TARGET_ARCH], f"Expected only {TARGET_ARCH}, found: {slices}")
    build = run("xcrun", "vtool", "-arch", TARGET_ARCH, "-show-build", binary,
                capture_output=True, text=True).stdout
    require(re.search(r"\bminos\s+13\.0(?:\.0)?\s", build), f"{TARGET_ARCH} minimum system version mismatch")


def verify_app(app, version, public):
    run("codesign", "--verify", "--strict", "--deep", app)
    details = run("codesign", "-dv", "--verbose=3", app, capture_output=True, text=True).stderr
    require("runtime" in details, "Hardened Runtime not enabled")
    if public:
        require("Authority=Developer ID Application:" in details, "Unexpected signing identity")
        run("xcrun", "stapler", "validate", app)
        run("spctl", "--assess", "--type", "execute", app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    require(info["CFBundleShortVersionString"] == info["CFBundleVersion"] == version
            and info["CFBundleIdentifier"] == BUNDLE_ID and info["CFBundleDisplayName"] == APP
            and info.get("KangarooSupportsSafeMode") is True and info["LSMinimumSystemVersion"] == "13.0",
            "Application metadata does not match release")
    resources = app / "Contents/Resources"
    for path in ["icon.icns", "ThirdParty/Kangaroo-LICENSE.txt", "pomodoro/tomato-transparent.png",
                 "theme-assets/luoxiaohei/scene-2.png", RESOURCES[1] + "/Contents/Resources/mathFonts.bundle"]:
        require((resources / path).exists(), f"Missing resource {path}")
    for name in ("SearchPinyin.json", "English.json", "Themes.json", "IBMPlexMono-Regular.ttf", "IBMPlexSans-Regular.ttf"):
        original = NATIVE / "Sources/KangarooCore/Resources" / name
        require((resources / RESOURCES[0] / "Contents/Resources" / name).read_bytes() == original.read_bytes(),
                f"Stale bundled resource {name}")
    binary = app / "Contents/MacOS/KangarooNative"
    verify_architecture(binary)
    data = binary.read_bytes()
    for marker in (b"--roundtrip", b"--draft-recovery-seed", b"--check-legacy-profile",
                   b"--save-title-cases", b"--ui-smoke", b"PASS native automatic save"):
        require(marker not in data, f"Test driver found in distribution binary: {marker!r}")
    for flag in ("--roundtrip", "--ui-smoke"):
        # Never pass an existing document to a development command.
        result = subprocess.run([binary, flag, "/dev/null"], capture_output=True, timeout=8)
        require(result.returncode == 64, f"Release command policy failed for {flag}")
    value = run("arch", "-" + TARGET_ARCH, binary, "--version", capture_output=True, text=True, timeout=15)
    require(value.stdout.strip() == f"{APP} {version}", f"{TARGET_ARCH} version mismatch")
    print(f"PASS {TARGET_ARCH} {value.stdout.strip()}")


def verify_outputs(app, archive, dmg, work, version, public):
    extracted = work / "Expanded"
    run("ditto", "-x", "-k", archive, extracted)
    verify_app(extracted / app.name, version, public)
    # Let macOS choose a mount point. The project can be on a removable
    # or synced volume that does not support a nested mount.
    result = run("hdiutil", "attach", "-plist", "-readonly", "-nobrowse", "-noautoopen", dmg,
                 stdout=subprocess.PIPE)
    entities = plistlib.loads(result.stdout)["system-entities"]
    mounts = [Path(entry["mount-point"]) for entry in entities if entry.get("mount-point")]
    device = next(entry["dev-entry"] for entry in entities if entry.get("dev-entry"))
    try:
        require(len(mounts) == 1, "Expected a single installer volume")
        volume = mounts[0]
        require(os.readlink(volume / "Applications") == "/Applications", "Missing Applications shortcut")
        installed = volume / app.name
        run("codesign", "--verify", "--strict", "--deep", installed)
        binary = "Contents/MacOS/KangarooNative"
        require((installed / binary).read_bytes() == (app / binary).read_bytes()
                == (extracted / app.name / binary).read_bytes(), "Installer contents disagree")
    finally:
        run("hdiutil", "detach", "-quiet", device)


def move_exclusive(source, target):
    # Darwin RENAME_EXCL also protects against a non-cooperating publisher.
    rename = ctypes.CDLL(None, use_errno=True).renamex_np
    rename.argtypes = [ctypes.c_char_p, ctypes.c_char_p, ctypes.c_uint]
    rename.restype = ctypes.c_int
    if rename(os.fsencode(source), os.fsencode(target), 0x00000004) != 0:
        number = ctypes.get_errno()
        raise OSError(number, os.strerror(number), str(target))


def publish(outputs):
    published = []
    try:
        for source, target in outputs:
            original = source.stat()
            move_exclusive(source, target)
            published.append((source, target, original))
    except BaseException:
        for source, target, original in reversed(published):
            if target.exists() and os.path.samestat(target.stat(), original):
                move_exclusive(target, source)
        raise
    for _, target in outputs:
        print(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--notarize", action="store_true", help="sign and submit to Apple using Keychain credentials")
    mode.add_argument("--check-signing", action="store_true", help="check for Developer ID and profile without submitting")
    mode.add_argument("--build-only", action="store_true", help="compile for Apple silicon without creating a package")
    args = parser.parse_args()
    version, mac = project()
    identity, profile = credentials() if args.notarize or args.check_signing else (None, None)
    if args.check_signing:
        print("Signing identity found. Notary profile name configured. No network requests made.")
        return
    if args.build_only:
        print(compile_product())
        return
    DIST.mkdir(parents=True, exist_ok=True)
    BUILD.mkdir(parents=True, exist_ok=True)
    with (BUILD / "publish.lock").open("a") as lock:
        fcntl.flock(lock.fileno(), fcntl.LOCK_EX | fcntl.LOCK_NB)
        package(version, mac, identity, profile)


def package(version, mac, identity, profile):
    check_version(version)
    products = compile_product()
    require(project()[0] == version, "Project version changed during compilation")
    stem = f"Kangaroo-Native-{version}-mac-{TARGET_ARCH}"
    with tempfile.TemporaryDirectory(dir=DIST, prefix=".native-release-") as folder:
        work = Path(folder)
        app = work / (APP + ".app")
        archive, dmg = work / (stem + ".zip"), work / (stem + ".dmg")
        assemble(app, products, version, mac)
        sign(app, identity)
        if profile:
            upload = work / "Submission.zip"
            make_zip(app, upload)
            staple(upload, app, profile)
        verify_app(app, version, bool(profile))
        make_zip(app, archive)
        make_dmg(app, dmg)
        if profile:
            sign(dmg, identity)
            staple(dmg, dmg, profile)
            run("spctl", "--assess", "--type", "open", "--context", "context:primary-signature", dmg)
        verify_outputs(app, archive, dmg, work, version, bool(profile))
        hashes = work / (stem + ".sha256")
        hashes.write_text("".join(f"{hashlib.sha256(p.read_bytes()).hexdigest()}  {p.name}\n" for p in (archive, dmg)))
        check_version(version)
        outputs = [(archive, DIST / archive.name), (dmg, DIST / dmg.name),
                   (hashes, DIST / hashes.name), (app, DIST / (stem + ".app"))]
        require(project()[0] == version, "Project version changed during verification")
        publish(outputs)
        (NATIVE / ".build/last-app-path").write_text(str(outputs[-1][1]))
        print("Developer ID signed and notarized." if profile else "Local ad hoc signature. No notarization requested.")


if __name__ == "__main__":
    main()
