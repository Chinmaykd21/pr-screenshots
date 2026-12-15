---
name: pr-screenshots
description: Adds before/after UI screenshots to an open pull request's description.
disable-model-invocation: true
---

# PR screenshots

Use this personal-first workflow to add real before/after browser screens to an open PR. The caller supplies the PR, pages, and changed areas; project-specific launch, authentication, monorepo, and preview details are adapters supplied for this run.

## Core / Adapter / Evidence

- **Core**: define shots, capture before and after, inspect every image, confirm once before GitHub writes, upload, replace the PR's screenshots section, and report the result.
- **Adapter**: URLs, the start command, app directory, auth setup, monorepo selection, viewport choice, and a browser handoff belong to the project or environment. Keep them at the edges; do not add them to the core workflow unless repeated evidence makes them common.
- **Evidence**: treat the shot spec, each inspected image, capture output, upload round, and final section text as the record. Do not claim a screenshot or PR update succeeded without the corresponding evidence.

## Safety and invariants

- Each image is one complete browser screen as a visitor sees it, including the site's navigation and surrounding page. Do not crop, annotate, frame, or caption the image; put labels in the PR text. Before and after are separate images.
- Images stay out of the repository. `upload.sh` stores them in one **secret gist per PR**. A secret gist is link-visible, not private: anyone with the link can view it without signing in, including for a private repository. Never capture private or personal data.
- Ask once before any GitHub write. Show every image, the exact section text, and every `FAILED` or `Not captured` line that would be written. State that the gist is viewable by anyone with the link, especially for a private repo, and get one yes for both upload and PR edit. Skip only when the person's own message says `no confirm`; still stop if an image may contain private data. If a safety check blocks the upload after confirmation, show the exact commands and let the person run them.
- **Confirm start mode before execution.** Before `shoot.sh --start` can install, build, or run PR code, show the exact repository, commit, start command, and port; explain that the command executes PR code locally; then wait for confirmation. This confirmation is separate from GitHub-write approval and cannot be skipped by `no confirm`.
- Start mode executes the PR's install and start commands as the person. `run.sh` removes many secrets, registry logins, and SSH/GPG agent sockets, but the code can still read the person's files and credentials such as `~/.npmrc`, `~/.netrc`, and the `gh` login. Ask before start mode for a fork or another author's PR; links mode does not run PR code.
- Screenshots belong in the PR description, never a comment. Each round replaces the screenshots section. Use the round number printed by `upload.sh`; never count it yourself.
- Run one capture at a time on a machine, and stop only the `shoot.sh` process (which cleans up the app and browser it started). Never kill an unrelated process.

Scripts live in `scripts/` beside this file. Set `SKILL_DIR` to this folder and read each script's header for its flags and output. The workflow needs `bash`, `git`, `curl`, authenticated `gh` with gist scope, Bun, Node, a Chrome-family browser, network access, and a free local port. Start-mode installs use Bun and reject packages published within the last 7 days. Missing prerequisites produce a `FAILED` result; report that result rather than silently improvising.

The workflow works in agents that can run shell commands, including Claude Code and Codex. Environment filtering in start mode is defense-in-depth, not sandboxing or isolation from the host. In a sandboxed agent, ask for the required network and browser access before starting. Run one capture at a time and never kill processes this run did not start.

Scripts live in `scripts/` beside this file. Set `SKILL_DIR` to this folder and read each script's header for its flags and output. The workflow needs `bash`, `git`, `curl`, authenticated `gh` with gist scope, Node, a Chrome-family browser, network access, a free local port, and (in start mode) the project's package manager. Missing prerequisites produce a `FAILED` result; report that result rather than silently improvising.

## Inputs and adapters

Collect:

- PR number and repository, if it is not the current repository.
- Each page path and changed area. Use a selector when known; otherwise read the project and turn the caller's words into a selector.
- A desktop viewport equal to the full screen the browser will use. On macOS, use `osascript -e 'tell application "Finder" to get bounds of window of desktop'`; with `browser.sh`, use its `SCREEN` line. Ask if neither is available. Add a phone viewport only when the changed CSS/layout affects phone behavior.
- Optional before/after URLs, labels, a start command, an app directory, and a port.

The core supports browser-based projects reachable by `http://` or `https://` URLs, or by a start command that honors the exported `$PORT`. Supply framework, monorepo, build, authentication, and preview behavior as run-specific adapter details. Do not encode a framework's conventions into this skill.

## Workflow

### 1. Define the shots

Create scratch space outside the repository and write only `spec.json` there:

```bash
OUT=$(mktemp -d "${TMPDIR:-/tmp}/pr-shots.XXXXXX")
```

```json
{ "shots": [
  { "name": "heading-desktop", "label": "Page heading", "path": "/some/page",
    "area": ["header", "h1"], "viewport": [SCREEN_W, SCREEN_H], "waitForText": "New heading" }
] }
```

Use unique `name` values made of letters, digits, and dashes. `path` starts with one `/` and stays on the same site. `viewport` is required; use one shot per page and size, adding another only when a changed area needs a different scroll position. `area` selects scroll position, not a crop. Optional fields are `waitForText`, `hide` for an obstructing banner, `fullPage: true`, and `scale` (default `1`). Lazy images are loaded and failed ones are listed in the shot JSON. A 404/500, load timeout, or off-host redirect produces no image.

### 2. Capture before and after

Choose the adapter that already has the least uncertainty.

**Links mode** uses caller-supplied `http://` or `https://` URLs and does not run project code:

