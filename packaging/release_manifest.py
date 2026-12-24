#!/usr/bin/env python3
"""Verify a release ZIP against its bundle and Homebrew cask; never publish."""

import argparse
import hashlib
import json
import os
from pathlib import Path, PurePosixPath
import plistlib
import re
import stat
import sys
import tempfile
from xml.parsers.expat import ExpatError
import zipfile


APP_NAME = "Night Conductor.app"
EXECUTABLE = "NightConductor"
BUNDLE_ID = "app.night-conductor"
MAX_PLIST_BYTES = 256 * 1024
MAX_CASK_BYTES = 128 * 1024
MAX_ARCHIVE_BYTES = 2 * 1024 * 1024 * 1024
MAX_MEMBER_BYTES = 1024 * 1024 * 1024
MAX_MEMBERS = 10_000
VERSION = re.compile(r"(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\.(?:0|[1-9][0-9]*)\Z")
CASK_URL = "https://github.com/jkkorn/Night-Conductor/releases/download/v#{version}/Night-Conductor-#{version}.zip"


class ManifestError(ValueError):
    pass


def regular_bytes(path, limit):
    if not stat.S_ISREG(path.lstat().st_mode):
        raise ManifestError("Expected a regular file: " + path.name)
    with path.open("rb") as handle:
        data = handle.read(limit + 1)
    if len(data) > limit:
        raise ManifestError("File exceeds size limit: " + path.name)
    return data


def bundle_info(app):
    if app.name != APP_NAME or app.is_symlink() or not app.is_dir():
        raise ManifestError("Expected a regular " + APP_NAME + " bundle directory")
    raw = regular_bytes(app / "Contents/Info.plist", MAX_PLIST_BYTES)
    try:
        info = plistlib.loads(raw)
    except (ValueError, plistlib.InvalidFileException, ExpatError, OverflowError) as error:
        raise ManifestError("Malformed bundle Info.plist") from error
    if not isinstance(info, dict):
        raise ManifestError("Bundle Info.plist must be a dictionary")
    version = info.get("CFBundleShortVersionString")
    build = info.get("CFBundleVersion")
    if not isinstance(version, str) or not VERSION.fullmatch(version):
        raise ManifestError("Release version must contain exactly three numeric components")
    if not isinstance(build, str) or not re.fullmatch(r"[0-9]+(?:\.[0-9]+){0,2}", build):
        raise ManifestError("Malformed bundle build number")
    if info.get("CFBundleIdentifier") != BUNDLE_ID or info.get("CFBundleExecutable") != EXECUTABLE:
        raise ManifestError("Unexpected bundle identity or executable")
    executable = app / "Contents/MacOS" / EXECUTABLE
    if not executable.is_file() or executable.is_symlink():
        raise ManifestError("Missing regular bundle executable")
    return version, build


def digest_stream(handle):
    digest = hashlib.sha256()
    size = 0
    while True:
        chunk = handle.read(1024 * 1024)
        if not chunk:
            return digest.hexdigest(), size
        size += len(chunk)
        if size > MAX_MEMBER_BYTES:
            raise ManifestError("Archive member exceeds size limit")
        digest.update(chunk)


def bundle_members(app):
    result = {}
    root = app.resolve()
    for directory, directories, filenames in os.walk(app, followlinks=False):
        base = Path(directory)
        entries = list(filenames)
        for name in list(directories):
            if (base / name).is_symlink():
                directories.remove(name)
                entries.append(name)
        for name in entries:
            path = base / name
            relative = path.relative_to(app).as_posix()
            mode = path.lstat().st_mode
            if stat.S_ISLNK(mode):
                target = os.readlink(path)
                try:
                    path.resolve(strict=True).relative_to(root)
                except (ValueError, OSError, RuntimeError) as error:
                    raise ManifestError("Bundle symlink escapes the bundle or is broken") from error
                if os.path.isabs(target):
                    raise ManifestError("Bundle symlinks must be relative")
                payload = os.fsencode(target)
                result[relative] = (True, hashlib.sha256(payload).hexdigest(), len(payload), None)
            elif stat.S_ISREG(mode):
                with path.open("rb") as handle:
                    digest, size = digest_stream(handle)
                result[relative] = (False, digest, size, stat.S_IMODE(mode))
            else:
                raise ManifestError("Bundle contains a non-file entry")
            if len(result) > MAX_MEMBERS:
                raise ManifestError("Bundle contains too many files")
    return result


