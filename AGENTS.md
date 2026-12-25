# Working on Antimatter

Spark evaluation is separate from editing the note. For dot-commands, previews and commits, start at `antimatter/Parser/IntentExecution.swift`. Keep evaluator changes deterministic; use the editor tests for changes to caret, selection or scrolling. The [map](docs/MAP.md) links the parser pipeline, note storage, and the separate Raycast extension.

## Verify

Use the shared `antimatter` Xcode scheme on macOS. For a small evaluator change, run the relevant Swift Testing suite under `antimatterTests` in Xcode's Test navigator (for example `VariableTests` in `antimatterTests/MathTests.swift` for variables); for editor or app behavior changes, run `tools/run-tests.sh` and exercise the affected flow in the app. [CI](.github/workflows/test.yml) runs the full suite on Intel and Apple Silicon. For a Raycast-only change, use `npm ci`, `npm run lint` and `npm run build` from `raycast-extension/`; test both ends if changing a deep link.

Be professionally curious: understand why the code is this way before changing it.
