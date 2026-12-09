---
name: pr-screenshots
description: Put before/after UI screenshots into an open pull request's description under "## Screenshots": each one browser screen exactly as a visitor sees it (menu bar included), before and after side by side in a table per screen size, with the labels as text in the PR (never inside the image), hosted in a secret gist. Use when a PR has UI changes and needs screenshots, when a PR template asks for screenshots, or when a later review round changed the UI and the screenshots need updating. The caller decides that the PR has UI changes and which page, area and screen sizes to capture.
---

# PR screenshots

Adds before/after screenshots to a pull request that is already open. Calling this skill means the PR has UI changes; do not second-guess that. The caller (a person, a PR template, another skill) says which page and area to capture.

Images never go in the repo or in any commit. They are built in a temp folder and uploaded to a **secret gist**, one per PR.

## What a screenshot is

- **The page as it renders, nothing added.** One PNG per side, straight from the browser: no frame, border, padding, background or caption drawn into it. Before and after are separate images.
- **One screen, as a visitor sees it.** Every image is exactly one browser screen at the shot's viewport, with the site's menu bar and everything around the page. Nothing is cropped out. It opens at the top of the page; if the `area` starts below the first screen, it scrolls there, keeping any header that stays on screen.
- **Labels are text.** "Before (main)", "After (this PR)", the page and the screen size go in the PR markdown around the images. Never inside an image.

The helper scripts are in the `scripts/` folder next to this file. Before running any command below, set `SKILL_DIR` to the folder that holds this file, wherever it is installed (for example `SKILL_DIR=/path/to/pr-screenshots`). Needs: `bash`, `git`, `curl`, `gh` (signed in, with the `gist` scope), and one way to run a browser: **either** Node.js plus an installed Chrome, Chromium, Edge or Brave (the default), **or** Docker. Start mode also needs the project's own package manager (bun, pnpm, yarn or npm) when it runs on this machine.

## Inputs

Required:
- **PR**: number (and repo, if not the current one).
- **What to capture**: one or more page paths, each with the area of the page that changed. The area may be a CSS selector or plain words ("the page heading"); turn plain words into a selector by reading the code.
- **Screen sizes**: the viewport sizes the change needs to be seen at. There is no fixed list; pick the sizes the change actually affects (read the CSS breakpoints it touches) and name them in the report.

Optional (use defaults when not given):
- **Before and after links**: base URLs for the old and new site. If the caller gives them, use them. If the caller asks for links mode without giving an "after" link, find the PR's preview link (step 2). Otherwise start the app yourself.
- **Labels**: short names for each side, such as `Before (live site)` and `After (preview)`. Default: the link's host name in links mode, `Before (base branch)` / `After (this PR)` in start mode. They are written in the PR text only.
- **Start command and port**: only when starting the app yourself. Default: work it out (see below) and name it in the report.

## Rounds

**The round number is the one `upload.sh` prints. Never count rounds yourself.** The gist keeps every upload, so the number only goes up, and it is the same number in the image file names, and the description marker (`<!-- pr-screenshots round N -->`). A run that uploads nothing (the failure note) has no round number.

## Steps

### 1. Write the spec

Make a temp folder: `OUT=$(mktemp -d /tmp/pr-shots.XXXXXX)`. Write `$OUT/spec.json`:

```json
{ "shots": [
  { "name": "heading-1440", "label": "Page heading",
    "path": "/some/page", "area": ["header", "h1"], "viewport": [1440, 900],
    "waitForText": "Optional text the after state must show" }
] }
```

- `viewport` is required on every shot: `[width, height]`. One shot per page per size.
- `area` is a selector or a list of selectors for the part that changed. It only decides where the screen is scrolled to; the image is always the whole screen.
- `name` must be unique and use only letters, digits and dashes.
- `fullPage: true` takes the whole page top to bottom instead of one screen (for a side-by-side with a full-page mockup); `area` is then ignored. `scale` sets the device pixel ratio (default 1; use 2 to match a 2x phone mockup).
- Every picture on the page, lazy ones included, is loaded before the shot. A picture that fails to load is listed as `brokenImages` in that shot's `.json` note.
- `waitForText` makes the after shot wait up to 60 seconds until that text is on the page. Use it in links mode so a stale preview cannot pass as the new version.
- `hide` (optional): selectors to remove from the shot, such as a cookie banner that covers the change. Only use it when something covers the area; otherwise show the page as a visitor sees it. Dev-server tools (Nuxt DevTools, Vue inspector, Next.js indicator, Astro toolbar) are always hidden.
- A page that answers with an error status (404, 500) gives no image; the reason says which status.

### 2. Take the pictures

