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
            "start..<end",
            "0...last",
            "Array(items.indices)",
            "Array(first..<last)",
            "Array((0..<count).reversed())",
            "Range(0..<count)",
            "ClosedRange(1...count)",
            "((items.indices))",
            r"0..<items.map(\.count).count",
            "\n  items\n    .indices",
            "\n  Array(\n    first..<last\n  )",
        ]
        accepted = [
            "items",
            "Array(items.enumerated())",
            "(0..<count).map { items[$0] }",
            "items.indices.map { items[$0] }",
            "Array(0..<count).map { items[$0] }",
            "Array(1...count).compactMap { lookup($0) }",
            "items.indices.flatMap { rows[$0] }",
            "items[0..<count]",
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
        with tempfile.TemporaryDirectory() as directory:
            source = Path(directory) / "Sources" / "List.swift"
            source.parent.mkdir()
            source.write_text("\n".join(lines) + "\n", encoding="utf-8")
            result = subprocess.run(
                ["mise", "exec", "--", "swiftlint", "lint", "--quiet", "--no-cache",
                 "--config", ".swiftlint.yml", "--reporter", "json", str(source)],
                cwd=ROOT, capture_output=True, text=True, timeout=30,
            )
        self.assertIn(result.returncode, (0, 2), result.stderr)
        actual = [
            (v["line"], v["severity"]) for v in json.loads(result.stdout)
            if v["rule_id"] == "foreach_index_iteration"
        ]
        self.assertEqual(sorted(actual), expected)
