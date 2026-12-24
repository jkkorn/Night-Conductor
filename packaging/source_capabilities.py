#!/usr/bin/env python3
"""Regression guard for known screen-capture and external-input calls in Swift.

This is a lexical source check, not a sandbox or security proof. It does not
resolve function aliases, dynamic selectors, macros, subprocesses, network
requests or dependencies. Swift compilation remains responsible for syntax.
Comments and string contents are ignored; executable string interpolation is
checked. Normal app rendering, links, notifications and AX reads are allowed.
"""

import argparse
from bisect import bisect_right
from dataclasses import dataclass
from pathlib import Path
import re
import sys


DIRECT_CALLS = {
    "AXUIElementPerformAction": "external Accessibility action",
    "CGEventPost": "external input injection",
    "CGEventPostToPid": "external input injection",
    "CGEventTapPostEvent": "external input injection",
    "CGPostMouseEvent": "external input injection",
    "CGPostKeyboardEvent": "external input injection",
    "CGPostScrollWheelEvent": "external input injection",
    "CGWindowListCreateImage": "screen capture",
    "CGWindowListCreateImageFromArray": "screen capture",
    "CGDisplayCreateImage": "screen capture",
    "CGDisplayCreateImageForRect": "screen capture",
    "CGDisplayStreamCreate": "screen capture",
    "CGDisplayStreamCreateWithDispatchQueue": "screen capture",
    "CGDisplayStream": "screen capture stream",
    "SCStream": "screen capture stream",
}
CAPTURE_METHODS = {"captureImage", "captureSampleBuffer", "captureScreenshot"}
EVENT_METHODS = {"postToPid", "tapPostEvent"}
IDENTIFIER = re.compile(r"`?([A-Za-z_][A-Za-z_0-9]*)`?")


@dataclass(frozen=True)
class Finding:
    path: str
    line: int
    api: str
    capability: str

    def __str__(self):
        return f"{self.path}:{self.line}: {self.api}: prohibited {self.capability}"


def code_tokens(source):
    """Return (token, offset), skipping Swift comments and literal string text."""
    tokens = []
    size = len(source)

    def string_at(offset):
        end = offset
        while end < size and source[end] == "#":
            end += 1
        if end < size and source[end] == '"':
            quote = '"""' if source.startswith('"""', end) else '"'
            return end + len(quote), quote + source[offset:end], "\\" + source[offset:end]
        return None

    def scan_string(offset, closing, escape):
        while offset < size:
            if source.startswith(closing, offset):
                return offset + len(closing)
            if source.startswith(escape + "(", offset):
                offset = scan_code(offset + len(escape) + 1, interpolation=True)
            elif source.startswith(escape, offset):
                offset += len(escape) + 1
            else:
                offset += 1
        return size

    def scan_code(offset, interpolation=False):
        depth = 1 if interpolation else 0
        while offset < size:
            if source.startswith("//", offset):
                newline = source.find("\n", offset)
                offset = size if newline < 0 else newline + 1
            elif source.startswith("/*", offset):
                nesting = 1
                offset += 2
                while offset < size and nesting:
                    if source.startswith("/*", offset):
                        nesting += 1
                        offset += 2
                    elif source.startswith("*/", offset):
                        nesting -= 1
                        offset += 2
                    else:
                        offset += 1
            elif (start := string_at(offset)) is not None:
                offset = scan_string(*start)
            elif source[offset].isspace():
                offset += 1
            else:
                match = IDENTIFIER.match(source, offset)
                token = match.group(1) if match else source[offset]
                if interpolation and token == ")":
                    depth -= 1
                    if depth == 0:
                        return offset + 1
                elif interpolation and token == "(":
                    depth += 1
                tokens.append((token, offset))
                offset = match.end() if match else offset + 1
        return size

    scan_code(0)
    return tokens


def scan_source(source, path="<source>"):
    tokens = code_tokens(source)
    words = [token for token, _ in tokens]
    newlines = [i for i, char in enumerate(source) if char == "\n"]
    findings = []
    for index, (word, offset) in enumerate(tokens):
        previous = words[index - 1] if index else None
        following = words[index + 1:index + 5]
        capability = None
        if previous == "func":
            continue
        if word in DIRECT_CALLS and following[:1] == ["("]:
            capability = DIRECT_CALLS[word]
        elif word in {"SCStream", "CGDisplayStream"} and following[:3] == [".", "init", "("]:
            capability = DIRECT_CALLS[word]
        elif word == "SCScreenshotManager" and following[:1] == ["."]:
            if len(following) >= 3 and following[1] in CAPTURE_METHODS and following[2] == "(":
                capability = "screen capture"
        elif previous == "." and following[:1] == ["("]:
            if word in EVENT_METHODS or (word == "post" and following[:3] == ["(", "tap", ":"]):
                capability = "external input injection"
        if capability:
            findings.append(Finding(str(path), bisect_right(newlines, offset) + 1, word, capability))
    return findings


def scan_directory(directory):
    if not directory.is_dir():
        raise ValueError("Swift source directory does not exist")
    sources = sorted(directory.rglob("*.swift"))
    if not sources:
        raise ValueError("Swift source directory contains no Swift files")
    return [finding for path in sources for finding in scan_source(path.read_text(encoding="utf-8"), path)]


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("sources", nargs="?", type=Path,
                        default=Path(__file__).resolve().parents[1] / "NightConductor/Sources")
    args = parser.parse_args(argv)
    try:
        findings = scan_directory(args.sources)
    except (OSError, ValueError) as error:
        print("Source capability check failed: " + str(error), file=sys.stderr)
        return 1
    for finding in findings:
        print(finding, file=sys.stderr)
    if not findings:
        print("No known prohibited capture/input calls found (source regression guard only).")
    return int(bool(findings))


if __name__ == "__main__":
    sys.exit(main())
