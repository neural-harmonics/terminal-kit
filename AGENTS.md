# Terminal Kit

Begin owner-facing explanations with a brief summary and an ASCII diagram. Include a visual mockup for interface work.

## Package boundaries

Keep `../agent-providers` as a sibling package and preserve the pinned SwiftTerm version unless an upgrade is requested. Keep session and transport behavior in Terminal Kit. Preserve one runtime per pane across layout changes. Only stop or restart a user's shell on explicit request. Never retry unconfirmed agent input.

Caronte uses direct OpenSSH and `embed.sh --local-only`. Virgy builds its private Go worker from its own Helper directory. Keep worker sources, vendor files and installation logic out of Terminal Kit. Coordinate changes to the shared shell hooks with the version embedded by Virgy. Check both paths when changing the daemon, tools, helper protocol or packaging. Changes to `helpers.yml` require reviewing both host projects and regenerating them with XcodeGen in their own checkouts.

## Verification

Use full Xcode with Metal. Virgy also needs Go. Run `swift test` here and `python3 -B Tests/headless.py` for daemon or session changes. See [the README](README.md) for checking a host's bundled daemon. Test affected hosts from `../nh-deployment` with `./nh test caronte` and `./nh test virgy`. Report which transports and hosts were exercised.

## Commits and pushes

Check Git status before and after work. Preserve the current branch and unrelated edits. Use Conventional Commits and keep commits local unless a push is explicitly authorized. Read each affected sibling's `AGENTS.md` before editing it. For coordinated commits and pushes, read `../nh-deployment/AGENTS.md` and `../nh-deployment/.agents/skills/nh-project-git/SKILL.md`. Verify required Agent Providers changes remotely first. Push Terminal Kit and verify its full remote SHA before advancing NH-UI or either app.