**Where the browser runs** (`--runner`, default `auto`):
- `host`: this machine's Node.js drives an installed Chrome (or Chromium, Edge, Brave; set `PW_EXECUTABLE` to use another). The Playwright library comes from the project if it has one; otherwise `playwright-core` (a few MB, no browser) is fetched once into `~/.cache/pr-screenshots`. Nothing is installed globally and no browser is downloaded. Pages are plain `localhost`, so dev servers' host checks (Vite `allowedHosts`) never get in the way.
- `docker`: Playwright's own image. The first run downloads about 4 GB. Docker may not be able to read folders such as `~/Desktop`, so the scripts pipe the code in and write only to `$OUT`. `localhost` links are forwarded to this machine on the same port, so dev servers still see `localhost`; the server must listen on `127.0.0.1` or all interfaces (`--host 127.0.0.1`), since Docker cannot reach a server bound only to IPv6 `::1` (Vite's default on some machines).
- `auto`: `host` when Node.js and a browser are found, otherwise Docker if it is running, otherwise a `FAILED` line naming what is missing.

The first line printed is `RUNNER<TAB>host (browser path)` or `RUNNER<TAB>docker (image)`. Name it in the report.

**Links mode** (under a minute):
```bash
bash "$SKILL_DIR"/scripts/shoot.sh --out "$OUT" \
  --before-url https://live.example --after-url https://preview.example
```
Leave out `--before-url` for after-only.

Finding the PR's preview link, when the caller wants links mode but gave no "after" link:
1. Get the PR's latest commit: `gh pr view N --repo OWNER/NAME --json headRefOid --jq .headRefOid`.
2. Look for a deployment of that exact commit: `gh api "repos/OWNER/NAME/deployments?sha=<sha>"`, then its statuses: `gh api repos/OWNER/NAME/deployments/<id>/statuses --jq '.[0] | .state, .environment_url'`. Some hosts post the link as a PR comment or check instead; look there too (`gh pr view N --comments`, `gh pr checks N`).
3. If a deployment of that commit is still building, wait for it, checking every 30 seconds for up to 10 minutes. A link for an older commit does not count: it would show old code.
4. If there is no preview for that commit, or it fails or never finishes, do not guess. Use start mode instead and say so in the report.

