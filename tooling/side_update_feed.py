#!/usr/bin/env python3
"""Build a Goal update feed for the same-signing DSH Go test app (.test).

Reads one arm64 release APK, verifies its package, ABI, JNI classes and the
fixed test signing certificate, then copies it into --out beside SHA256SUMS
and update.json. Private hosting serves --out under /side/ with relative URL.
For GitHub, --asset-base-url sets the tagged Release download URL prefix. The
app reads that fork release only, never official releases or mirrors.

Every run must increase both versionCode and the semver version name relative
to the update.json already in --out and any --previous-manifest. GitHub release
staging in a fresh directory requires that published baseline. Old APKs stay in place. This script does
not upload, install, sign, or print private credentials.
"""
from __future__ import annotations

import argparse
import datetime
import json
import os
import pathlib
import re
import shutil
import subprocess
import sys
import tempfile
import zipfile

from build_number import MAX_VERSION_CODE
from check_apk_jni import ApkJniError, check_apk_jni
from release_assets import ReleaseError, VERSION_RE, apk_badging, check_abis, find_aapt2, sha256

SIDE_PACKAGE = "io.github.ccch1mneyyy.dsh_app.test"
SIDE_SIGNER_SHA256 = "9876f4c4a77012063b0a34ed446b587431710c8e27cb33aef69c8b2a0bd2504b"
VERSION_WITH_BUILD_RE = re.compile(r"^(\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?)(?:\+(\d+))?$")


class FeedError(Exception):
    pass


def find_apksigner() -> str | None:
    """apksigner on PATH, else the newest one in the Android SDK build-tools."""
    found = shutil.which("apksigner")
    if found:
        return found
    filename = "apksigner.bat" if sys.platform == "win32" else "apksigner"
    for variable in ("ANDROID_HOME", "ANDROID_SDK_ROOT"):
        sdk = os.environ.get(variable)
        if not sdk:
            continue
        tools = sorted(
            pathlib.Path(sdk).glob(f"build-tools/*/{filename}"),
            key=lambda p: tuple(int(n) for n in re.findall(r"\d+", p.parent.name)),
        )
        if tools:
            return str(tools[-1])
    return None


def verify_signer(apksigner: str, apk: pathlib.Path) -> None:
    """Require a valid APK signature and exactly the existing test certificate."""
    try:
        run = subprocess.run(
            [apksigner, "verify", "--print-certs", str(apk)], capture_output=True, text=True, timeout=120,
        )
    except (OSError, subprocess.SubprocessError) as error:
        raise FeedError(f"cannot run apksigner: {error}") from error
    if run.returncode:
        raise FeedError("APK signature verification failed: " + (run.stderr.strip() or run.stdout.strip()))
    signers = re.findall(r"^Signer #\d+ certificate SHA-256 digest: ([0-9a-fA-F]{64})$", run.stdout, re.MULTILINE)
    if len(signers) != 1:
        raise FeedError(f"expected exactly one APK signer, found {len(signers)}")
    if signers[0].lower() != SIDE_SIGNER_SHA256:
        raise FeedError(f"APK signer {signers[0].lower()} does not match the existing DSH Go test certificate")


def split_version(name: str) -> tuple[tuple[int, int, int], list[str]]:
    core, _, pre = name.partition("-")
    return tuple(int(n) for n in core.split(".")), pre.split(".") if pre else []


def compare_names(left: str, right: str) -> int:
    """Semver precedence (pre-release sorts before release), without a build."""
    left_core, left_pre = split_version(left)
    right_core, right_pre = split_version(right)
    if left_core != right_core:
        return 1 if left_core > right_core else -1
    if not left_pre or not right_pre:
        return 0 if not left_pre and not right_pre else (1 if not left_pre else -1)
    for a, b in zip(left_pre, right_pre):
        if a == b:
            continue
        a_num, b_num = a.isdigit(), b.isdigit()
        if a_num and b_num:
            return 1 if int(a) > int(b) else -1
        if a_num != b_num:
            return -1 if a_num else 1
        return 1 if a > b else -1
    return (len(left_pre) > len(right_pre)) - (len(left_pre) < len(right_pre))


