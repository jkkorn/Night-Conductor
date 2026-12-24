"""Direct-call regression coverage, not a sandbox or a complete privacy audit."""

from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

import source_capabilities as guard


class SourceCapabilitiesTests(unittest.TestCase):
    def test_every_named_direct_api_is_rejected_as_a_call(self):
        for api in guard.DIRECT_CALLS:
            with self.subTest(api=api):
                self.assertEqual(len(guard.scan_source(f"let value = Module.{api}\n/* comment */ (argument)")), 1)

    def test_modern_screen_capture_initializers_and_manager_calls_are_rejected(self):
        for expression in ["SCStream.init(filter: filter)", "CGDisplayStream.init(width: 10)"] + [
            "SCScreenshotManager." + method + "(contentFilter: filter)" for method in guard.CAPTURE_METHODS
        ]:
            with self.subTest(expression=expression):
                self.assertEqual(len(guard.scan_source(expression)), 1)

    def test_swift_event_post_selectors_are_rejected(self):
        for expression in ["event.post(tap: .cghidEventTap)", "event.postToPid(42)",
                           "event.tapPostEvent(proxy: proxy)"]:
            with self.subTest(expression=expression):
                self.assertEqual(len(guard.scan_source(expression)), 1)

    def test_comments_literals_and_type_references_are_not_calls(self):
        source = '''// AXUIElementPerformAction(value)
/* SCStream(filter) /* CGEventPost(tap, value) */ SCScreenshotManager.captureImage(value) */
let normal = "CGDisplayCreateImage(display)"
let escaped = "\\\" CGEventPost(event)"
let raw = #"AXUIElementPerformAction(value)"#
let multiline = """
SCStream(filter: nil)
"""
let rawMultiline = ##"""
CGEventPost(event)
"""##
let captureType: SCStream? = nil
func AXUIElementPerformAction(value: Int) {}
'''
        self.assertEqual(guard.scan_source(source), [])

    def test_executable_interpolation_is_checked_in_normal_raw_and_multiline_strings(self):
        for source in ['let s = "value: \\(AXUIElementPerformAction(value))"',
                       'let s = #"value: \\#(CGEventPost(tap, event))"#',
                       'let s = """\nvalue: \\(SCStream(filter: f))\n"""',
                       'let s = "value: \\(format("x", CGDisplayCreateImage(display)))"']:
            with self.subTest(source=source):
                self.assertEqual(len(guard.scan_source(source)), 1)

    def test_escaped_interpolation_does_not_look_executable(self):
        source = 'let s = "\\\\(CGEventPost(tap, event))"\nlet raw = #"\\(SCStream(filter))"#'
        self.assertEqual(guard.scan_source(source), [])

    def test_normal_app_ui_and_read_only_accessibility_are_allowed(self):
        source = '''
let renderer = ImageRenderer(content: ShareCard())
NSWorkspace.shared.open(url)
AXUIElementCopyAttributeValue(element, attribute, &value)
AXUIElementSetAttributeValue(root, "AXManualAccessibility" as CFString, kCFBooleanTrue)
let app = AXUIElementCreateApplication(pid)
Button("Open") { openSettings() }
NotificationCenter.default.post(name: .updated, object: nil)
UsageAlerts.post(alert)
'''
        self.assertEqual(guard.scan_source(source), [])

    def test_reports_source_line_without_string_or_comment_noise(self):
        source = '// CGEventPost(event)\nlet text = "ignored"\n`CGEventPost`(tap, event)'
        finding, = guard.scan_source(source, "Example.swift")
        self.assertEqual((finding.path, finding.line, finding.api), ("Example.swift", 3, "CGEventPost"))

    def test_cli_fails_on_prohibited_calls_and_empty_or_missing_source_tree(self):
        script = str(Path(guard.__file__))
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            for directory in [root / "missing", root]:
                result = subprocess.run([sys.executable, script, str(directory)], capture_output=True, text=True)
                self.assertEqual(result.returncode, 1)
            (root / "Example.swift").write_text("CGEventPost(tap, event)")
            result = subprocess.run([sys.executable, script, str(root)], capture_output=True, text=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn("Example.swift:1", result.stderr)

    def test_app_sources_do_not_call_known_prohibited_apis(self):
        root = Path(__file__).resolve().parents[1] / "NightConductor/Sources"
        findings = guard.scan_directory(root)
        self.assertEqual(findings, [], "\n".join(map(str, findings)))


if __name__ == "__main__":
    unittest.main()
