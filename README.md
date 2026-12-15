# pr-screenshots

A personal, user-invoked agent skill for adding real before/after UI screenshots to an open pull request. It uploads them to a secret gist and writes one tool-owned screenshots block into the PR description after confirmation. The shell workflow is portable across agents that can run `SKILL.md`; project-specific launch, auth, preview, and monorepo details are supplied for each run.

> **Privacy and storage:** Screenshots are uploaded to an unlisted GitHub Gist and linked from the PR. Unlisted does not mean private—anyone with the link can view them without signing in. Do not capture secrets, personal data, customer data, or private application content. Gists may outlive the PR unless deleted separately.

## Install

Claude Code:

```bash
git clone https://github.com/Chinmaykd21/pr-screenshots.git ~/.claude/skills/pr-screenshots
```

Codex and other agents, if you also use Claude Code (link the same copy):

```bash
mkdir -p ~/.agents/skills
ln -s ~/.claude/skills/pr-screenshots ~/.agents/skills/pr-screenshots
```

Codex only (no Claude Code):

```bash
git clone https://github.com/Chinmaykd21/pr-screenshots.git ~/.agents/skills/pr-screenshots
```

For one project only, clone into that project's `.claude/skills/pr-screenshots`. Update with `git -C <install folder> pull`.

## Uninstall

```bash
bash ~/.claude/skills/pr-screenshots/scripts/browser.sh stop   # only if you started it
rm -rf ~/.agents/skills/pr-screenshots      # the Codex link, or the Codex-only copy
rm -rf ~/.claude/skills/pr-screenshots      # the Claude Code copy
rm -rf ~/.cache/pr-screenshots              # cached playwright-core
```

Images already uploaded stay in your secret gists ("PR screenshots: ..."); delete them on GitHub if you no longer want them.

## Requirements

`bash`, `git`, `curl`, `gh` (signed in with the `gist` scope), Bun, Node.js, and Chrome/Chromium/Edge/Brave. If something is missing, the PR says the screenshots were not captured and why.

## Usage

> Add screenshots to PR #123: the home page header.

Or invoke it directly: `/pr-screenshots` in Claude Code, `$pr-screenshots` in Codex. See `SKILL.md` for how it works.

## What it runs

Links mode (you give before/after URLs) only opens those pages (http:// or https:// only).

Start mode checks out the PR, runs `bun install` and the supplied start command as you, and screenshots the local app. Dependency installs use Bun's frozen lockfile mode when available and reject packages published within the last 7 days. The command must honor `$PORT`; project-specific launch, auth, preview, and monorepo behavior stays outside the core workflow. It compares against the branch the PR targets.

Pass `--storage-state FILE` when a page needs an existing session. The read-only Playwright state must contain cookies only; it is applied to each fresh screenshot context, with no login logic, file copy, app-install/start access, or upload of the state file.

Secret environment variables are removed for those commands: tokens, keys and passwords (`GH_TOKEN`, `AWS_*`, anything with `TOKEN`, `SECRET`, `PASSWORD`, `API_KEY`, `CREDENTIAL`, ...), registry logins for npm, pnpm, yarn, bun and corepack (`NPM_TOKEN`, `npm_config__authToken`, `YARN_NPM_AUTH_TOKEN`, `BUN_AUTH_TOKEN`, ...), URLs with a password in them, and the SSH/GPG agent sockets (`SSH_AUTH_SOCK`, ...). The full list, and what is kept (`PATH`, `HOME`, `npm_config_registry`, ...), is in the `scripts/run.sh` header.

- `--env-file` is the one way to pass any of them on purpose; its values reach the app, not the install. A project that installs from a private registry therefore fails to install in start mode; use links mode for it.
- This is not a sandbox. The code runs as you and can read any file you can: `~/.npmrc`, `~/.yarnrc.yml`, `~/.bunfig.toml`, `~/.netrc`, `~/.docker/config.json`, your `gh` login, SSH keys, and so on. It could also find the SSH agent again on its own. So the agent asks before running a PR from a fork or another author.

## Sandboxed agents

Some agent sandboxes (Codex's, for example) cannot start a browser. The skill detects this and stops before trying. Then, once, in your own terminal (outside the sandbox):

```bash
bash ~/.claude/skills/pr-screenshots/scripts/browser.sh start
```

It prints a `BROWSER_URL` (a random free port; `--port N` picks one); the agent passes it as `--browser-url`. Run `browser.sh stop` when done (it also stops itself after 1 hour).

Run the agent itself with network on, including localhost: in Codex, `workspace-write` with `-c sandbox_workspace_write.network_access=true`. `codex sandbox -P :workspace` blocks all network (even 127.0.0.1), so the agent can't reach the browser or the app there.

What it exposes: a headless browser with an empty, throwaway profile (no sign-ins, cookies or history), reachable only from this machine (127.0.0.1). Web pages cannot drive it, and the skill only connects to a local browser.

**Shared machines:** 127.0.0.1 is not private to you. Any program run by any user on this machine can find the port and drive that browser while it runs. Don't use it on a shared computer, and stop it when done.

Inside a sandbox, use a build + run start command (for example `nuxt build` then `node .output/server/index.mjs`), not a dev server: dev servers that watch files fail there.

Start mode executes the PR locally. Confirm the exact repository, commit, command, and port before it runs. Environment filtering is defense-in-depth, not sandboxing; it does not isolate PR code from the host or its accessible files and credentials.

## Privacy

Secret gists are unlisted, not private: **anyone with the link can view them, without signing in**. This matters most for private repos: the link sits in the PR description, so anyone who sees the PR text (or is sent the link) can open the images, even without access to the repo. Don't capture pages that show private data. The agent asks before uploading, and shows any "not captured" message before it goes into the PR; it skips that ask only if your own message says "no confirm".