def parse_version_name(value: str) -> tuple[str, int | None]:
    match = VERSION_WITH_BUILD_RE.fullmatch(value)
    if not match:
        raise FeedError(f"not a version name: {value!r}")
    name, build = match.group(1), match.group(2)
    core, _, pre = name.partition("-")
    if not VERSION_RE.fullmatch(name) or (pre and any(not part for part in pre.split("."))):
        raise FeedError(f"not a version name: {value!r}")
    if build is not None and not build.isdigit():
        raise FeedError(f"build number must be numeric: {value!r}")
    return name, int(build) if build is not None else None


def previous_offer(out: pathlib.Path) -> tuple[str, int] | None:
    """The already published offer in out, if any; malformed state stops the run."""
    manifest_path = out / "update.json"
    if not manifest_path.exists():
        return None
    return read_offer(manifest_path)


def read_offer(manifest_path: pathlib.Path) -> tuple[str, int]:
    """Read a published baseline; a missing or malformed file stops the run."""
    try:
        manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
        if not isinstance(manifest, dict) or manifest.get("schema") != 1:
            raise ValueError("unsupported schema")
        version = manifest.get("version")
        if not isinstance(version, str):
            raise ValueError("missing version")
        name, build = parse_version_name(version)
        if build is None:
            raise ValueError("version has no build number")
        assets = manifest.get("assets")
        if not isinstance(assets, dict) or not isinstance(assets.get("arm64"), dict):
            raise ValueError("missing arm64 asset")
        return name, build
    except (OSError, ValueError, TypeError) as error:
        raise FeedError(f"{manifest_path} is not a valid side feed: {error}") from error


def atomic_write(path: pathlib.Path, text: str) -> None:
    with tempfile.NamedTemporaryFile("w", encoding="utf-8", newline="\n", dir=path.parent, prefix=".side-", delete=False) as handle:
        temporary = pathlib.Path(handle.name)
        handle.write(text)
    try:
        os.replace(temporary, path)
    except BaseException:
        temporary.unlink(missing_ok=True)
        raise


GITHUB_ASSET_BASE = "https://github.com/passingby000/dsh-Go/releases/download"


