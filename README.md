# pr-screenshots

A [Claude Code](https://claude.com/claude-code) skill that adds before/after UI screenshots to an open pull request.

It takes the screenshots in a real browser and uploads them to a secret gist. Then it writes a `## Screenshots` section into the PR description, with before and after side by side, one table per screen size.

## What you get

- **Real screens.** Each image is one browser screen, exactly as a visitor sees it, menu bar included. Nothing is drawn on it.
- **Labels in the PR, not in the image.** "Before" and "After", the page name and the screen size are plain text in the description.
- **Nothing in your repo.** Images go to one secret gist per PR, never into a commit.
- **One place, always current.** Each round replaces the screenshots section. Earlier rounds stay in the gist and the description's edit history.
- **Asks before writing.** Claude shows you the images and the exact text first. Nothing goes to GitHub until you say yes.

## Install

Clone the repo into your Claude Code skills folder:

```bash
git clone https://github.com/Chinmaykd21/pr-screenshots.git ~/.claude/skills/pr-screenshots
```

To use it in one project only, clone it into that project's `.claude/skills/pr-screenshots` instead.

## Requirements

- `bash`, `git`, `curl`
- `gh` (GitHub CLI), signed in with the `gist` scope
- A way to run a browser, either:
  - Node.js plus an installed Chrome, Chromium, Edge or Brave (the default), or
  - Docker (the first run downloads about 4 GB)
- To start the app yourself (start mode): the project's package manager (bun, pnpm, yarn or npm)

## Usage

In Claude Code, ask for screenshots on a PR that has UI changes:

> Add screenshots to PR #123: the home page header, at 1440 and 390 wide.

Or run `/pr-screenshots` directly.

You can capture in two ways:

| Mode | How it works | Time |
|---|---|---|
| **Links** | Shoots two URLs you give (or the PR's preview link), such as the live site and a preview deploy | Under a minute |
| **Start** | Runs the app twice, once from the base branch and once from the PR. Your working copy is never touched. | A few minutes |

## Files

| File | Purpose |
|---|---|
| `SKILL.md` | Full instructions Claude follows |
| `scripts/shoot.sh` | Takes the before/after screenshots |
| `scripts/upload.sh` | Uploads images to the PR's secret gist |
| `scripts/set-section.sh` | Writes or replaces the PR's screenshots section |
| `scripts/capture.cjs`, `run.sh`, `in-container.sh`, `summary.cjs` | Internal helpers used by `shoot.sh` |
| `FUTURE.md` | Known open issues and ideas |

## Privacy note

Secret gists are not listed publicly, but **anyone with the link can view them**. Don't capture pages that show private data.
