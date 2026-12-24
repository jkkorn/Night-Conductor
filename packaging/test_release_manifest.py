"""Synthetic release artifacts and mocked Apple tools; no credentials or network."""

import hashlib
import json
import os
from pathlib import Path
import plistlib
import shutil
import stat
import subprocess
import sys
import tempfile
import unittest
from unittest import mock
import warnings
import zipfile

import release_manifest as manifest


HERE = Path(__file__).resolve().parent
REPO = HERE.parent


def make_bundle(root):
    app = root / manifest.APP_NAME
    (app / "Contents/MacOS").mkdir(parents=True)
    (app / "Contents/Resources").mkdir()
    info = {"CFBundleShortVersionString": "1.3.0", "CFBundleVersion": "19",
            "CFBundleIdentifier": manifest.BUNDLE_ID, "CFBundleExecutable": manifest.EXECUTABLE}
    (app / "Contents/Info.plist").write_bytes(plistlib.dumps(info))
    (app / "Contents/MacOS" / manifest.EXECUTABLE).write_bytes(b"synthetic executable")
    (app / "Contents/Resources/icon").write_bytes(b"synthetic resource")
    return app


def make_archive(app, archive, overrides=None, omit=()):
    overrides = overrides or {}
    with zipfile.ZipFile(archive, "w", compression=zipfile.ZIP_STORED) as target:
        for path in sorted(app.rglob("*")):
            if not path.is_file() and not path.is_symlink():
                continue
            relative = path.relative_to(app).as_posix()
            if relative in omit:
                continue
            name = app.name + "/" + relative
            if path.is_symlink():
                info = zipfile.ZipInfo(name)
                info.create_system = 3
                info.external_attr = (stat.S_IFLNK | 0o777) << 16
                target.writestr(info, os.fsencode(os.readlink(path)))
            elif relative in overrides:
                target.writestr(name, overrides[relative])
            else:
                target.write(path, name)


def cask_text(version, digest):
    return ('cask "night-conductor" do\n'
            '  version "' + version + '"\n'
            '  sha256 "' + digest + '"\n'
            '  url "' + manifest.CASK_URL + '"\n'
            '  app "' + manifest.APP_NAME + '"\n'
            '  desc "Keep this unrelated text unchanged"\nend\n')


class ManifestTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = make_bundle(self.root)
        self.archive = self.root / "Night-Conductor-1.3.0.zip"
        make_archive(self.app, self.archive)
        self.cask = self.root / "night-conductor.rb"
        self.digest = hashlib.sha256(self.archive.read_bytes()).hexdigest()
        self.cask.write_text(cask_text("1.3.0", self.digest))

    def verify(self, update=False):
        return manifest.verify(self.app, self.archive, self.cask, update)

    def set_info(self, **values):
        path = self.app / "Contents/Info.plist"
        info = plistlib.loads(path.read_bytes())
        info.update(values)
        path.write_bytes(plistlib.dumps(info))

    def assert_rejected_without_cask_write(self):
        original = self.cask.read_bytes()
        with self.assertRaises((manifest.ManifestError, zipfile.BadZipFile, OSError)):
            self.verify(update=True)
        self.assertEqual(self.cask.read_bytes(), original)

    def test_read_only_verification_matches_exact_zip_and_leaves_cask_untouched(self):
        before = self.cask.stat().st_mtime_ns
        result = self.verify()
        self.assertEqual(result["version"], "1.3.0")
        self.assertEqual(result["build"], "19")
        self.assertEqual(result["sha256"], self.digest)
        self.assertEqual(result["verified_bundle_files"], 3)
        self.assertFalse(result["cask_updated"])
        self.assertEqual(self.cask.stat().st_mtime_ns, before)

    def test_update_is_explicit_and_preserves_other_cask_content_and_mode(self):
        self.cask.write_text(cask_text("1.2.0", "0" * 64))
        self.cask.chmod(0o640)
        with self.assertRaises(manifest.ManifestError):
            self.verify()
        self.verify(update=True)
        self.assertEqual(self.cask.read_text(), cask_text("1.3.0", self.digest))
        self.assertEqual(stat.S_IMODE(self.cask.stat().st_mode), 0o640)
        self.assertEqual(self.verify()["sha256"], self.digest)

    def test_sha_mismatch_fails_even_with_matching_version(self):
        self.cask.write_text(cask_text("1.3.0", "f" * 64))
        with self.assertRaisesRegex(manifest.ManifestError, "does not match"):
            self.verify()

    def test_malformed_bundle_versions_fail_closed(self):
        for version in [True, 123, "1.3", "01.3.0", "1.3.0/../secret", "1.3.0\n"]:
            with self.subTest(version=version):
                self.set_info(CFBundleShortVersionString=version)
                self.assert_rejected_without_cask_write()

    def test_bundle_build_and_identity_are_validated(self):
        for fields in [{"CFBundleVersion": True}, {"CFBundleVersion": "19;echo bad"},
                       {"CFBundleIdentifier": "unrelated.app"}, {"CFBundleExecutable": "../other"}]:
            with self.subTest(fields=fields):
                self.set_info(CFBundleVersion="19", CFBundleIdentifier=manifest.BUNDLE_ID,
                              CFBundleExecutable=manifest.EXECUTABLE)
                self.set_info(**fields)
                self.assert_rejected_without_cask_write()

    def test_invalid_plist_and_missing_executable_are_rejected(self):
        path = self.app / "Contents/Info.plist"
        original = path.read_bytes()
        for raw in [b"not a plist", b'<?xml version="1.0"?><plist><dict>', plistlib.dumps(["not a dictionary"])]:
            with self.subTest(raw=raw):
                path.write_bytes(raw)
                self.assert_rejected_without_cask_write()
        path.write_bytes(original)
        (self.app / "Contents/MacOS" / manifest.EXECUTABLE).unlink()
        self.assert_rejected_without_cask_write()

    def test_archive_filename_and_embedded_version_must_match_bundle(self):
        wrong = self.archive.with_name("Night-Conductor-9.9.9.zip")
        shutil.copyfile(self.archive, wrong)
        with self.assertRaises(manifest.ManifestError):
            manifest.verify(self.app, wrong, self.cask, True)
        info = plistlib.loads((self.app / "Contents/Info.plist").read_bytes())
        info["CFBundleShortVersionString"] = "1.2.0"
        make_archive(self.app, self.archive, {"Contents/Info.plist": plistlib.dumps(info)})
        self.assert_rejected_without_cask_write()

    def test_matching_version_cannot_hide_modified_binary_or_resource(self):
        for relative in ["Contents/MacOS/NightConductor", "Contents/Resources/icon"]:
            with self.subTest(relative=relative):
                raw = (self.app / relative).read_bytes()
                make_archive(self.app, self.archive, {relative: b"X" * len(raw)})
                self.assert_rejected_without_cask_write()

    def test_missing_and_unexpected_archive_files_are_rejected(self):
        make_archive(self.app, self.archive, omit=["Contents/Resources/icon"])
        self.assert_rejected_without_cask_write()
        make_archive(self.app, self.archive)
        with zipfile.ZipFile(self.archive, "a") as target:
            target.writestr(manifest.APP_NAME + "/Contents/extra", b"unexpected")
        self.assert_rejected_without_cask_write()

    def test_duplicate_traversal_absolute_and_foreign_paths_are_rejected(self):
        for name in [manifest.APP_NAME + "/Contents/Info.plist", "../outside", "/absolute", "other.app/item", "x\\y"]:
            with self.subTest(name=name):
                make_archive(self.app, self.archive)
                with warnings.catch_warnings():
                    warnings.simplefilter("ignore", UserWarning)
                    with zipfile.ZipFile(self.archive, "a") as target:
                        target.writestr(name, b"unexpected")
                self.assert_rejected_without_cask_write()

    def test_malformed_zip_returns_cli_failure_without_a_traceback(self):
        self.archive.write_bytes(b"not a zip")
        result = subprocess.run([sys.executable, str(HERE / "release_manifest.py"), "verify", "--app", str(self.app),
                                 "--archive", str(self.archive), "--cask", str(self.cask), "--update-cask"], capture_output=True, text=True)
        self.assertEqual(result.returncode, 1)
        self.assertIn("Release verification failed:", result.stderr)
        self.assertNotIn("Traceback", result.stderr)

    def test_cask_requires_single_well_formed_literal_fields(self):
        original = self.cask.read_text()
        cases = [original + 'version "1.3.0"\n', original + 'version :latest\n',
                 original + 'sha256 ENV.fetch("DIGEST")\n', original.replace('version "1.3.0"', 'version :latest'),
                 original.replace(self.digest, "not-a-sha"), original.replace(manifest.CASK_URL, "https://unrelated.invalid/app.zip"),
                 original.replace('app "Night Conductor.app"', 'app "Another.app"')]
        for text in cases:
            with self.subTest(text=text):
                self.cask.write_text(text)
                self.assert_rejected_without_cask_write()

    def test_cask_and_archive_symlinks_are_not_followed(self):
        actual = self.cask.with_name("actual.rb")
        self.cask.rename(actual)
        self.cask.symlink_to(actual.name)
        with self.assertRaises(manifest.ManifestError):
            self.verify(True)
        self.assertEqual(actual.read_text(), cask_text("1.3.0", self.digest))
        self.cask.unlink()
        actual.rename(self.cask)
        archive_actual = self.archive.with_name("actual.zip")
        self.archive.rename(archive_actual)
        self.archive.symlink_to(archive_actual.name)
        self.assert_rejected_without_cask_write()

    def test_relative_bundle_symlink_must_match_and_stay_inside_bundle(self):
        link = self.app / "Contents/Resources/icon-alias"
        link.symlink_to("icon")
        make_archive(self.app, self.archive)
        self.verify(True)
        link.unlink()
        outside = self.root / "outside"
        outside.write_bytes(b"private synthetic data")
        link.symlink_to(outside)
        self.assert_rejected_without_cask_write()

    def test_only_appledouble_metadata_with_existing_counterparts_is_accepted(self):
        good = "__MACOSX/" + manifest.APP_NAME + "/Contents/._Info.plist"
        with zipfile.ZipFile(self.archive, "a") as target:
            target.writestr(good, b"synthetic AppleDouble metadata")
        self.verify(True)
        for bad in ["__MACOSX/unrelated.app/._item", "__MACOSX/" + manifest.APP_NAME + "/secret",
                    "__MACOSX/" + manifest.APP_NAME + "/._missing"]:
            with self.subTest(bad=bad):
                make_archive(self.app, self.archive)
                with zipfile.ZipFile(self.archive, "a") as target:
                    target.writestr(bad, b"unexpected")
                self.assert_rejected_without_cask_write()

    def test_directory_entries_must_be_real_empty_bundle_directories(self):
        cases = [
            (manifest.APP_NAME + "/Contents/Resources/escape/", stat.S_IFLNK | 0o777, b"../../../../outside"),
            (manifest.APP_NAME + "/Contents/Resources/", stat.S_IFDIR | 0o755, b"hidden payload"),
            (manifest.APP_NAME + "/unexpected/", stat.S_IFDIR | 0o755, b""),
            ("__MACOSX/" + manifest.APP_NAME + "/escape/", stat.S_IFLNK | 0o777, b"../../../../outside"),
            ("__MACOSX/" + manifest.APP_NAME + "/unexpected/", stat.S_IFDIR | 0o755, b""),
            ("__MACOSX/" + manifest.APP_NAME + "/Contents/._Info.plist", stat.S_IFLNK | 0o777, b"../../../../outside"),
        ]
        for name, mode, payload in cases:
            with self.subTest(name=name, mode=mode):
                make_archive(self.app, self.archive)
                with zipfile.ZipFile(self.archive, "a") as target:
                    entry = zipfile.ZipInfo(name)
                    entry.create_system = 3
                    entry.external_attr = mode << 16
                    target.writestr(entry, payload)
                self.assert_rejected_without_cask_write()

    def test_matching_bytes_cannot_hide_special_file_or_changed_permissions(self):
        for mode in [stat.S_IFIFO | 0o644, stat.S_IFCHR | 0o644, stat.S_IFREG | 0o755]:
            with self.subTest(mode=mode):
                make_archive(self.app, self.archive)
                with zipfile.ZipFile(self.archive) as source:
                    members = [(entry, source.read(entry)) for entry in source.infolist()]
                with zipfile.ZipFile(self.archive, "w") as target:
                    for entry, payload in members:
                        if entry.filename.endswith("/Contents/MacOS/NightConductor"):
                            entry.create_system = 3
                            entry.external_attr = mode << 16
                        target.writestr(entry, payload)
                self.assert_rejected_without_cask_write()

    def test_explicit_bundle_and_metadata_directories_are_accepted(self):
        with zipfile.ZipFile(self.archive, "a") as target:
            for name in [manifest.APP_NAME + "/", manifest.APP_NAME + "/Contents/",
                         "__MACOSX/", "__MACOSX/" + manifest.APP_NAME + "/Contents/"]:
                entry = zipfile.ZipInfo(name)
                entry.create_system = 3
                entry.external_attr = (stat.S_IFDIR | 0o755) << 16
                target.writestr(entry, b"")
        self.verify(True)

    @unittest.skipUnless(sys.platform == "darwin", "ditto is a macOS tool")
    def test_real_ditto_archive_matches_the_synthetic_bundle(self):
        self.archive.unlink()
        subprocess.run(["/usr/bin/ditto", "-c", "-k", "--sequesterRsrc", "--keepParent",
                        str(self.app), str(self.archive)], check=True, capture_output=True)
        self.verify(True)

    def test_size_and_entry_limits_fail_closed(self):
        for name, limit in [("MAX_CASK_BYTES", 1), ("MAX_ARCHIVE_BYTES", 1), ("MAX_MEMBER_BYTES", 1), ("MAX_MEMBERS", 1)]:
            with self.subTest(limit=name), mock.patch.object(manifest, name, limit):
                self.assert_rejected_without_cask_write()

    def test_failed_atomic_replace_keeps_original_cask_and_removes_temporary_file(self):
        self.cask.write_text(cask_text("1.2.0", "0" * 64))
        with mock.patch.object(manifest.os, "replace", side_effect=OSError("synthetic write failure")):
            self.assert_rejected_without_cask_write()
        self.assertEqual(list(self.root.glob(".release-cask-*")), [])


class ReleaseGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.project = self.root / "NightConductor"
        self.packaging = self.root / "packaging"
        self.bin = self.root / "bin"
        for directory in [self.project, self.packaging, self.bin]:
            directory.mkdir()
        shutil.copyfile(REPO / "NightConductor/release.sh", self.project / "release.sh")
        shutil.copyfile(HERE / "release_manifest.py", self.packaging / "release_manifest.py")
        self.app = make_bundle(self.project / "dist")
        self.cask = self.packaging / "night-conductor.rb"
        self.cask.write_text(cask_text("1.2.0", "0" * 64))
        self.log = self.root / "commands.jsonl"
        build = self.project / "build-app.sh"
        build.write_text('#!/bin/sh\nexit 0\n')
        build.chmod(0o755)
        stub = '''#!/usr/bin/env python3
import json,os,pathlib,sys,zipfile
tool=pathlib.Path(sys.argv[0]).name;args=sys.argv[1:]
with open(os.environ['COMMAND_LOG'],'a') as log:log.write(json.dumps([tool,args])+'\\n')
stage=tool
if tool=='codesign':
    stage='developer-id' if '-dvv' in args else 'signature'
    if stage=='developer-id':print('Authority=Developer ID Application: Synthetic')
elif tool=='xcrun':stage=' '.join(args[:2])
elif tool=='spctl':stage='gatekeeper'
if os.environ.get('FAIL_STAGE')==stage:sys.exit(1)
if tool=='ditto':
    app=pathlib.Path(args[-2])
    with zipfile.ZipFile(args[-1],'w') as archive:
        for path in app.rglob('*'):
            if path.is_file():archive.write(path,app.name+'/'+path.relative_to(app).as_posix())
if stage=='stapler staple':(pathlib.Path(args[-1])/'Contents/stapled-ticket').write_text('synthetic ticket')
if stage=='stapler validate' and not (pathlib.Path(args[-1])/'Contents/stapled-ticket').exists():sys.exit(1)
'''
        for name in ["codesign", "xcrun", "spctl", "ditto"]:
            path = self.bin / name
            path.write_text(stub)
            path.chmod(0o755)

    def run_release(self, failure=""):
        env = dict(os.environ, COMMAND_LOG=str(self.log), FAIL_STAGE=failure,
                   PATH=str(self.bin) + os.pathsep + os.environ.get("PATH", ""))
        return subprocess.run(["bash", "release.sh"], cwd=self.project, env=env, capture_output=True, text=True, timeout=20)

    def test_release_checks_final_stapled_bundle_before_updating_metadata(self):
        result = self.run_release()
        self.assertEqual(result.returncode, 0, result.stderr)
        archive = self.project / "dist/Night-Conductor-1.3.0.zip"
        receipt = manifest.verify(self.app, archive, self.cask)
        self.assertEqual(receipt["verified_bundle_files"], 4)
        commands = [json.loads(line) for line in self.log.read_text().splitlines()]
        stages = [tool + " " + " ".join(args[:2]) for tool, args in commands]
        signature = next(i for i, x in enumerate(stages) if x.startswith("codesign --verify"))
        staple = next(i for i, x in enumerate(stages) if x.startswith("xcrun stapler staple"))
        validate = next(i for i, x in enumerate(stages) if x.startswith("xcrun stapler validate"))
        gatekeeper = next(i for i, x in enumerate(stages) if x.startswith("spctl --assess"))
        final_zip = max(i for i, x in enumerate(stages) if x.startswith("ditto "))
        self.assertLess(staple, signature)
        self.assertLess(signature, validate)
        self.assertLess(validate, gatekeeper)
        self.assertLess(gatekeeper, final_zip)
        self.assertIn("Nothing has been published", result.stdout)
        self.assertFalse(any(tool == "gh" for tool, _ in commands))

    def test_any_signing_notarization_or_gatekeeper_failure_stops_before_metadata_update(self):
        original = self.cask.read_bytes()
        for failure in ["developer-id", "notarytool submit", "stapler staple", "signature", "stapler validate", "gatekeeper"]:
            with self.subTest(failure=failure):
                result = self.run_release(failure)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(self.cask.read_bytes(), original)
                self.assertNotIn("✓ Notarized release", result.stdout)


if __name__ == "__main__":
    unittest.main()
