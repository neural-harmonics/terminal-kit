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

Run on a Mac with full Xcode and Metal installed.

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
swift test
python3 -B Tests/headless.py
```

The headless test uses a temporary home and checks two controllers, detached output, reattachment and process exit. Pass the installed TerminalDaemon path as the first argument to exercise a host build.

## License

Terminal Kit is licensed under the [Apache License, Version 2.0](LICENSE) (`Apache-2.0`). SwiftTerm and other third-party dependencies retain their own licenses.
