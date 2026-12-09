# pr-screenshots

A [Claude Code](https://claude.com/claude-code) skill that adds before/after UI screenshots to an open pull request. It shoots real browser screens, uploads them to a secret gist, and writes a `## Screenshots` section into the PR description. It asks before writing anything to GitHub.

## Install

```bash
git clone https://github.com/Chinmaykd21/pr-screenshots.git ~/.claude/skills/pr-screenshots
```

For one project only, clone into that project's `.claude/skills/pr-screenshots`.

## Requirements

`bash`, `git`, `curl`, `gh` (signed in with the `gist` scope), and either Node.js plus Chrome/Chromium/Edge/Brave, or Docker (about 4 GB on first run).

## Usage

> Add screenshots to PR #123: the home page header, at 1440 and 390 wide.

Or run `/pr-screenshots`. See `SKILL.md` for how it works.

## Privacy

Secret gists are unlisted, but **anyone with the link can view them**. Don't capture pages that show private data.