def generate(apk: pathlib.Path, out: pathlib.Path, *, version: str | None = None, notes: str = "",
             asset_base_url: str | None = None, previous_manifest: pathlib.Path | None = None,
             aapt2: str | None = None, apksigner: str | None = None,
             now: datetime.datetime | None = None) -> dict[str, object]:
    if asset_base_url is not None and asset_base_url not in (GITHUB_ASSET_BASE, GITHUB_ASSET_BASE + "/"):
        raise FeedError(f"asset base must be {GITHUB_ASSET_BASE}")
    if not apk.is_file():
        raise FeedError(f"APK not found: {apk}")
    aapt2 = aapt2 or find_aapt2()
    apksigner = apksigner or find_apksigner()
    if not aapt2 or not apksigner:
        raise FeedError("aapt2 and apksigner are required (Android SDK build-tools)")
    try:
        package, name, code = apk_badging(aapt2, apk)
    except ReleaseError as error:
        raise FeedError(str(error)) from error
    if package != SIDE_PACKAGE:
        raise FeedError(f"APK package is {package!r}, expected {SIDE_PACKAGE!r} for the test build")
    name, _ = parse_version_name(name)
    if not 1 < code <= MAX_VERSION_CODE:
        raise FeedError(f"versionCode {code} is outside the valid release range")
    if version is not None:
        expected_name, expected_code = parse_version_name(version)
        if (name, code) != (expected_name, expected_code if expected_code is not None else code):
            raise FeedError(f"--version {version} does not match APK {name}+{code}")
    try:
        with zipfile.ZipFile(apk) as archive:
            check_abis("arm64", archive.namelist())
        check_apk_jni(apk)
    except (ReleaseError, ApkJniError, OSError, zipfile.BadZipFile) as error:
        raise FeedError(str(error)) from error
    verify_signer(apksigner, apk)
    previous = previous_offer(out)
    if asset_base_url is not None and previous is None and previous_manifest is None:
        raise FeedError("GitHub release requires --previous-manifest with the published update.json")
    baselines = [previous] if previous is not None else []
    if previous_manifest is not None:
        baselines.append(read_offer(previous_manifest))
    for old_name, old_code in baselines:
        if code <= old_code:
            raise FeedError(f"versionCode {code} must be greater than the published {old_code}")
        if compare_names(name, old_name) <= 0:
            raise FeedError(f"version {name} must be newer than the published {old_name}")
    digest = sha256(apk)
    size = apk.stat().st_size
    asset = f"dsh-go-test-{name}-arm64.apk"
    published = (now or datetime.datetime.now(datetime.timezone.utc)).astimezone(datetime.timezone.utc).replace(microsecond=0)
    tag = f"v{name}"
    url = asset
    if asset_base_url is not None:
        url = f"{GITHUB_ASSET_BASE}/{tag}/{asset}"
    manifest = {
        "schema": 1,
        "version": f"{name}+{code}",
        "tag": tag,
        "title": f"DSH Go 测试 {name}",
        "publishedAt": published.isoformat().replace("+00:00", "Z"),
        "notes": notes.strip(),
        "assets": {"arm64": {"name": asset, "size": size, "sha256": digest, "url": url}},
    }
    out.mkdir(parents=True, exist_ok=True)
    target = out / asset
    if target.exists():
        if sha256(target) != digest:
            raise FeedError(f"{target} already exists with different bytes; refusing to replace a published file")
    else:
        with tempfile.NamedTemporaryFile(dir=out, prefix=".side-", suffix=".apk", delete=False) as handle:
            temporary = pathlib.Path(handle.name)
        try:
            shutil.copyfile(apk, temporary)
            if sha256(temporary) != digest:
                raise FeedError("copied APK does not match the verified source bytes")
            os.replace(temporary, target)
        except BaseException:
            temporary.unlink(missing_ok=True)
            raise
    atomic_write(out / "SHA256SUMS", f"{digest}  {asset}\n")
    # The manifest goes last: readers never see an offer before its file exists.
    atomic_write(out / "update.json", json.dumps(manifest, ensure_ascii=False, indent=2) + "\n")
    return manifest


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("apk", type=pathlib.Path, help="release arm64 APK built with tooling/build-apk.sh --side")
    parser.add_argument("--out", type=pathlib.Path, required=True, help="directory to serve at https://host/side/")
    parser.add_argument("--version", help="expected X.Y.Z[-pre][+code]; fails if the APK differs")
    parser.add_argument("--notes", type=pathlib.Path, help="Markdown release notes (shown in the app)")
    parser.add_argument("--github-release-assets", action="store_true", help="use the public fork's tagged GitHub Release asset URLs")
    parser.add_argument("--previous-manifest", type=pathlib.Path, help="published update.json baseline; required for GitHub release into a fresh output directory")
    parser.add_argument("--aapt2", help="aapt2 executable (default: PATH or ANDROID_HOME build-tools)")
    parser.add_argument("--apksigner", help="apksigner executable (default: PATH or ANDROID_HOME build-tools)")
    args = parser.parse_args()
    try:
        notes = args.notes.read_text(encoding="utf-8") if args.notes else ""
        manifest = generate(args.apk, args.out, version=args.version, notes=notes, asset_base_url=GITHUB_ASSET_BASE if args.github_release_assets else None, previous_manifest=args.previous_manifest, aapt2=args.aapt2, apksigner=args.apksigner)
    except (FeedError, OSError) as error:
        parser.exit(1, f"side feed: {error}\n")
    asset = manifest["assets"]["arm64"]
    print(f"DSH Go 测试 {manifest['version']}")
    print(f"{args.out}:")
    print(f"  {asset['sha256']}  {asset['name']}")
    print("  SHA256SUMS")
    print("  update.json")


if __name__ == "__main__":
    main()
