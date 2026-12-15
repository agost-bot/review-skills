# review-skills

Skills that make agents get their work reviewed.

## codex-pr-review

Claude opens every pull request as a draft, has [Codex](https://github.com/openai/codex) review it, and fixes the findings round by round. The pull request becomes ready when no P0 or P1 finding is left. Claude never merges it.

- Codex uses its own `review-agent` skill, its most capable model and `xhigh` effort. It reads the PR body and the whole discussion with `gh`, and it can run code and tests.
- Round 1 fixes every finding that Claude agrees with. Later rounds fix only P0 and P1 findings, and round 1 fixes that turned out incomplete or wrong.
- If Claude disagrees with a P0 or P1, it pings you and waits. It declines a P2 or P3 by itself, and gives the reason in a comment on the pull request.
- The PR body has an Assumptions section: what is trusted and what is out of scope. Codex rates a finding that needs an assumption to fail at most P2.
- Claude also asks you before it fixes a P0 or P1 that is the same kind of problem as an earlier fix, in the same area, and after every 5 rounds that found a P0 or P1. If you stop the review there, the pull request stays a draft.
- Each question goes to your phone and to the pull request, as a comment without private details. The comment mentions you if Claude knows your GitHub login, or else the repository's owner if that is a person. You answer in the Claude Code session.

### Install

In Claude Code:

```
/plugin marketplace add agostbiro/review-skills
/plugin install review-skills@review-skills
```

Or copy `skills/codex-pr-review` to `~/.claude/skills/`.

You need `jq`, `gh` and an up-to-date `codex`, both logged in. Pings reach your phone only if Remote Control is connected.

### Security

Codex runs the code of the pull request with network access, in a sandbox that can write only to the worktree, the temporary directories and `~/.cache`. The sandbox does not hide your files: the code can read your home directory, including the `gh` and Codex logins. Use the skill in a VM, on pull requests that you trust.
