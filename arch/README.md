# REED Architecture Verifier (`arch/`)

Compiler-backed architectural grammar verifier and visualizer for REED and the 4L module ecosystem.

Parses all Swift sources with `xcrun swiftc -swift-version 6 -parse-as-library -dump-parse` and Python server sources with `ast`, checking structural and grammatical invariants rather than arbitrary line-count ceilings:

- `graph_cycles` — zero mutual dependencies between modules or app areas.
- `layer_direction` — dependencies point strictly downward (`Layer 4 -> 3 -> 2 -> 1 -> 0`) with zero sideways feature coupling.
- `engine_purity` — reusable 4L engine modules never reference REED domain types.
- `boundary_isolation` — raw OS/IO APIs (`lstat`, `NSMetadataQuery`, `URLSession`, `SecItem*`, `WKWebView`, `CGImageSource*`, `BGTaskScheduler`) live strictly inside declared adapter files.
- `level_separation` — orchestrators do not mix multiple raw OS channels, views do not call raw IO, and pure leaves (`Reducer`, `Selector`) remain side-effect free.
- `unified_primitives` — replaces ad-hoc generation counters with `CorePrimitives` effectors, bans `isLoading` booleans, and bans redundant `Reusable*` prefixes.
- `swiftui_hot_path` — prevents SwiftUI scroll re-evaluation traps (`AnyView`, `GeometryReader` in scroll rows, `ForEach(.enumerated())`, stored closure properties on scroll-item views, `AsyncImage`).

## Usage

```sh
python3 arch/test_arch.py
python3 arch/check.py
python3 arch/check.py --html --json
```

Generated HTML maps and JSON audits are written outside the repository to `~/Library/Application Support/REED/arch/` so Xcode never triggers spurious rebuilds.
