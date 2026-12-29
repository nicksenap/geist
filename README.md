# geist

Everything you and your agents touched, as one graph.

A macOS app that collects three things and joins them:

- **Your screen**, through the Accessibility API: which window is in front, its URL, and the visible text of every app that is not on the deny list. Secrets are masked, and everything goes into one SQLite file that never leaves the machine.
- **Your browser history** (Chrome, Brave, Edge, Arc): every page opened, including the weeks before geist was installed.
- **Your pi agent sessions** (`~/.pi/agent/sessions`): what you asked and what the agent wrote about.

All three are reduced to the same entities (pull requests, issues, repos, Slack threads and channels, docs, email conversations, people), so a PR an agent worked on and the Slack thread you read about it end up as the same nodes.

## Install

macOS 14+, Xcode (SwiftUI macros are not in the Command Line Tools), and `brew install swiftlint` for `make lint`.

```sh
make app      # ~/Applications/Geist.app
make run      # open it
```

Two prompts on first run: **Accessibility** (to read the screen; the sidebar shows "Needs Accessibility" until granted) and **data from other apps** (to read browser history).

macOS ties both grants to the app's signature. `make signing` creates a self-signed certificate in its own keychain once; `make app` then signs with it and the grants survive rebuilds. Without it the app is ad-hoc signed and macOS asks again after every build.

`make install` puts the `geist` CLI in `~/.local/bin`:

```sh
geist                  # the app
geist app --select github:acme/widget#12
geist ingest           # one refine pass without the app
geist status
geist render --days 7 --hide-finished --out week.png
geist render --timeline --days 3 --out days.png
```

## The graph

| Node | From |
|---|---|
| Agent session (square) | one pi session file; named `<folder> · <first line you typed>` |
| Pull request, issue | GitHub links and `owner/repo#12` references; title and state looked up with `gh` |
| Repo | links, the session's working directory, and the repo of every PR and issue |
| Slack thread, channel | permalinks (`…slack.com/archives/C…/p…`), and channels open in the browser |
| Doc, email, ticket, person | Notion and Google Docs links, Gmail conversations, Linear and Jira issues, Slack senders |

| Edge | Means |
|---|---|
| solid, session → entity | you or the agent wrote about it in that session (tool output does not count) |
| solid, entity ↔ entity | both were on screen in the same snapshot or the same stretch of activity |
| dashed | containment: PR → repo, thread → channel |

Browser-history visits add nodes and weight but no edge of their own: pages opened minutes apart are too loosely related to draw as connected.

Click a node for where it was seen; double-click to open it. **Revisit later** keeps a node whatever the time range, with a note, and lists it in the sidebar. **Hide** removes one; bring it back from *Hidden* in the sidebar. Drag to pan, scroll or pinch to zoom (⌘-scroll with a trackpad), drag a node to move it.

### Hand control

The hand button above the graph turns on the Mac's built-in camera (off at every launch). Pinch thumb and index finger and move to pan; pinch with both hands and pull them apart or together to zoom. Apple's Vision framework finds the hands on this Mac, no frame is saved, and the camera stops whenever Geist is not in front or the graph is not showing.

## The timeline

Agent sessions as bars, screen episodes as a strip, then one row per entity with a dot for each sighting, most recently seen first. Scroll sideways through time, pinch or ⌘-scroll to zoom. The sidebar's kinds, filters and search apply to both views.

## Data

`~/Library/Application Support/Geist/`: `geist.db` (SQLite), `config.json`, `geist.log`. `GEIST_HOME` points it elsewhere.

`config.json` holds the deny lists (apps, window-title words, URL hosts), an optional snapshot allowlist (empty = every app), retention (0 = keep forever), `piSessionsDir`, `browserHistory`, `githubLookup` and `appearance` (`system`, `light` or `dark`; also in the View menu and at the top of the sidebar). GitHub lookups try every account `gh` is logged in to.

## Development

```sh
make check    # swift-format, SwiftLint, tests
make format   # reformat and apply automatic fixes
make explore  # tests, with the models below searched one step deeper
make race     # tests under Thread Sanitizer
make fuzz     # random tests with 50 times the input; FUZZ=500 for longer
make full     # all of the above
```

Besides example tests there are three kinds that look for cases nobody thought of:

- **Property tests** (`PropertyTests.swift`, with [swift-property-based](https://github.com/x-sheep/swift-property-based)): random input, a rule that must always hold, and a shrunk example when it does not. A failure prints a `.fixedSeed` that reproduces it.
- **Model tests** (`ModelTests.swift`): every possible sequence of steps up to a fixed length, run against the real code and an in-memory database, reporting the shortest one that breaks a rule. They cover the hand gesture, when the camera may run, snapshot storage and pruning, and episode refinement.
- **Concurrency tests** (`ConcurrencyTests.swift`): two connections to one database, swapped at every SQL statement in turn, as when `geist ingest` runs beside the app; and a crash at every statement, after which the next run must repair everything.

The package builds in Swift 6 language mode, so most data races are compile errors. The exceptions are marked: `Store` and `HandTracker` are `@unchecked Sendable` and `Log.handle` is `nonisolated(unsafe)`, each confined to its own queue. `Store.transaction` is for writes that belong together.

`.swiftlint.yml` caps cyclomatic complexity at 10 (error at 15), function bodies at 50 lines, files at 450, lines at 140, and flags comments other than `// MARK:`. `.swift-format` owns layout.

## Layout

```
Sources/GeistCore/Capture   AX, focus events, snapshots, masking, the recorder
Sources/GeistCore/Memory    entity extraction, episodes, mentions
Sources/GeistCore           Sessions (pi), BrowserHistory, Enrich (GitHub), GraphBuilder, Timeline, Layout, Store
Sources/geist               the app: GraphView and TimelineView (AppKit canvases), SwiftUI sidebar and panels, CLI
```
