---
name: codex-pr-review
description: Codex reviews a pull request and you fix what it finds, round by round. Use every time you open a pull request, which you open as a draft and mark ready only when this review is finished, and when the user asks for a Codex review.
---

# Codex PR review

The pull request is a **draft** for as long as the review runs. Each **round**, Codex reviews the pushed head, you judge its findings, and you fix the ones you agree with. Codex rates every finding P0 (worst) to P3, and its rating is final: act on the rating it gave, even where you would have chosen another.

Invoking this skill authorizes you to push commits to the pull request's branch, edit its body, and comment on it. Add commits on top of the existing history. Merging is the user's decision.

## 1. Make it a draft

Open the pull request with `gh pr create --draft`. If it already exists and is not a draft, run `gh pr ready <pr-url> --undo`.

## 2. Run a round

Commit and push the pull request's work. If the worktree also holds changes that do not belong to the pull request, ask the user what to do with them.

Then stay in the checkout of the pull request, and run this skill's script by its full path. Run it in the background, because a round can take longer than a foreground command may:

```bash
<directory of this skill>/scripts/codex-review.sh <pr-url> <round> <output.md>
```

Put the output outside the repository, and count rounds from 1. The script checks that the worktree is clean and at the pull request's head, picks Codex's most capable model, and tells Codex how to review. From round 2 it tells Codex to focus on P0 and P1.

Codex runs code and tests in your worktree, so leave the worktree alone until the script exits. Then look at `git status`, and remove what Codex left behind: the changes that its log, `<output.md>.log`, shows it made. Any other change is somebody else's work: keep it, and ask the user.

If the script fails, fix the cause it prints. When the cause needs the user, such as an outdated Codex or an expired login, ping them (see below) and wait.

The round is done when the output opens with a `Read:` line whose counts match the `Expected` line that the script printed. If Codex read less of the discussion than that, run the round again.

## 3. Judge the findings

Check each finding against the code, or the PR body, before you decide whether you agree.

| Finding | You agree | You disagree |
| --- | --- | --- |
| P0 or P1, any round | Fix it | Ask the user |
| P2 or P3, round 1 | Fix it | Decline it |
| P2 or P3, round 2 onwards | Leave it, unless it says that a round 1 fix is incomplete or wrong: then finish that fix | Decline it |

Test the fixes, commit and push them, and update the PR body where they made it untrue.

Then post one comment on the pull request for the round: the reviewed commit, the model, and every finding with its rating and its outcome (fixed in which commit, declined and why, left, or waiting for the user). Codex reads this comment in the next round, so the reasons for declining are what stops it from raising the same finding again.

### Ask the user

Ask when you disagree with a P0 or P1, and when the same P0 or P1 is still there after two fixes. First finish the rest of the round, so that only this decision is open. Then ping the user on their phone with the `PushNotification` tool (load it with `ToolSearch` if it is deferred), naming the pull request and the decision. End your turn with the finding, Codex's argument and yours. Once the user has ruled on a finding, it is settled: record the ruling in a comment, and follow it if Codex raises the finding again.

## 4. Repeat or finish

Run another round if this round fixed a P0 or P1, or if it was round 1 and you fixed anything. There is no limit on the number of rounds.

Otherwise the review is finished, provided that no question to the user is open. Check that nobody else changed the pull request since the last commit that Codex reviewed:

- The pull request's head on GitHub is your local `HEAD`.
- `HEAD` still contains the reviewed commit: `git merge-base --is-ancestor <reviewed-sha> HEAD` succeeds.
- Every commit in `git log <reviewed-sha>..HEAD` is a fix that you made in this review.

If one of these is false, bring your checkout to the pull request's current head and run another round. If all are true, use the human-review skill: it writes what the person must decide into the body, marks the pull request ready, and requests their review. Then tell the user how many rounds it took, what was fixed, and which findings you declined or left.
