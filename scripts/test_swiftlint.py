import json
from pathlib import Path
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]


class SwiftLintTests(unittest.TestCase):
    def test_foreach_index_iteration(self):
        rejected = [
            "items.indices",
            "nested[0].indices",
            "rows().indices",
            'model.rows(for: "active").indices',
            'rows(for: item.name(with: "active")).indices',
            'groups["active"]!.indices',
            r'rows(for: "a\"b").indices',
            "Array(items).indices",
            "items.filter { $0.isVisible }.indices",
            "items /* ) */ .indices",
            "items // )\n    .indices",
            "start..<end",
            "0...last",
            'rows(for: "active").startIndex..<end',
            "0..<items.indices.count",
            "Array(items.indices)",
            "Array(first..<last)",
            "Array((0..<count).reversed())",
            "[Int](model.choices.indices)",
            "Array<Int>(0..<count)",
            "Range(0...3)",
            "Range<Int>(0...3)",
            "ClosedRange(0..<4)",
            "ClosedRange<Int>(0..<4)",
            "((items.indices))",
            r"0..<items.map(\.count).count",
            "\n  items\n    .indices",
            "\n  Array(\n    first..<last\n  )",
        ]
        accepted = [
            "items",
            "[Int](items)",
            "Array(items.enumerated())",
            "Array(zip(items.indices, items))",
            "Array(zip(slice.indices, slice))",
            'Array("a...b")',
            'rows(for: "x)...")',
            "items /* .indices */",
            "items // 0..<count\n    .map(makeRow)",
            "(0..<count).map { items[$0] }",
            "(0..<items.filter { $0.isVisible }.count).map(makeRow)",
            "(0..<items.indices.count).map(makeRow)",
            '(0..<rows(for: item.name(with: "active")).count).map(makeRow)',
            "items.indices.map { items[$0] }",
            "items.indices /* .indices */ .map(makeRow)",
            "Array(0..<count).map { items[$0] }",
            "Array<Int>(0..<count).map(makeRow)",
            "Array(1...count).compactMap { lookup($0) }",
            "items.indices.flatMap { rows[$0] }",
            "items[0..<count]",
            "[Int](items[first..<last])",
            "Array(items[first...last])",
            "items.map { (0..<$0).count }",
        ]
        lines = []
        expected = []
        for values in rejected + accepted:
            if values in rejected:
                expected.append((len(lines) + 1, "Error"))
            lines.extend(f'ForEach({values}, id: \\.self) {{ _ in Text("row") }}'.splitlines())
        lines.extend([
            "// ForEach(items.indices)",
            "/// ForEach(items.indices)",
            "/* ForEach(0...last) */",
            'let example = "ForEach(0..<count)"',
        ])
        for path in ("Sources/List.swift", "ios/List.swift"):
            with self.subTest(path=path):
                self.assertEqual(self.violations("foreach_index_iteration", lines, path), expected)

    def test_no_nslog(self):
        rejected = [
            'NSLog("message")',
            'NSLogv(format, arguments)',
            '(NSLog)("message")',
            '(NSLogv)(format, arguments)',
            'let write = Foundation.NSLogv',
            'let log = NSLog',
            'NSLog\n    ("message")',
        ]
        lines = rejected + [
            '// NSLog("message")',
            '/* NSLogv(format, arguments) */',
            'let text = "NSLog(message)"',
            'let name = "Foundation.NSLogv"',
            'MyNSLog("message")',
            'let level = NSLogLevel.info',
        ]
        for path in ("Sources/App.swift", "Packages/Library/Sources/Library.swift"):
            with self.subTest(path=path):
                self.assertEqual(
                    self.violations("no_nslog", lines, path),
                    [(line, "Error") for line in range(1, len(rejected) + 1)],
                )

    def violations(self, rule, lines, path):
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / path
            source.parent.mkdir(parents=True)
            source.write_text("\n".join(lines) + "\n", encoding="utf-8")
            result = subprocess.run(
                ["mise", "exec", "--", "swiftlint", "lint", "--quiet", "--no-cache",
                 "--config", ".swiftlint.yml", "--reporter", "json", str(source)],
                cwd=ROOT, capture_output=True, text=True, timeout=30,
            )
        self.assertIn(result.returncode, (0, 2), result.stderr)
        return sorted(
            (v["line"], v["severity"]) for v in json.loads(result.stdout)
            if v["rule_id"] == rule
        )
