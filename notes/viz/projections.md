# REED architecture in Projections

Run from the repository root with Projections 0.7.0. Review the three Python extractors under .github/projections before granting trust. The viewer listens on loopback. Keep the first terminal open and run the other commands in a second terminal.

```sh
projections view --trust --choice now -p reed-server --open
```

```sh
projections view show --trust --choice now -p reed-api --viewer api --open
projections view show --trust --choice now -p reed-swift --viewer swift --open
snapshot="$(mktemp -d)/design.json"
projections compare --trust -p reed-swift --definition-revision working-tree 91c6bcb..e2d1e06 --json > "$snapshot" &&
  projections view show --viewer design --document "$snapshot" --mode diff --open
projections check --trust
```

The server graph groups direct absolute imports in top-level Python modules, adapters and net. The API graph pairs literal authorizedRequest paths and FastAPI decorators by method and normalized path. It does not check payloads or run requests.

The Swift graph groups App/REED by folder and includes REEDCore and REEDDesignSystem. Select an edge for the matching type names. The scanner uses unique declaration names and lexical references. Aliases, qualified names, conditional compilation and matching identifiers can produce missing or extra edges. The graph does not establish runtime call order.
