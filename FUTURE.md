# Future work

Items found in testing that need more discussion before a fix.

## Two uploads to the same PR at the same time

**Problem.** `upload.sh` clones the PR's gist, picks the next round number, commits and pushes. If two uploads run at once, the second push is rejected and the run fails.

**Evidence.** QA run on PR #811 (2026-12-09): two agents uploaded in parallel; one push failed with `! [rejected] master -> master (fetch first)`. A manual rerun succeeded as round 4.

**Direction agreed so far.** On a rejected push only: fetch, reset to the gist's branch, recompute the round, re-copy the files, commit, push again; at most 3 tries. Any other Git or auth error fails at once.

**Open questions.**
- Is this a real scenario outside testing (two agents or rounds on one PR at once), or should the skill simply say "one upload per PR at a time"?
- Retry versus a lock (for example a marker in the gist).
- Which Git error messages count as retryable; does a retry need a short back-off?
- Two uploaders both creating the gist on a PR's first round (two gists with the same description).
- Leftover files in the local clone from a failed attempt.
- Must round numbers be reserved up front, or is "only increases, after a successful push" enough?

**Queue versus retry (reviewed with Codex, 2026-12-09).**
- The upload step cannot silently drop images once the retry ships. A gist push is all-or-nothing; the rejected run re-adds its own images from its output folder as the next round, so both sets end up in the gist. Today the clash is a loud error, not a silent drop.
- The retry is a bounded "try again" loop, not a lasting queue: GitHub accepts one push at a time, and the loser sees the new state and goes again.
- A local queue (lock file) only works for runs on the same machine and needs stale-lock recovery. Runs on several machines need a GitHub- or gist-based lock, or the same "check, then write" approach.

## Two runs updating the same PR section

**Problem.** This is where screenshots can really be lost. `set-section.sh` reads the description, replaces the whole Screenshots section with its own round, and writes it back. If two runs finish together, the last write wins: the other run's screenshots disappear from the PR (they stay in the gist). The same read-then-write can also overwrite an author's edit to the rest of the description made at that moment.

**Open questions.**
- Should the section keep several rounds (which needs a rule for current versus older screenshots), or always show one current round and allow only one screenshot run per PR at a time? The second is the simplest.
- Should the script re-read the description just before writing and stop if it changed since it was read?

## Skipping duplicate images

**Idea.** Compare image fingerprints (SHA-256) and reuse the existing gist link for an identical image, such as the same "before" shot taken twice. Saves space; does not fix either clash above.

**Open questions.**
- Only exact, pixel-identical files match; animations or timestamps make most re-captures differ.
- Is downloading and fingerprinting the gist's existing images worth the extra network work?
- How to map a duplicate to the existing file name and link.

## Public release

**Goal.** Share the skill publicly (social post) once it is confirmed working locally in both Claude Code and Codex.

**Done.**
- README install steps per agent (Claude Code: `~/.claude/skills/`; Codex and other agents: `~/.agents/skills/` symlink) and update.
- README section for sandboxed agents (`browser.sh start` outside the sandbox, `--browser-url`, `browser.sh stop`).

**Gaps before release.**
- Works the same in any agent that reads `SKILL.md` (Claude Code, Codex, others), not just Claude Code.
- README uninstall steps.
- One install step that links the skill into every agent's skills folder.
- A short demo (before/after PR section) for the post.

**Gate.** Discuss only after local runs pass in Claude Code and Codex.