**Start mode** (a few minutes: it installs the project's dependencies twice at most; with Docker the first run also downloads about 4 GB; run it in the background):
```bash
bash "$SKILL_DIR"/scripts/shoot.sh --out "$OUT" --repo "$PWD" --base origin/main --head HEAD --start 'npm run dev -- --port $PORT' --port 3000
```
The script copies the code at the point where the PR branched off into `$OUT/app` (or into the container), installs, starts, shoots, then runs the after phase in a fresh copy of the PR's code while reusing installed dependencies (reinstalling only when a lockfile or `package.json` changed). Your working copy is never touched. Fetch first so the base ref is current.

- **Package manager**: picked from `packageManager` in `package.json`, else the lockfile (`bun.lock`/`bun.lockb`, `pnpm-lock.yaml`, `yarn.lock`, `package-lock.json`). Use a full version such as `pnpm@9.0.0` or `yarn@1.22.22`, not `pnpm@9` or `yarn@1`. Installs are run at the repo root, so workspaces, `workspace:*` and `catalog:` versions work. No `package.json` (a static site) means nothing is installed.
- **Start command**: read `package.json` scripts, the README and any launch config. In a monorepo, start the one app: `bun run --filter @scope/web dev`, `pnpm --filter web dev`, `npm run dev -w apps/web`, or `cd apps/web && <cmd>`. `PORT` is set to `--port`; put `$PORT` in the command (single quotes) when the tool needs a flag, for example `bun run --filter @scope/web dev -- --port $PORT` when the script hard-codes a port. Prefer a production build and preview (`build` then `preview`/`start`) when the project has one that runs locally; a dev server is fine otherwise (its dev tools are hidden).
- **Port**: if something else already answers on `--port` on this machine, the run stops with that reason instead of shooting the wrong app; if the app safely identifies a different free localhost port, the output includes a `NOTE` and uses that port for capture and cleanup. Pick a free port.
- **Environment**: the app gets no untracked `.env` files. Pass `--env-file FILE` only if it cannot start without one; if it stops, the reason shows the app's last log line (often the missing setting).
- `--timeout SECONDS` (default 600) is how long to wait for the app to answer.
- Any stack works as long as its start command runs where the browser runs; the install step only knows Node package managers.

**What the script prints**, after the `RUNNER` line, one line per shot:
- `name<TAB>after.png<TAB>before.png`: both images worked.
- `name<TAB>after.png<TAB>BEFORE-MISSING<TAB>reason`: after only. "not on the page before this change" is a real after-only image; "the before page could not be loaded" is a problem to fix.
- `name<TAB>FAILED<TAB>reason`: that shot has no image (the reason also stays in `$OUT/after-<name>.json`).
- `NOTE<TAB>the app ran on port N, not M; used N`: start mode followed a safe alternate app port.
- A single `FAILED<TAB>reason` line: nothing could run (no browser and no Docker, the app would not install or start, the port was taken). The full logs are in `$OUT/run.log`, and in start mode also `$OUT/install-*.log` and `$OUT/server-*.log`.

It exits 0 if at least one image was made.

### 3. Check the pictures yourself

Open each image and check:
- it is one whole screen, with the site's menu bar, like a visitor's view;
- the change is on that screen;
- nothing has been drawn on it (no labels, frames or borders);
- before and after show the same page at the same scroll position.

If a check fails, fix the spec and shoot again. Do not ask the person to review a bad image.

### 4. Ask once

Show the person the images (attach the files if the session can) and the exact text you will add. Say once that the images go to a secret gist that **anyone with the link can view**. Ask for one yes covering both writes: the gist upload and the PR change. Do nothing on GitHub before that yes.

### 5. Upload and update the PR

```bash
bash "$SKILL_DIR"/scripts/upload.sh --repo OWNER/NAME --pr 123 $OUT/before-*.png $OUT/after-*.png
```
It finds or creates this PR's gist, adds the images under names that include the round number, and prints `round<TAB>N`, then `file<TAB>url` with each URL pinned to that commit, so older rounds keep displaying. Upload only the images that worked.

Read the repo's PR template, if present (`.github/pull_request_template.md`, `.github/PULL_REQUEST_TEMPLATE/*.md`, `docs/pull_request_template.md`, or `pull_request_template.md`, case-insensitive), and the current PR body. If either has a screenshots heading, use that exact heading with `set-section.sh --heading`; get the existing PR heading with `set-section.sh ... --show | head -1`. Otherwise append `## Screenshots` at the end. There is no default template.

Build the section (no other text in it). Use the round `upload.sh` printed. All labels are markdown text. Keep scrolling short:

- One table per screen size, before and after side by side, one row per page.
- The size that shows the change best stays open; every other size goes in a collapsed `<details>` block. Say in its summary if nothing changed at that size.

```markdown
## Screenshots

<!-- pr-screenshots round N -->
### 1440 wide

| Page | Before (base branch) | After (this PR) |
|---|---|---|
| Home | ![Before: Home, 1440 wide](URL) | ![After: Home, 1440 wide](URL) |

<details><summary><b>390 wide</b> (unchanged)</summary>

| Page | Before (base branch) | After (this PR) |
|---|---|---|
| Home | ![Before: Home, 390 wide](URL) | ![After: Home, 390 wide](URL) |

</details>
```

After only: put "Not on the page before" in the before cell, say "new on this page" in the page cell, and start the alt text with "After only:".

If some shots failed (a partial run), add the images that worked, then one line per shot that did not:

```markdown
Not captured: page footer, 390 wide (the area was not found on the page).
```

Then:
```bash
bash "$SKILL_DIR"/scripts/set-section.sh --repo OWNER/NAME --pr 123 --file $OUT/section.md
```
It replaces the screenshots section (using the template's heading via `--heading`, else `## Screenshots`) or adds one at the end, and leaves the rest of the description untouched.

**Screenshots live only in the description, never in a PR comment.** Every round, later ones included, replaces the section as above with that round's images. Do not post or update a comment with screenshots, even on later rounds: one place, always current. Earlier rounds stay in the description's edit history and the gist.

### 6. If screenshots can't be taken

The PR stays as it is. Read the current section first:
```bash
bash "$SKILL_DIR"/scripts/set-section.sh --repo OWNER/NAME --pr 123 --show
```

- **No earlier screenshots**: the section holds only the reason, in plain words:
  ```markdown
  ## Screenshots

  Screenshots could not be taken: the app would not start (missing database connection).
  ```
- **Earlier screenshots exist**: keep them. Put the reason at the top of the section and say the images below may be out of date:
  ```markdown
  ## Screenshots

  **Latest screenshots could not be taken:** the preview link did not respond. The images below are from round 3 and may not show the latest changes.

  <!-- pr-screenshots round 3 -->
  ...the earlier images, unchanged...
  ```

Ask for the yes as in step 4, then run `set-section.sh`.

### 7. Report

Say what was captured and what was not, where the browser ran, which start command or links were used, which screen sizes and why, and link the PR. Then remove `$OUT`.