```bash
bash "$SKILL_DIR"/scripts/shoot.sh --out "$OUT" --before-url URL --after-url URL
```

Omit `--before-url` for an after-only shot. If the caller requests links but gives no after URL, find a preview for the PR's exact head commit (`gh pr view N --json headRefOid`, deployment/status APIs, PR comments, and `gh pr checks`), waiting up to ten minutes if it is building. If there is no preview for that commit, use start mode and say so.

**Start mode** compares the target branch with the PR checkout and runs the supplied project adapter:

```bash
git fetch
BASE=$(gh pr view N --json baseRefName -q .baseRefName)
bash "$SKILL_DIR"/scripts/shoot.sh \
  --out "$OUT" --repo "$PWD" --base "origin/$BASE" --head HEAD \
  --start 'PROJECT_COMMAND_USING_$PORT' --port PORT
```

For a page that needs an existing browser session, optionally pass `--storage-state FILE`. The file is read-only, must contain cookies only (no origins or local storage), and is applied to each fresh shot context; the workflow does not perform login logic or pass the file to install or start commands.

Without a PR, resolve the repository default branch with `gh repo view --json defaultBranchRef -q .defaultBranchRef.name`; never assume `main`. In a monorepo, make the supplied command enter or select the one app being captured. Use a free port from 1024-65535 and make the command honor `$PORT`; the run stops if the app listens elsewhere. Prefer a build plus preview command when a dev server cannot run in the environment. Use `--env-file` only when the app needs an intentional runtime secret; it does not provide secrets to install.

Start mode may take several minutes. Run it in the background when possible, inspect `$OUT/run.log`, and allow the default 600-second readiness timeout or pass a smaller `--timeout` when appropriate. Stop a background run by sending `SIGTERM` to `shoot.sh`; it stops only the app and browser it started. Read the tab-separated output documented in the `shoot.sh` header. `BEFORE-MISSING` with “not on the page before this change” is a valid after-only result; “could not be loaded” is a problem to fix. On `FAILED`, read the run, install, and server logs before deciding whether to reshoot or report failure.

### 3. Inspect every image

Open every produced PNG yourself. Confirm that it is a complete screen, the intended page and scroll position, the changed area is visible, before and after are comparable, and nothing is drawn over the page. Fix the spec or adapter and reshoot any bad image. Never ask the person to review an image that has not passed this check.

### 4. Confirm once

Prepare the final section text before asking. Show the images, the exact markdown, and all failure lines. Explain the secret-gist visibility and request one confirmation covering both the upload and PR edit, subject to the safety rule above.

### 5. Upload and replace the PR section

Upload only successful images:

```bash
bash "$SKILL_DIR"/scripts/upload.sh --repo O/R --pr N \
  "$OUT"/before-*.png "$OUT"/after-*.png
```

Use the printed round and pinned raw URLs. Read the current PR body and any PR template. If either names a screenshots heading, pass that exact heading (it must contain `Screenshot`); otherwise use `## Screenshots`. Inspect the current section with `set-section.sh --show` when useful. Other PR sections must remain untouched.

Write one before/after table per viewport, one row per page or changed area. Keep the clearest size open and put other sizes in collapsed `<details>` blocks, marking unchanged sizes. Use each real viewport width and the printed round. Keep the tool-owned markers exactly once around the generated section so later rounds replace only this block:

```markdown
## Screenshots

<!-- pr-screenshots:begin -->
<!-- pr-screenshots round N -->
### <width> wide

| Page | Before (base branch) | After (this PR) |
|---|---|---|
| Home | ![Before: Home, <width> wide](URL) | ![After: Home, <width> wide](URL) |

<details><summary><b><width> wide</b> (unchanged)</summary>

| Page | Before (base branch) | After (this PR) |
|---|---|---|
| Home | ![Before: Home, <width> wide](URL) | ![After: Home, <width> wide](URL) |

</details>
<!-- pr-screenshots:end -->
```

For after-only shots, use `Not on the page before` in the before cell, identify the page as `new on this page`, and start the alt text with `After only:`. Add a line for every failed shot, for example: `Not captured: page footer, <width> wide (the area was not found on the page).`

Replace the section with:

```bash
bash "$SKILL_DIR"/scripts/set-section.sh \
  --repo O/R --pr N --file "$OUT/section.md" [--heading "..."]
```

If nothing was captured, write `Screenshots not captured: <reason in plain words>.`, keep any earlier screenshots below it, show the `FAILED` line in the one confirmation, and still use `set-section.sh`.

### 6. Report and clean up

Report what was captured and what was not, the browser, the URLs or start adapter used, viewport sizes and their rationale, the round/gist evidence, and the PR link. Remove `OUT` after the report is complete.

## Browser handoff adapter

If the agent sandbox cannot launch a browser, `shoot.sh` stops before capture with a `FAILED` line. In Codex, `browser.sh` is a deliberate, real sandbox escape: run this once in the person's terminal outside the sandbox:

```bash
bash "$SKILL_DIR"/scripts/browser.sh start
```

Pass its `BROWSER_URL` to every `shoot.sh` call as `--browser-url URL`; `shoot.sh` accepts only `127.0.0.1`, `localhost`, or `[::1]`. Use its `SCREEN` value for the desktop viewport. This opens an empty-profile headless browser on localhost and prints a stop command; it also stops itself after one hour. Any user on a shared machine can drive a localhost browser, so disclose that risk and stop it when finished:

```bash
bash "$SKILL_DIR"/scripts/browser.sh stop
```

Use this handoff only as the environment adapter; do not launch a browser through an alternate capture path to bypass the sandbox.
