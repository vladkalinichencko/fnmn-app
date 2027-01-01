# REED Architecture Verifier (`arch/`)

Compiler-backed architectural verifier for REED and the 4L module ecosystem.

Parses all Swift sources with `xcrun swiftc -swift-version 6 -parse-as-library -dump-parse` and Python server sources with `ast`, collapsing structural constraints into four orthogonal axioms designed so there is one obvious place and shape for every piece of code:

1. **`topology` (One place).** Acyclic, strictly downward layers (`4 -> 3 -> 2 -> 1 -> 0`) across Swift and Python, zero sideways feature coupling, and zero REED domain types inside reusable Layer 0–1 engines.
2. **`role_boundary` (One role per file, one adapter per channel).** Every file owns one role (pure logic, `@Observable` orchestrator, SwiftUI `View`, or OS/UIKit/WebKit/AVKit adapter). Raw system IO stays inside declared adapters, pure leaves never touch side effects, and the Python server never swallows errors with blind `except Exception`.
3. **`state_primitives` (One state model, one timing primitive).** Waiting states are explicit phase enums (no `isLoading` booleans), concurrency races reuse `CorePrimitives` effectors (no ad-hoc `+= 1` epoch counters), and primitives are named by what they do (no `Reusable*` prefixes).
4. **`render_value` (Predictable frame cost).** Scroll-item views remain value-comparable without stored closures, `AnyView`, `ForEach(.enumerated())`, `GeometryReader`, or `AsyncImage` bypassing the bitmap pipeline.

## Usage

```sh
python3 arch/test_arch.py
python3 arch/check.py
python3 arch/check.py --html --json
```

Generated HTML maps and JSON audits are written outside the repository to `~/Library/Application Support/REED/arch/` so Xcode never triggers spurious rebuilds.
