"""Self-tests proving all six orthogonal architectural axioms in arch/ catch planted violations."""

from __future__ import annotations

import json
from pathlib import Path
import sys
from tempfile import TemporaryDirectory
import unittest

ARCH_DIR = Path(__file__).resolve().parent
if str(ARCH_DIR) not in sys.path:
    sys.path.insert(0, str(ARCH_DIR))

from rules import run_audit
from swift_ast import FuncDecl, PropertyDecl, SwiftFileIR, TypeDecl, parse_swift_files


def _manifest() -> dict:
    return json.loads((ARCH_DIR / "manifest.json").read_text(encoding="utf-8"))


class ArchRulesTests(unittest.TestCase):
    def test_topology_catches_cycles_sideways_coupling_and_domain_leaks(self):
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
        f_sync = SwiftFileIR(
            path="Sources/FolderSync/Syncer.swift", module="FolderSync",
            types=[], type_refs={"LibrarySnapshot"},
        )
        res = run_audit([f_reader, f_video, f_sync], [], _manifest())
        topo_hits = [v for v in res.violations if v.rule == "topology"]
        self.assertGreaterEqual(len(topo_hits), 4)
        self.assertTrue(any(v.symbol == "LibrarySnapshot" for v in topo_hits))

    def test_role_boundary_catches_monoliths_impure_reducers_and_mixed_files(self):
        mono = TypeDecl(
            kind="actor", name="LibraryFile", file_path="Sources/REEDCore/LibraryFile.swift",
            module="REEDCore", line=1, end_line=2000, role="Flow",
            calls={"lstat", "NSMetadataQuery"},
        )
        bad_reduce = FuncDecl(name="sampleReduce(_:_:)", line=10, end_line=20, calls={"FileManager"})
        file_ir = SwiftFileIR(
            path="Sources/REEDCore/LibraryFile.swift", module="REEDCore",
            types=[mono], free_funcs=[bad_reduce], calls={"lstat", "NSMetadataQuery"},
        )
        res = run_audit([file_ir], [], _manifest())
        role_hits = [v for v in res.violations if v.rule == "role_boundary"]
        self.assertGreaterEqual(len(role_hits), 2)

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
            mixed_res = run_audit(parsed, [], _manifest())
            mixed_hits = [v for v in mixed_res.violations if v.rule == "role_boundary"]
            self.assertEqual(len(mixed_hits), 1)

    def test_state_primitives_catches_manual_epochs_is_loading_task_replace_and_reusable_prefix(self):
        bad_type = TypeDecl(
            kind="struct", name="ReusableCardGrid", file_path="App/REED/Library/Grid.swift",
            module="Library", line=1, end_line=20, role="View",
        )
        file_ir = SwiftFileIR(
            path="App/REED/Library/Grid.swift", module="Library",
            types=[bad_type],
            raw_lines=[
                "struct ReusableCardGrid: View {",
                "    var isLoading = false",
                "    requestID += 1",
                "    loadTask?.cancel()",
                "    loadTask = Task { }",
                "}",
            ],
        )
        res = run_audit([file_ir], [], _manifest())
        hits = [v for v in res.violations if v.rule == "state_primitives"]
        self.assertEqual(len(hits), 4)

    def test_render_value_catches_scroll_hot_paths_view_sorting_and_raw_storage(self):
        row = TypeDecl(
            kind="struct", name="ItemTile", file_path="App/REED/Library/ItemTile.swift",
            module="Library", line=1, end_line=10, inherits=["View"], role="View",
            properties=[
                PropertyDecl(name="onTap", line=5, type_text="let onTap: () -> Void", is_stored=True, is_closure=True)
            ],
        )
        file_ir = SwiftFileIR(
            path="App/REED/Library/ItemTile.swift", module="Library",
            types=[row],
            raw_lines=[
                "struct ItemTile: View {",
                "    @AppStorage(\"libraryLayout\") var layout = 0",
                "    let onTap: () -> Void",
                "    var body: some View {",
                "        let _ = [1, 2].sorted()",
                "        GeometryReader { _ in AnyView(EmptyView()) }",
                "    }",
                "}",
            ],
        )
        res = run_audit([file_ir], [], _manifest())
        hot_hits = [v for v in res.violations if v.rule == "render_value" and v.severity == "error"]
        self.assertEqual(len(hot_hits), 5)

    def test_node_contract_catches_view_task_and_coordinator_without_send(self):
        view_type = TypeDecl(
            kind="struct", name="BadView", file_path="App/REED/Library/BadView.swift",
            module="Library", line=1, end_line=6, inherits=["View"], role="View",
        )
        coord_type = TypeDecl(
            kind="class", name="AdHocCoordinator", file_path="App/REED/Store/AdHocCoordinator.swift",
            module="Store", line=1, end_line=20, attributes=["Observable"], role="Flow",
            methods=[FuncDecl(name=f"doThing{i}()", line=i + 2, end_line=i + 2) for i in range(6)],
        )
        f_view = SwiftFileIR(
            path="App/REED/Library/BadView.swift", module="Library",
            types=[view_type],
            raw_lines=[
                "struct BadView: View {",
                "    var body: some View {",
                "        Button(\"Go\") { Task { } }",
                "    }",
                "}",
            ],
        )
        f_coord = SwiftFileIR(
            path="App/REED/Store/AdHocCoordinator.swift", module="Store",
            types=[coord_type],
        )
        res = run_audit([f_view, f_coord], [], _manifest())
        node_hits = [v for v in res.violations if v.rule == "node_contract"]
        self.assertEqual(len(node_hits), 2)

    def test_function_grammar_catches_deep_nesting_and_ignores_string_braces(self):
        deep_fn = FuncDecl(name="deep()", line=1, end_line=8)
        template_fn = FuncDecl(name="template()", line=9, end_line=15)
        file_ir = SwiftFileIR(
            path="Sources/REEDCore/Deep.swift", module="REEDCore",
            free_funcs=[deep_fn, template_fn],
            raw_lines=[
                "func deep() {",
                "    if a {",
                "        if b {",
                "            if c {",
                "                if d {",
                "                    if e { }",
                "                }",
                "            }",
                "        }",
                "    }",
                "}",
                "func template() -> String {",
                '    return """',
                "    function f() { if (a) { if (b) { if (c) { if (d) { if (e) {} } } } } }",
                '    """',
                "}",
            ],
        )
        deep_fn.end_line = 11
        template_fn.line = 12
        template_fn.end_line = 16
        res = run_audit([file_ir], [], _manifest())
        grammar_hits = [v for v in res.violations if v.rule == "function_grammar"]
        self.assertEqual(len(grammar_hits), 1)
        self.assertEqual(grammar_hits[0].symbol, "deep()")

    def test_ironclad_channel_boundaries_catch_os_escapes_and_unclassified_types(self):
        unclassified = TypeDecl(
            kind="class", name="MysteryHelper", file_path="App/REED/Library/Mystery.swift",
            module="Library", line=1, end_line=10, role="Unclassified",
        )
        file_ir = SwiftFileIR(
            path="App/REED/Library/Mystery.swift", module="Library",
            types=[unclassified],
            calls={"UserDefaults", "FileManager", "DispatchQueue", "NotificationCenter"},
            raw_lines=[
                "final class MysteryHelper {",
                "    let s = URLSession.shared",
                "    let t = Timer.scheduledTimer(withTimeInterval: 1, repeats: false) { _ in }",
                "    let x = try! compute()",
                '    func log() { print("oops") }',
                "}",
            ],
        )
        res = run_audit([file_ir], [], _manifest())
        role_hits = [v for v in res.violations if v.rule == "role_boundary"]
        state_hits = [v for v in res.violations if v.rule == "state_primitives"]
        self.assertGreaterEqual(len(role_hits), 7)
        self.assertEqual(len(state_hits), 2)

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
                "}\n"
                "extension SampleScreen {\n"
                "    enum Action {\n"
                "        case tap\n"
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
            self.assertFalse(by_name["Action"].is_top_level)

    def test_feature_reducer_protocol_classifies_without_suffix_and_enforces_purity(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Reader" / "SampleFind.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "import Foundation\n"
                "enum SampleFind: FeatureReducer {\n"
                "    static func reduce(_ state: inout Int, action: Int) {\n"
                "        let _ = FileManager.default\n"
                "        state = action\n"
                "    }\n"
                "}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/Reader/SampleFind.swift"])
            by_name = {t.name: t for t in parsed[0].types}
            self.assertEqual(by_name["SampleFind"].role, "Pure")
            res = run_audit(parsed, [], _manifest())
            role_hits = [v for v in res.violations if v.rule == "role_boundary"]
            self.assertTrue(any("Pure SampleFind" in v.message for v in role_hits))

    def test_monolithic_capability_matrix_catches_view_async_static_var_nondeterminism_and_multi_channel(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Reader" / "BadMix.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "import SwiftUI\n"
                "struct BadScreen: View {\n"
                "    static var sharedCount = 0\n"
                "    var body: some View { EmptyView() }\n"
                "    func load() async {}\n"
                "}\n"
                "enum BadReducer: FeatureReducer {\n"
                "    static func reduce(_ state: inout Date, action: Int) {\n"
                "        state = Date.now\n"
                "    }\n"
                "}\n"
                "func freeWork() async {}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/Reader/BadMix.swift"])
            res = run_audit(parsed, [], _manifest())
            cap_hits = [v for v in res.violations if v.rule == "capability_matrix"]
            self.assertGreaterEqual(len(cap_hits), 4)
            self.assertTrue(any("static var" in v.message for v in cap_hits))
            self.assertTrue(any("async method" in v.message for v in cap_hits))
            self.assertTrue(any("Nondeterministic call" in v.message for v in cap_hits))
            self.assertTrue(any("Free async func" in v.message for v in cap_hits))

    def test_reachability_catches_dead_types_unreachable_from_entries(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            app_file = root / "App" / "REED" / "App" / "Entry.swift"
            dead_file = root / "Sources" / "REEDCore" / "DeadCache.swift"
            app_file.parent.mkdir(parents=True)
            dead_file.parent.mkdir(parents=True)
            app_file.write_text(
                "import SwiftUI\n"
                "@main\n"
                "struct MiniApp: App {\n"
                "    var body: some Scene { WindowGroup { EmptyView() } }\n"
                "}\n",
                encoding="utf-8",
            )
            dead_file.write_text(
                "public struct DeadCache {\n"
                "    public let value: Int\n"
                "}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/App/Entry.swift", "Sources/REEDCore/DeadCache.swift"])
            res = run_audit(parsed, [], _manifest())
            reach_hits = [v for v in res.violations if v.rule == "reachability"]
            self.assertEqual(len(reach_hits), 1)
            self.assertEqual(reach_hits[0].symbol, "DeadCache")

    def test_function_grammar_catches_mixed_abstraction_in_catch_block(self):
        fn = FuncDecl(name="poll()", line=1, end_line=15)
        file_ir = SwiftFileIR(
            path="App/REED/Server/Poller.swift",
            module="Server",
            free_funcs=[fn],
            raw_lines=[
                "func poll() async throws {",
                "    do {",
                "        try await fetch()",
                "    } catch {",
                "        let a = 1",
                "        let b = 2",
                "        let c = a + b",
                "        steps = c * 2",
                "        try await Task.sleep(for: .seconds(1))",
                "    }",
                "}",
            ],
        )
        fn.end_line = 11
        res = run_audit([file_ir], [], _manifest())
        hits = [v for v in res.violations if v.rule == "function_grammar"]
        self.assertEqual(len(hits), 1)
        self.assertIn("Error branch", hits[0].message)

    def test_diagram_hides_logistics_splits_catch_and_links_http_to_python(self):
        from diagram import build_diagram_model
        from diagram_ui import render_diagram_html

        with TemporaryDirectory() as folder:
            root = Path(folder)
            swift_path = root / "App" / "REED" / "Server" / "MiniClient.swift"
            swift_path.parent.mkdir(parents=True)
            swift_path.write_text(
                "import Foundation\n"
                "struct MiniClient {\n"
                "    func startJob(url: URL) async throws {\n"
                "        var req = authorizedRequest(path: \"jobs\", connection: conn)\n"
                "        req.httpMethod = \"POST\"\n"
                "    }\n"
                "    func run(url: URL) async {\n"
                "        let alias = url\n"
                "        do {\n"
                "            try await startJob(url: alias)\n"
                "            send(.done)\n"
                "        } catch {\n"
                "            send(.failed)\n"
                "        }\n"
                "    }\n"
                "}\n",
                encoding="utf-8",
            )
            py_path = root / "server" / "service.py"
            py_path.parent.mkdir(parents=True)
            py_path.write_text(
                "@app.post('/jobs')\n"
                "def start_job(req):\n"
                "    return submit(req.url)\n"
                "def submit(url):\n"
                "    return url\n",
                encoding="utf-8",
            )
            model = build_diagram_model(root, _manifest())
            start_flow = model["flows"]["MiniClient.startJob"]
            self.assertEqual(len(start_flow["nodes"]), 1)
            self.assertEqual(start_flow["nodes"][0]["label"], "POST /jobs")
            self.assertEqual(start_flow["nodes"][0]["target"], "py:service.start_job")

            run_flow = model["flows"]["MiniClient.run"]
            labels = [n["label"] for n in run_flow["nodes"]]
            self.assertNotIn("let alias = url", " ".join(labels))
            self.assertTrue(any(e["kind"] == "error" for e in run_flow["edges"]))

            html = render_diagram_html(model, local_elk=False)
            self.assertIn("MiniClient.startJob", html)

    def test_data_flow_catches_callback_bags_and_upward_mutating_closures(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Sync" / "PingPong.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "import Foundation\n"
                "struct SyncHost {\n"
                "    let save: () async -> Void\n"
                "    let merge: (Int) -> Void\n"
                "}\n"
                "final class SyncBag {\n"
                "    let first: () -> Void\n"
                "    let second: () -> Void\n"
                "    init(first: @escaping () -> Void, second: @escaping () -> Void) {\n"
                "        self.first = first\n"
                "        self.second = second\n"
                "    }\n"
                "}\n"
                "final class LowerSync {\n"
                "    func run(write: @escaping (LibrarySnapshot) async throws -> LibrarySnapshot) async throws {}\n"
                "}\n",
                encoding="utf-8",
            )
            parsed = parse_swift_files(root, ["App/REED/Sync/PingPong.swift"])
            res = run_audit(parsed, [], _manifest())
            flow_hits = [v for v in res.violations if v.rule == "data_flow"]
            self.assertEqual(len(flow_hits), 3)
            self.assertTrue(any("SyncHost" in v.message for v in flow_hits))
            self.assertTrue(any("SyncBag" in v.message for v in flow_hits))
            self.assertTrue(any("LowerSync.run" in v.symbol for v in flow_hits))

    def test_capability_adapter_may_pair_related_os_apis_without_micro_split(self):
        with TemporaryDirectory() as folder:
            root = Path(folder)
            src = root / "App" / "REED" / "Server" / "ServerClient.swift"
            src.parent.mkdir(parents=True)
            src.write_text(
                "import Foundation\n"
                "struct ServerClient {\n"
                "    func fetch() async throws -> URL {\n"
                "        let session = URLSession(configuration: .ephemeral)\n"
                "        let (tmp, _) = try await session.download(from: URL(string: \"https://example.com\")!)\n"
                "        let dst = FileManager.default.temporaryDirectory.appending(path: \"out.bin\")\n"
                "        try FileManager.default.moveItem(at: tmp, to: dst)\n"
                "        return dst\n"
                "    }\n"
                "}\n",
                encoding="utf-8",
            )
            manifest = _manifest()
            manifest["strict_adapter_targets"]["file_manager"].append("ServerClient.swift")
            parsed = parse_swift_files(root, ["App/REED/Server/ServerClient.swift"])
            res = run_audit(parsed, [], manifest)
            role_hits = [v for v in res.violations if v.rule == "role_boundary"]
            self.assertEqual(role_hits, [])


if __name__ == "__main__":
    unittest.main()
