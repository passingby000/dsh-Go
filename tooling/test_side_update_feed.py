"""Exercise the side feed with fake APKs, tools and filesystem; no network."""

from __future__ import annotations

import datetime
import json
import zipfile
import pathlib
import sys
import tempfile
import unittest
from unittest import mock

import side_update_feed as feed
from check_apk_jni import REQUIRED_CLASSES
from test_check_apk_jni import dex_fixture


class SideFeedTest(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory(prefix="side-feed-")
        self.addCleanup(self.temporary.cleanup)
        self.root = pathlib.Path(self.temporary.name)
        self.out = self.root / "public/side"
        self.apk = self.root / "app-arm64-release.apk"
        self.package = feed.SIDE_PACKAGE
        self.name = "2.2.0-goal.1"
        self.code = 12211733
        self.badging = None
        self.signer = feed.SIDE_SIGNER_SHA256
        self.zip_entries = ["lib/arm64-v8a/libapp.so"]
        self.jni_ok = True
        self.signer_ok = True
        self.write_apk()

    def write_apk(self, data: bytes | None = None):
        with zipfile.ZipFile(self.apk, 'w') as archive:
            archive.writestr('lib/arm64-v8a/libapp.so', data if data is not None else (self.name + str(self.code)).encode() * 4)

    def badging_tool(self, _tool, _path):
        return self.badging or (self.package, self.name, self.code)

    def verify_tool(self, _tool, _path):
        if not self.signer_ok:
            raise feed.FeedError("signature invalid")
        return None

    def check_abi(self, _flavor, _entries):
        return None

    def check_jni(self, _path):
        if not self.jni_ok:
            raise feed.ApkJniError("JNI classes missing")
        return None

    def run_feed(self, **kwargs):
        with mock.patch.object(feed, "apk_badging", self.badging_tool), \
                mock.patch.object(feed, "verify_signer", self.verify_tool), \
                mock.patch.object(feed, "check_abis", self.check_abi), \
                mock.patch.object(feed, "check_apk_jni", self.check_jni):
            return feed.generate(self.apk, self.out, aapt2="aapt2", apksigner="apksigner", **kwargs)

    def test_first_publish_writes_relative_manifest_and_checksums_beside_apk(self):
        when = datetime.datetime(2026, 12, 21, 10, 0, tzinfo=datetime.timezone.utc)
        manifest = self.run_feed(notes="  Goal changes\n", now=when)
        expected_name = "dsh-go-test-2.2.0-goal.1-arm64.apk"
        expected_sha = feed.sha256(self.apk)
        self.assertEqual(manifest["version"], "2.2.0-goal.1+12211733")
        self.assertEqual(manifest["publishedAt"], "2026-12-21T10:00:00Z")
        self.assertEqual(manifest["notes"], "Goal changes")
        self.assertEqual(manifest["assets"], {"arm64": {
            "name": expected_name, "size": self.apk.stat().st_size, "sha256": expected_sha, "url": expected_name,
        }})
        self.assertEqual(json.loads((self.out / "update.json").read_text(encoding="utf-8")), manifest)
        self.assertEqual((self.out / "SHA256SUMS").read_text(encoding="utf-8"), f"{expected_sha}  {expected_name}\n")
        self.assertEqual((self.out / expected_name).read_bytes(), self.apk.read_bytes())
        self.assertEqual(sorted(p.name for p in self.out.iterdir()), sorted(["update.json", "SHA256SUMS", expected_name]))

    def published_baseline(self, version="2.1.0+12211732"):
        path = self.root / "published/update.json"
        path.parent.mkdir(exist_ok=True)
        path.write_text(json.dumps({"schema": 1, "version": version, "assets": {"arm64": {}}}), encoding="utf-8")
        return path

    def test_public_fork_release_uses_absolute_tagged_asset_urls(self):
        manifest = self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE + "/",
                                 previous_manifest=self.published_baseline())
        asset = 'dsh-go-test-2.2.0-goal.1-arm64.apk'
        self.assertEqual(manifest['assets']['arm64']['url'],
                         f'https://github.com/passingby000/dsh-Go/releases/download/v2.2.0-goal.1/{asset}')
        self.assertEqual(manifest['assets']['arm64']['name'], asset)
        with self.assertRaisesRegex(feed.FeedError, 'asset base'):
            self.run_feed(asset_base_url='https://github.com/ccch1mneyyy/dsh-go/releases/download',
                          previous_manifest=self.published_baseline())
        self.assertEqual(json.loads((self.out / 'update.json').read_text(encoding='utf-8')), manifest)

    def test_version_is_optional_but_when_given_must_match_name_and_code(self):
        for expected in ("2.2.0-goal.1", "2.2.0-goal.1+12211733"):
            with self.subTest(expected=expected):
                self.out = self.root / expected
                self.run_feed(version=expected)
        for expected in ("2.2.0-goal.2", "2.2.0-goal.1+12211734", "2.2.0-goal.1+x", "bad"):
            with self.subTest(expected=expected), self.assertRaises(feed.FeedError):
                self.run_feed(version=expected)

    def test_published_files_are_immutable_and_next_build_must_increase_both_orders(self):
        self.run_feed()
        target = self.out / "dsh-go-test-2.2.0-goal.1-arm64.apk"
        before = target.read_bytes()
        self.write_apk(b"different bytes with the same version")
        with self.assertRaisesRegex(feed.FeedError, "must be greater"):
            self.run_feed()
        self.assertEqual(target.read_bytes(), before)
        # A new version name with a lower build number is refused too.
        self.name, self.code = "2.3.0", 12211732
        with self.assertRaisesRegex(feed.FeedError, "must be greater"):
            self.run_feed()
        self.name, self.code = "2.2.0-goal.2", 12211734
        manifest = self.run_feed()
        self.assertEqual(manifest["version"], "2.2.0-goal.2+12211734")
        self.assertEqual(target.read_bytes(), before)
        self.assertEqual(len(list(self.out.glob("*.apk"))), 2)

    def test_semver_prerelease_must_be_newer_even_with_a_higher_code(self):
        for old, new in [("2.2.0", "2.2.0-alpha.1"), ("2.2.0-rc.1", "2.2.0-beta.2"), ("2.2.0-goal.1", "2.2.0-goal.1")]:
            with self.subTest(old=old, new=new):
                self.out = self.root / old
                self.name, self.code = old, 100
                self.run_feed()
                self.name, self.code = new, 200
                with self.assertRaisesRegex(feed.FeedError, "must be newer"):
                    self.run_feed()
        self.out = self.root / "prerelease-ok"
        self.name, self.code = "2.2.0-beta.2", 100
        self.run_feed()
        self.name, self.code = "2.2.0-beta.10", 101
        self.run_feed()
        self.name, self.code = "2.2.0", 102
        self.run_feed()

    def test_wrong_package_invalid_code_or_abi_does_not_publish(self):
        self.package = "io.github.ccch1mneyyy.dsh_app"
        with self.assertRaisesRegex(feed.FeedError, "package"):
            self.run_feed()
        self.package = feed.SIDE_PACKAGE
        for code in (1, 0, 2100000001):
            with self.subTest(code=code):
                self.code = code
                with self.assertRaises(feed.FeedError):
                    self.run_feed()
        self.code = 12211733
        self.check_abi = lambda *_: (_ for _ in ()).throw(feed.ReleaseError("wrong ABI"))
        with self.assertRaises(feed.FeedError):
            self.run_feed()
        self.assertFalse(self.out.exists())

    def test_invalid_signature_or_missing_jni_does_not_publish(self):
        self.signer_ok = False
        with self.assertRaisesRegex(feed.FeedError, "signature invalid"):
            self.run_feed()
        self.signer_ok = True
        self.jni_ok = False
        with self.assertRaisesRegex(feed.FeedError, "JNI classes missing"):
            self.run_feed()
        self.assertFalse(self.out.exists())

    def test_existing_malformed_manifest_or_different_published_file_is_not_overwritten(self):
        self.out.mkdir(parents=True)
        (self.out / "update.json").write_text("{bad", encoding="utf-8")
        with self.assertRaisesRegex(feed.FeedError, "not a valid side feed"):
            self.run_feed()
        (self.out / "update.json").write_text(json.dumps({
            "schema": 1, "version": "2.1.0+12211732", "assets": {"arm64": {}},
        }), encoding="utf-8")
        target = self.out / "dsh-go-test-2.2.0-goal.1-arm64.apk"
        target.write_bytes(b"already served other file")
        with self.assertRaisesRegex(feed.FeedError, "different bytes"):
            self.run_feed()
        self.assertEqual(target.read_bytes(), b"already served other file")
        self.assertEqual(json.loads((self.out / "update.json").read_text(encoding="utf-8"))["version"], "2.1.0+12211732")

    def test_fresh_github_staging_requires_published_baseline_before_writing(self):
        for baseline in (None, self.root / "missing/update.json"):
            with self.subTest(baseline=baseline), self.assertRaises(feed.FeedError):
                self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=baseline)
            self.assertFalse(self.out.exists())
        (self.root / "bad.json").write_text("{bad", encoding="utf-8")
        with self.assertRaisesRegex(feed.FeedError, "not a valid side feed"):
            self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=self.root / "bad.json")
        self.assertFalse(self.out.exists())

    def test_published_baseline_blocks_old_offers_even_with_empty_staging_and_archived_files(self):
        baseline = self.published_baseline("2.2.0-goal.3+12212008")
        for name, code, error in (("2.2.0-goal.3", 12212009, "must be newer"),
                                  ("2.2.0-goal.2", 12212009, "must be newer"),
                                  ("2.2.0-goal.4", 12212008, "must be greater")):
            with self.subTest(name=name, code=code):
                self.name, self.code = name, code
                with self.assertRaisesRegex(feed.FeedError, error):
                    self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=baseline)
                self.assertFalse(self.out.exists())
        self.name, self.code = "2.2.0-goal.4", 12212009
        self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=baseline)
        # Retaining a local previous offer still enforces the newer published baseline.
        self.name, self.code = "2.2.0-goal.5", 12212010
        self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=baseline)
        self.name, self.code = "2.2.0-goal.4", 12212011
        with self.assertRaisesRegex(feed.FeedError, "must be newer"):
            self.run_feed(asset_base_url=feed.GITHUB_ASSET_BASE, previous_manifest=baseline)
        self.assertEqual(len(list(self.out.glob("*.apk"))), 2)

    def test_cli_forwards_published_baseline_to_github_generation(self):
        baseline = self.published_baseline("2.2.0-goal.3+12212008")
        result = {"version": "2.2.0-goal.4+12212009",
                  "assets": {"arm64": {"sha256": "a" * 64, "name": "candidate.apk"}}}
        argv = ["side_update_feed.py", str(self.apk), "--out", str(self.out),
                "--github-release-assets", "--previous-manifest", str(baseline)]
        with mock.patch.object(sys, "argv", argv), \
                mock.patch.object(feed, "generate", return_value=result) as generate, \
                mock.patch("builtins.print"):
            feed.main()
        generate.assert_called_once_with(self.apk, self.out, version=None, notes="",
                                         asset_base_url=feed.GITHUB_ASSET_BASE,
                                         previous_manifest=baseline, aapt2=None, apksigner=None)

    def test_missing_apk_or_sdk_tools_fails_without_publishing(self):
        self.apk.unlink()
        with self.assertRaisesRegex(feed.FeedError, "not found"):
            self.run_feed()
        self.write_apk()
        with self.assertRaisesRegex(feed.FeedError, "required"):
            feed.generate(self.apk, self.out, aapt2=None, apksigner=None)
        self.assertFalse(self.out.exists())

    def test_real_dex_fixture_passes_jni_and_signature_parser_checks_exactly_one_signer(self):
        import zipfile
        with zipfile.ZipFile(self.apk, "w") as apk:
            apk.writestr("lib/arm64-v8a/libapp.so", b"x")
            apk.writestr("classes.dex", dex_fixture(REQUIRED_CLASSES))
        self.check_jni = lambda path: __import__("check_apk_jni").check_apk_jni(path)
        manifest = self.run_feed()
        self.assertEqual(manifest["version"], "2.2.0-goal.1+12211733")
        certificate = feed.SIDE_SIGNER_SHA256
        output = f"Signer #1 certificate DN: CN=Android Debug\nSigner #1 certificate SHA-256 digest: {certificate}\n"
        with mock.patch.object(feed.subprocess, "run", return_value=mock.Mock(returncode=0, stdout=output, stderr="")) as run:
            feed.verify_signer("apksigner", self.apk)
            run.assert_called_once_with(["apksigner", "verify", "--print-certs", str(self.apk)],
                                        capture_output=True, text=True, timeout=120)
        for text in (output.replace(certificate, "0" * 64), output + output, "Signer #1 certificate SHA-256 digest: abc\n"):
            with self.subTest(text=text[:50]), mock.patch.object(feed.subprocess, "run",
                    return_value=mock.Mock(returncode=0, stdout=text, stderr="")):
                with self.assertRaises(feed.FeedError):
                    feed.verify_signer("apksigner", self.apk)
        with mock.patch.object(feed.subprocess, "run", return_value=mock.Mock(returncode=1, stdout="", stderr="bad")):
            with self.assertRaisesRegex(feed.FeedError, "verification failed"):
                feed.verify_signer("apksigner", self.apk)


if __name__ == "__main__":
    unittest.main()
