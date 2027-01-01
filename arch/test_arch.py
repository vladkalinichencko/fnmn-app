"""Self-tests proving every architectural rule in arch/ catches real planted violations."""

from __future__ import annotations

import json
from pathlib import Path
import sys
import unittest

ARCH_DIR = Path(__file__).resolve().parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from rules import run_audit
from swift_ast import FuncDecl, PropertyDecl, SwiftFileIR, TypeDecl, parse_swift_files
from tempfile import TemporaryDirectory


def _manifest() -> dict:
    return json.loads((ARCH_DIR / "manifest.json").read_text(encoding="utf-8"))


class ArchRulesTests(unittest.TestCase):
    def test_catches_mutual_cycle_and_sideways_feature_coupling(self):
        reader_type = TypeDecl(
            kind="struct", name="PlateView", file_path="App/REED/Reader/BlockView.swift",
            module="Reader", line=1, end_line=10, role="View",
        )
        video_type = TypeDecl(
            kind="struct", name="VideoView", file_path="App/REED/Video/VideoView.swift",
            module="Video", line=1, end_line=10, role="View",
        )
        f_reader = SwiftFileIR(
            path="App/REED/Reader/BlockView.swift", module="Reader",
            types=[reader_type], type_refs={"VideoView"},
        )
        f_video = SwiftFileIR(
            path="App/REED/Video/VideoView.swift", module="Video",
            types=[video_type], type_refs={"PlateView"},
        )
        res = run_audit([f_reader, f_video], [], _manifest())
        rules_hit = {v.rule for v in res.violations}
        self.assertIn("graph_cycles", rules_hit)
        self.assertIn("layer_direction", rules_hit)

    def test_catches_reusable_engine_leaking_reed_domain(self):
        f_sync = SwiftFileIR(
            path="Sources/FolderSync/Syncer.swift", module="FolderSync",
            types=[], type_refs={"LibrarySnapshot"},
        )
        res = run_audit([f_sync], [], _manifest())
        self.assertTrue(any(v.rule == "engine_purity" and v.symbol == "LibrarySnapshot" for v in res.violations))

    def test_catches_mixed_role_monolith_and_impure_reducer(self):
        mono = TypeDecl(
            kind="actor", name="LibraryFile", file_path="Sources/REEDCore/LibraryFile.swift",
            module="REEDCore", line=1, end_line=2000, role="Orchestrator",
            calls={"lstat", "NSMetadataQuery"},
        )
        bad_reduce = FuncDecl(name="sampleReduce(_:_:)", line=10, end_line=20, calls={"FileManager"})
        file_ir = SwiftFileIR(
            path="Sources/REEDCore/LibraryFile.swift", module="REEDCore",
            types=[mono], free_funcs=[bad_reduce], calls={"lstat", "NSMetadataQuery"},
        )
        res = run_audit([file_ir], [], _manifest())
        level_hits = [v for v in res.violations if v.rule == "level_separation"]
        self.assertGreaterEqual(len(level_hits), 2)

    def test_catches_manual_epoch_counter_is_loading_and_reusable_prefix(self):
        bad_type = TypeDecl(
            kind="struct", name="ReusableCardGrid", file_path="App/REED/Library/Grid.swift",
            module="Library", line=1, end_line=20, role="View",
        )
        file_ir = SwiftFileIR(
            path="App/REED/Library/Grid.swift", module="Library",
            types=[bad_type],
            raw_lines=["struct ReusableCardGrid: View {", "    var isLoading = false", "    requestID += 1", "}"],
        )
        res = run_audit([file_ir], [], _manifest())
        u_hits = [v for v in res.violations if v.rule == "unified_primitives"]
        self.assertEqual(len(u_hits), 3)

    def test_catches_swiftui_scroll_hot_paths(self):
        row = TypeDecl(
            kind="struct", name="ItemTile", file_path="App/REED/Library/ItemTile.swift",
            module="Library", line=1, end_line=40, role="View",
            properties=[
                PropertyDecl(name="onTap", line=5, type_text="let onTap: () -> Void", is_stored=True, is_closure=True)
            ],
        )
        file_ir = SwiftFileIR(
            path="App/REED/Library/ItemTile.swift", module="Library",
            types=[row],
            raw_lines=[
                "struct ItemTile: View {",
                "    let onTap: () -> Void",
                "    var body: some View {",
                "        GeometryReader { _ in AnyView(EmptyView()) }",
                "    }",
                "}",
            ],
        )
        res = run_audit([file_ir], [], _manifest())
        hot_hits = [v for v in res.violations if v.rule == "swiftui_hot_path"]
        self.assertEqual(len(hot_hits), 3)

    def test_swift_parser_preserves_top_level_access_and_ignores_nested_shadowing(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Library" / "Sample.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "struct SampleScreen {\n"
                "    private var hidden = 0\n"
                "    enum State {\n"
                "        case idle\n"
                "    }\n"
                "}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/Library/Sample.swift"])
            self.assertEqual(len(parsed), 1)
            by_name = {t.name: t for t in parsed[0].types}
            self.assertEqual(by_name["SampleScreen"].access, "internal")
            self.assertTrue(by_name["SampleScreen"].is_top_level)
            self.assertFalse(by_name["State"].is_top_level)

    def test_file_role_cohesion_catches_view_mixed_with_coordinator_and_uikit_bridge(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Library" / "Mixed.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "import SwiftUI\n"
                "@Observable\n"
                "final class MixedCoordinator {}\n"
                "struct MixedScreen: View { var body: some View { EmptyView() } }\n"
                "final class MixedController: UIViewController {}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/Library/Mixed.swift"])
            res = run_audit(parsed, [], _manifest())
            cohesion_hits = [v for v in res.violations if v.rule == "file_role_cohesion"]
            self.assertEqual(len(cohesion_hits), 2)


if __name__ == "__main__":
    unittest.main()
