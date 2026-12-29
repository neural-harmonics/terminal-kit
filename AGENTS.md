# Terminal Kit

Begin owner-facing explanations with a brief summary and an ASCII diagram. Include a visual mockup for interface work.

## Package boundaries

Keep `../agent-providers` as a sibling package and preserve the pinned SwiftTerm version unless an upgrade is requested. Keep session and transport behavior in Terminal Kit. Preserve one runtime per pane across layout changes. Only stop or restart a user's shell on explicit request. Never retry unconfirmed agent input.

Caronte uses direct OpenSSH and `embed.sh --local-only`. Virgy builds its private Go worker from its own Helper directory. Keep worker sources, vendor files and installation logic out of Terminal Kit. Coordinate changes to the shared shell hooks with the version embedded by Virgy. Check both paths when changing the daemon, tools, helper protocol or packaging. Changes to `helpers.yml` require reviewing both host projects and regenerating them with XcodeGen in their own checkouts.

## Verification

Use full Xcode with Metal. Virgy also needs Go. Run `swift test` here and `python3 -B Tests/headless.py` for daemon or session changes. See [the README](README.md) for checking a host's bundled daemon. Test affected hosts from `../nh-deployment` with `./nh test caronte` and `./nh test virgy`. Report which transports and hosts were exercised.

## Commits and pushes

Read `../nh-deployment/AGENTS.md` and `../nh-deployment/.agents/skills/nh-project-git/SKILL.md` for coordinated development. Check Git status before and after work.

## Required development workflow

1. Check status, branch, remotes and open PRs first. For every new task automatically create a short-lived branch from current `origin/main` before editing. Use `feature/`, `fix/`, `release/`, `refactor/`, `docs/`, `chore/` or `hotfix/` followed by a lowercase slug. Continue an existing branch only for the same task. Preserve unrelated changes and use a separate worktree when needed.
2. Never work, commit or push directly on `main`, including emergency fixes. Never bypass hooks, disable protection or force-push. Keep changes focused and use Conventional Commits. Run the repository checks and review changes for sensitive or unintended content.
3. Keep commits local until the owner requests a push. That request includes publishing the topic branch and opening or updating its PR into `main`. Describe the change, affected repositories, verification evidence, dependency changes and deployment impact. Watch the GitHub Actions checks and report failures or skipped tests.
4. Require the current PR build and tests to pass against up-to-date main, resolve conversations and clear conflicts. Missing, skipped, cancelled, stale or unavailable checks block merging. A push never approves a merge, deployment or release. Only squash merge through GitHub after the owner explicitly approves that PR and revision. Recheck after every change. Preserve branches with outstanding work.
5. Merge dependency PRs first, then update consumers with the actual merged commit IDs. Never pin an unmerged topic in an application PR. Use the hub's `./nh console` Development view or `./nh pr` commands when available. Read affected repositories' instructions before cross-repository work.

Required GitHub check: `NH terminal-kit build and test`. Run Swift package tests and build public Caronte with this candidate. Verify private Virgy separately in its dependency-update PR.