def bundle_directories(app):
    directories = {""}
    for directory, children, _ in os.walk(app, followlinks=False):
        base = Path(directory)
        children[:] = [name for name in children if not (base / name).is_symlink()]
        directories.add("" if base == app else base.relative_to(app).as_posix())
    return directories


def archive_digest(app, archive, version):
    if archive.name != "Night-Conductor-" + version + ".zip":
        raise ManifestError("Archive filename does not match the bundle version")
    before = archive.lstat()
    if not stat.S_ISREG(before.st_mode) or before.st_size > MAX_ARCHIVE_BYTES:
        raise ManifestError("Expected a regular release ZIP within the size limit")
    expected = bundle_members(app)
    expected_directories = bundle_directories(app)
    observed = {}
    names = set()
    with zipfile.ZipFile(archive) as bundle_zip:
        members = bundle_zip.infolist()
        if len(members) > MAX_MEMBERS or sum(m.file_size for m in members) > MAX_ARCHIVE_BYTES:
            raise ManifestError("Archive contains too many entries or too much uncompressed data")
        for member in members:
            name = member.filename
            parts = name.rstrip("/").split("/")
            if name in names or name.startswith("/") or "\\" in name or any(p in {"", ".", ".."} for p in parts):
                raise ManifestError("Duplicate or unsafe archive path")
            names.add(name)
            if member.flag_bits & 1 or member.file_size > MAX_MEMBER_BYTES:
                raise ManifestError("Encrypted or oversized archive member")
            mode = member.external_attr >> 16
            kind = stat.S_IFMT(mode)
            is_directory = member.is_dir()
            # A trailing slash alone does not establish a directory. Unix ZIP
            # attributes can otherwise disguise a symlink or special file.
            if is_directory:
                if kind not in {0, stat.S_IFDIR} or member.file_size != 0:
                    raise ManifestError("Invalid archive directory entry")
            elif kind not in {0, stat.S_IFREG, stat.S_IFLNK}:
                raise ManifestError("Archive contains a special file")
            # ditto may preserve AppleDouble metadata alongside the app.
            if parts[0] == "__MACOSX":
                if len(parts) > 1 and parts[1] not in {APP_NAME, "._" + APP_NAME}:
                    raise ManifestError("Unexpected metadata outside the app")
                if is_directory:
                    relative = PurePosixPath(*parts[2:]).as_posix() if len(parts) > 2 else ""
                    if relative not in expected_directories:
                        raise ManifestError("Archive metadata directory has no bundle counterpart")
                else:
                    if kind == stat.S_IFLNK:
                        raise ManifestError("Archive metadata cannot be a symlink")
                    if not parts[-1].startswith("._"):
                        raise ManifestError("Unexpected file in archive metadata")
                    original = app.parent.joinpath(*parts[1:-1], parts[-1][2:])
                    if not original.exists():
                        raise ManifestError("Archive metadata has no bundle counterpart")
                continue
            if parts[0] != APP_NAME:
                raise ManifestError("Archive contains content outside the app")
            if is_directory:
                relative = PurePosixPath(*parts[1:]).as_posix() if len(parts) > 1 else ""
                if relative not in expected_directories:
                    raise ManifestError("Archive directory has no bundle counterpart")
                continue
            relative = PurePosixPath(*parts[1:]).as_posix()
            wanted = expected.get(relative)
            if wanted is None or member.file_size != wanted[2]:
                raise ManifestError("Archive file list or size differs from the bundle")
            is_link = kind == stat.S_IFLNK
            with bundle_zip.open(member) as handle:
                digest, size = digest_stream(handle)
            observed[relative] = (is_link, digest, size, None if is_link else stat.S_IMODE(mode))
    if observed != expected:
        raise ManifestError("Archive contents differ from the verified bundle")
    digest = hashlib.sha256()
    with archive.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    after = archive.stat()
    if (before.st_ino, before.st_size, before.st_mtime_ns) != (after.st_ino, after.st_size, after.st_mtime_ns):
        raise ManifestError("Archive changed during verification")
    return digest.hexdigest(), len(expected)


