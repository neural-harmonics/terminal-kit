# Terminal Kit

Terminal Kit provides persistent local and SSH shells for macOS 14 and later. Keep [AgentProviders](../agent-providers) beside this checkout. The emulator is upstream SwiftTerm 1.21.0. Caronte uses the direct OpenSSH transport. Virgy supports persistent remote workers.

| Product | Responsibility |
| --- | --- |
| TerminalCore | Wire values, stream cursor, control generations, readiness, operations and pane layouts |
| TerminalRuntime | Authenticated local clients, session records, direct SSH and the remote terminal client |
| TerminalUI | Palette and font profiles, resizable split views and read-only previews |
| TerminalWorkspace | Shell surfaces, keyboard handling, search, pane state, Terminal Agent and approval UI |
| TerminalKit | All layers plus provider APIs |

Include `../terminal-kit/helpers.yml` with relative paths in XcodeGen, depend on the TerminalKit product and both tool targets, then run `sh ../terminal-kit/embed.sh` in the app post-build phase. This stages the terminal daemon, terminal-only MCP server and shell hooks. Hosts that support a persistent SSH worker supply their own worker, installer and packaging. No provider is required to use the terminal.

For a direct-only build like Caronte, use `sh ../terminal-kit/embed.sh --local-only` and compile the daemon with `-DCARONTE_DIRECT_SSH_ONLY`. This removes stale remote payloads from incremental builds and rejects worker-backed requests. Set `directSSH` on the configuration and leave `remoteHost` nil. The local daemon runs the system SSH client. Only a live connection can be reattached.

Supply a `ShellConfiguration` with a private record directory. Retain one `PaneRuntime` per pane ID when changing the split tree. Attach a `ShellSurface` before connecting to receive initial replay. For a background local start, call `ShellSurface.prepareView()` with the retained runtime before connecting with `freshOnly: true`. The first mount reuses the emulator and its history. Disconnect on final disposal of the client. Only an explicit user action should stop or restart a shell. Never retry unconfirmed agent input.

## Terminal Agent

Wrap the existing shell and its overlays in `TerminalAgentDock`. Bind `saved` to the pane’s optional `TerminalPaneState.agentLayout` and pass the supplied placement binding into `TerminalAgentBar`. Render `TerminalAgentBadge(link:)` in the pane toolbar even when the conversation is hidden. The dock keeps the shell mounted while resizing. Each pane remembers its preferred side, width and bottom height. A pane narrower than 660 points temporarily uses the bottom.

Manual input goes through `ShellConnection.send(source:data:)`. The connection discards input during a running request, including approval and limit waits. `takeControl()` stops the request and focuses its shell. Typing while paused ends the paused request and sends the input. Approved agent writes continue to use the separate cursor and lease checks in `sendAgent`. Do not store the lock in a saved layout.

## Inline command history

Apply `.inlineCommandHistory(link:style:enabled:cacheLargeResults:focus:)` to the shell surface, before the Find overlay. Pass the pane’s resolved style and a closure that focuses the live shell. For background panes call `link.configureCommandHistory(enabled:scrollback:cacheLargeResults:)` before connecting and when preferences change. The feature is opt-in. Hosts keep their own preferences.

The connection owns the history. A result opens on completion. The current header stays at the top until the next header pushes it away. A block folds when it passes entirely above the viewport, including after manual reopening. Scrolling back to earlier output preserves the disclosure state of newer blocks below the viewport. The scroll range and origin adjust together while the shell keeps its real terminal dimensions.

Live retention follows the line budget independently of the 24 results used for daemon replay. The optional temporary cache holds encrypted result text and styling in unlinked files with an in-memory key. It is discarded on eviction or disconnect. No saved shell configuration or wire format changes are needed.

## Verification

Run on a Mac with full Xcode and Metal installed.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
python3 -B Tests/headless.py
```

The headless test uses a temporary home and checks two controllers, detached output, reattachment and process exit. Pass the installed TerminalDaemon path as the first argument to exercise a host build.

## License

Terminal Kit is licensed under the [Apache License, Version 2.0](LICENSE) (`Apache-2.0`). SwiftTerm and other third-party dependencies retain their own licenses.
