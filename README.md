# pr-screenshots

An agent skill that adds before/after UI screenshots to an open pull request. It shoots real browser screens, uploads them to a secret gist, and writes a `## Screenshots` section into the PR description. It asks before writing anything to GitHub. Works in [Claude Code](https://claude.com/claude-code), Codex and other agents that read `SKILL.md`.

## Install

Claude Code:

```bash
git clone https://github.com/Chinmaykd21/pr-screenshots.git ~/.claude/skills/pr-screenshots
```

Codex and other agents (link the same copy):

```bash
mkdir -p ~/.agents/skills
ln -s ~/.claude/skills/pr-screenshots ~/.agents/skills/pr-screenshots
```

For one project only, clone into that project's `.claude/skills/pr-screenshots`. Update with `git -C ~/.claude/skills/pr-screenshots pull`.

## Requirements

`bash`, `git`, `curl`, `gh` (signed in with the `gist` scope), Node.js, and Chrome/Chromium/Edge/Brave. If something is missing, the PR says the screenshots were not captured and why.

## Usage

> Add screenshots to PR #123: the home page header.

Or run `/pr-screenshots`. See `SKILL.md` for how it works.

## Sandboxed agents

Some agent sandboxes (Codex's, for example) cannot start a browser. The skill detects this and stops before trying. Then, once, in your own terminal (outside the sandbox):

```bash
bash ~/.claude/skills/pr-screenshots/scripts/browser.sh start
```

It prints a `BROWSER_URL`; the agent passes it as `--browser-url`. Run `browser.sh stop` when done (it also stops itself after 8 hours).

What it exposes: a headless browser with an empty, throwaway profile (no sign-ins, cookies or history), reachable only from this machine (127.0.0.1). Web pages cannot drive it, and the skill only connects to a local browser. Any program on this machine can drive it while it runs, so don't leave it running on a shared computer.

Inside a sandbox, use a build + run start command (for example `nuxt build` then `node .output/server/index.mjs`), not a dev server: dev servers that watch files fail there.

## Privacy

Secret gists are unlisted, but **anyone with the link can view them**. Don't capture pages that show private data.