def cask_fields(cask):
    raw = regular_bytes(cask, MAX_CASK_BYTES)
    try:
        text = raw.decode("utf-8")
    except UnicodeDecodeError as error:
        raise ManifestError("Cask must be UTF-8") from error
    fields = {}
    for key in ("version", "sha256", "url", "app"):
        declarations = re.findall(r'^[ \t]*' + key + r'\b', text, re.MULTILINE)
        matches = list(re.finditer(r'^[ \t]*' + key + r'[ \t]+"([^"\r\n]*)"[ \t]*(?:#[^\r\n]*)?$', text, re.MULTILINE))
        if len(declarations) != 1 or len(matches) != 1:
            raise ManifestError("Cask must contain exactly one literal " + key)
        fields[key] = matches[0]
    if not VERSION.fullmatch(fields["version"].group(1)) or not re.fullmatch(r"[0-9a-f]{64}", fields["sha256"].group(1)):
        raise ManifestError("Malformed cask version or SHA256")
    if fields["url"].group(1) != CASK_URL or fields["app"].group(1) != APP_NAME:
        raise ManifestError("Unexpected cask release URL or app name")
    return raw, text, fields


def verify(app, archive, cask, update=False):
    version, build = bundle_info(app)
    digest, count = archive_digest(app, archive, version)
    raw, text, fields = cask_fields(cask)
    if update:
        replacements = [(fields[key].span(1), value) for key, value in (("version", version), ("sha256", digest))]
        for (start, end), value in sorted(replacements, reverse=True):
            text = text[:start] + value + text[end:]
        if regular_bytes(cask, MAX_CASK_BYTES) != raw:
            raise ManifestError("Cask changed during verification")
        mode = stat.S_IMODE(cask.stat().st_mode)
        descriptor, temporary = tempfile.mkstemp(prefix=".release-cask-", dir=cask.parent)
        try:
            with os.fdopen(descriptor, "wb") as handle:
                handle.write(text.encode("utf-8"))
                handle.flush()
                os.fsync(handle.fileno())
            os.chmod(temporary, mode)
            os.replace(temporary, cask)
        finally:
            if os.path.exists(temporary):
                os.unlink(temporary)
    elif fields["version"].group(1) != version or fields["sha256"].group(1) != digest:
        raise ManifestError("Cask version/SHA256 does not match this release ZIP; use --update-cask explicitly to prepare it")
    return {"version": version, "build": build, "sha256": digest, "archive": archive.name,
            "verified_bundle_files": count, "cask_updated": bool(update)}


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    commands = parser.add_subparsers(dest="command", required=True)
    version = commands.add_parser("version", help="Validate bundle identity and print its release version")
    version.add_argument("--app", required=True, type=Path)
    check = commands.add_parser("verify", help="Validate exact archive contents and cask metadata")
    check.add_argument("--app", required=True, type=Path)
    check.add_argument("--archive", required=True, type=Path)
    check.add_argument("--cask", required=True, type=Path)
    check.add_argument("--update-cask", action="store_true", help="Atomically update version/SHA256 after all artifact checks pass; never publish")
    args = parser.parse_args(argv)
    try:
        if args.command == "version":
            print(bundle_info(args.app)[0])
        else:
            print(json.dumps(verify(args.app, args.archive, args.cask, args.update_cask), sort_keys=True))
        return 0
    except (ManifestError, OSError, zipfile.BadZipFile, RuntimeError, ValueError) as error:
        print("Release verification failed: " + str(error), file=sys.stderr)
        return 1


if __name__ == "__main__":
    sys.exit(main())
