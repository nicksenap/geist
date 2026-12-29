# geist

Everything you and your agents touched, as one graph.

A macOS app that watches two things and joins them:

- **Your screen**, through the Accessibility API: which window is in front, its URL, and the visible text of allowlisted apps. This is the capture layer of [grab](https://github.com/nicksenap/grab), lifted as is: masking, denylists, one SQLite file, nothing leaves the machine.
- **Your pi agent sessions** (`~/.pi/agent/sessions`): what you asked and what the agent wrote about.

Both are reduced to the same entities (pull requests, issues, repos, Slack threads and channels, docs, email conversations), so a PR an agent worked on and the Slack thread you read about it end up connected.

## Install

macOS 14+, Xcode (SwiftUI macros are not in the Command Line Tools).

```sh
make app      # ~/Applications/Geist.app
make run      # open it
```

Grant Accessibility once: menu bar icon → *Grant Accessibility to capture the screen…*. Until then the graph holds agent sessions only. macOS ties the grant to the signed bundle, so it may ask again after a rebuild.

`make install` puts the `geist` CLI in `~/.local/bin`:

```sh
geist                  # the app
geist app --select github:acme/widget#12
geist ingest           # one refine pass without the app
geist status
geist render --days 7 --hide-finished --out week.png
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

Click a node for where it was seen; double-click to open it. **Revisit later** keeps a node in the graph whatever the time range, with a note. **Hide** removes one; bring it back from *Hidden* in the top bar. Drag to pan, scroll or pinch to zoom (⌘-scroll with a trackpad), drag a node to move it.

## Data

`~/Library/Application Support/Geist/`: `geist.db` (SQLite), `config.json`, `geist.log`. `GEIST_HOME` points it elsewhere.

`config.json` holds the snapshot allowlist (bundle ids), the deny lists (apps, window-title words, URL hosts), retention, `piSessionsDir` and `githubLookup`. GitHub lookups try every account `gh` is logged in to.

## Layout

```
Sources/GeistCore/Capture   AX, focus events, snapshots, masking, the recorder   (from grab)
Sources/GeistCore/Memory    entity extraction, episodes, mentions                (from grab)
Sources/GeistCore           Sessions (pi), Enrich (GitHub), Graph, Layout, Store
Sources/geist               the app: GraphView (AppKit canvas), SwiftUI panels, CLI
```
