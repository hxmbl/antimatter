# Where everything lives

| Area | First stop | Design notes |
| --- | --- | --- |
| Spark, Markdown and dot-commands | [`antimatter/Parser`](../antimatter/Parser), especially `IntentExecution.swift` for preview, commit and completion | [Why evaluation and edits are separate](architecture.md#the-pipeline); [Spark](spark.md), [variables](variables.md) and [commands](commands.md) |
| Window and editor | [`antimatter/App`](../antimatter/App), [`antimatter/UI`](../antimatter/UI) | `PaneTextView.swift` is the AppKit editor; verify caret, selection and scrolling in a running build as well as in editor tests. |
| Notes, persistence and sync | [`antimatter/Storage`](../antimatter/Storage), [`antimatter/Services`](../antimatter/Services) | Keep migrations and JSON round-trips covered with fixtures, not real notes. See [`antimatterTests`](../antimatterTests) for storage and sync suites. |
| Raycast | [`raycast-extension`](../raycast-extension), [`DeepLinkRouter.swift`](../antimatter/App/DeepLinkRouter.swift) | The extension has its own npm lockfile. Check both ends when changing a link. |

## Verification

Use the shared `antimatter` scheme in Xcode on macOS:

```sh
xcodebuild -project antimatter.xcodeproj -scheme antimatter build
tools/run-tests.sh
tools/run-swiftlint.sh  # optional, needs SwiftLint
```

[CI](../.github/workflows/test.yml) runs Swift Testing with ad-hoc signing on Intel and Apple Silicon. For a Raycast-only change run `npm ci`, `npm run lint` and `npm run build` from `raycast-extension/`. Report when Xcode or the macOS UI couldn't be verified.
