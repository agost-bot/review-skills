# review-skills

Skills that make agents get their work reviewed.

## codex-pr-review

Claude opens every pull request as a draft, has [Codex](https://github.com/openai/codex) review it, and fixes the findings round by round. The pull request becomes ready when no P0 or P1 finding is left. Claude never merges it.

- Codex uses its own `review-agent` skill, its most capable model and `xhigh` effort. It reads the PR body and the whole discussion with `gh`, and it can run code and tests.
- Round 1 fixes every finding that Claude agrees with. Later rounds fix only P0 and P1 findings, and round 1 fixes that turned out incomplete or wrong.
- If Claude disagrees with a P0 or P1, it pings you and waits. It declines a P2 or P3 by itself, and gives the reason in a comment on the pull request.

## human-review

When the agents' review is finished, Claude writes a "For human review" section into the PR body with what only you can decide, marks the pull request ready, and requests your review. codex-pr-review does this at its end. If you ask for the section on its own, Claude marks the pull request ready and requests your review only when you say the agents' review is finished.

- **Intent**: where the result departs from what you asked for, with your words quoted.
- **One-way doors**: choices that are costly to undo after the merge, such as public names, data formats, weakened tests and new dependencies.
- **Lean statements**: in a Lean project, each main theorem whose meaning changed, however easy the change is to undo. A script builds the base commit and the head, and compares what Lean made of each statement and of each declaration it depends on, to the end, so an edit counts wherever it is if it changes what a theorem means, and an edit to a theorem's proof does not. A second Codex run reads the changed theorems without seeing your request, to catch statements that say less than they seem to.
- **Only you can do**: actions such as repository settings and secrets.

Each item is a numbered question that you can decide from the item alone. Codex checks the section for missed decisions, wrong items and items that send you elsewhere. If Claude's account cannot request reviews in the repository, it mentions you in a comment instead.

## Install

In Claude Code:

```
/plugin marketplace add agostbiro/review-skills
/plugin install review-skills@review-skills
```

Or copy both folders in `skills/` to `~/.claude/skills/`.

You need `jq`, `gh` and an up-to-date `codex`, both logged in. For Lean projects, human-review also needs elan, bubblewrap (`bwrap`) and git 2.41 or later. It builds the base commit and the head from scratch, in temporary copies, each inside a bubblewrap sandbox where the copy takes the place of the worktree. Besides the copy, the sandbox shows only the system's directories and elan with its toolchains, so a build that needs files from anywhere else fails. Code in a `lakefile.lean` that only tries to read such a file can go on without it, so Claude reads each `lakefile.lean` for that. Only the script's temporary directory and Mathlib's cache can be written. Each copy clones the project's git packages and builds them from source, except Mathlib, whose build files it fetches with `lake exe cache get`. In a project with Mathlib, each copy holds about 6 GB of them, so point `TMPDIR` at a disk if `/tmp` is in memory. Pings reach your phone only if Remote Control is connected.

## Security

Codex runs the code of the pull request with network access, in a sandbox that can write only to the worktree, the temporary directories and `~/.cache`. The sandbox does not hide your files: the code can read your home directory, including the `gh` and Codex logins. Use the skills in a VM, on pull requests that you trust. The blind reading of Lean theorems runs in Codex's read-only sandbox, without network.
