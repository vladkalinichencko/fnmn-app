# REED Architecture Verifier (`arch/`)

Compiler-backed architectural verifier for REED and the 4L module ecosystem.

Parses all Swift sources with `xcrun swiftc -swift-version 6 -parse-as-library -dump-parse` and Python server sources with `ast`, enforcing six orthogonal axioms across every file in CI and local guards:

1. **`topology` (One place).** Acyclic, strictly downward layers (`4 -> 3 -> 2 -> 1 -> 0`) across Swift and Python, zero sideways feature coupling, and zero REED domain types inside reusable Layer 0–1 engines.
2. **`role_boundary` (One role per file, one adapter per OS channel).** Every top-level Swift type has an explicit architectural role (0 `Unclassified`), every file owns one role, and all 12 OS channels (`posix_fs`, `file_manager`, `file_coordination`, `network`, `keychain`, `defaults`, `dispatch_queue`, `notification_center`, `webview`, `audio_video`, `background_task`, `image_io`) are strictly confined to declared adapters. Unbounded `URLSession.shared`, production `print()`, impure reducers, and blind Python `except Exception` are forbidden.
3. **`node_contract` (Uniform node interface).** SwiftUI Views stay passive (`0` imperative `Task { }` blocks inside `View`/`ViewModifier`/`Scene`), and every multi-method `@Observable` coordinator exposes a unified `send`/`apply` entry point.
4. **`state_primitives` (One state & timing vocabulary).** Waiting states are explicit phase enums (no `isLoading` booleans), concurrency races and cancellations reuse `CorePrimitives` (`EpochFence`, `LatestTask`) instead of ad-hoc `+= 1` counters, manual `task?.cancel(); task = Task`, or legacy `Timer`; force `try!`/`as!` and `Reusable*` prefixes are forbidden.
5. **`render_value` (Predictable frame cost & typed inputs).** Scroll-item views remain value-comparable without stored closures, `AnyView`, `ForEach(.enumerated())`, `GeometryReader`, or `AsyncImage`; Views never run `.sorted`/`Dictionary(grouping:` inline; `@AppStorage` always uses typed static storage keys.
6. **`function_grammar` (Flat orchestrators & pure leaves).** No Swift function or method exceeds brace nesting depth 5 (excluding string literals and comments).

## Usage

Runs automatically inside `python3 scripts/guards.py` and GitHub Actions `fast-checks`, or standalone:

```sh
python3 arch/test_arch.py
python3 arch/check.py
python3 arch/check.py --html --json
```

Generated HTML maps and JSON audits are written outside the repository to `~/Library/Application Support/REED/arch/` so Xcode never triggers spurious rebuilds.
