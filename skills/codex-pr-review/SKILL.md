---
name: codex-pr-review
description: Codex reviews a pull request and you fix what it finds, round by round. Use every time you open a pull request, which you open as a draft and mark ready only when this review is finished, and when the user asks for a Codex review.
---

# Codex PR review

The pull request is a **draft** for as long as the review runs. Each **round**, Codex reviews the pushed head, you judge its findings, and you fix the ones you agree with. Codex rates every finding P0 (worst) to P3, and its rating is final: act on the rating it gave, even where you would have chosen another.

Invoking this skill authorizes you to push commits to the pull request's branch, edit its body, and comment on it. Add commits on top of the existing history. Merging is the user's decision.

Everything that you push or post to GitHub is public wherever the pull request is: the PR body with its Assumptions section, commit messages, and every comment, including questions and rulings. In it, replace secrets, personal data and confidential details from your conversation with the user with a short summary in brackets.

## 1. Make it a draft

Open the pull request with `gh pr create --draft`. If it already exists and is not a draft, run `gh pr ready <pr-url> --undo`.

The body has a short **Assumptions** section, which Codex rates its findings against. It says what is trusted, for example that the agents run in VMs and that the projects they work on are not hostile, and what is out of scope. Take the assumptions from the user's words and from the repository's documentation. If the pull request already exists, add the section to its body. During the review, change the section only when the user tells you to.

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
| P0 or P1, any round | Fix it, unless it extends a fix from an earlier round: then ask the user | Ask the user |
| P2 or P3, round 1 | Fix it | Decline it |
| P2 or P3, round 2 onwards | Leave it, unless it says that a round 1 fix is incomplete or wrong: then finish that fix | Decline it |

Test the fixes, commit and push them, and update the PR body where they made it untrue.

Then post one comment on the pull request for the round: the reviewed commit and the merge base that the script printed, the model, and every finding with its rating and its outcome (fixed in which commit, declined and why, left, or waiting for the user). Codex reads this comment in the next round, so the reasons for declining are what stops it from raising the same finding again.

### Ask the user

Ask when you disagree with a P0 or P1, for example because it matters only when an assumption in the PR body fails.

Also ask before you fix a P0 or P1 that extends a fix from an earlier round: it is in the same area and is the same kind of problem, either another case of it or a case that the fix missed. For example, round 3 made a build ignore one file outside its commit, and round 4 finds another file outside the commit that the build reads. Ask whether that area is in scope, and say what going further costs: the code that the fix adds, and the cases that are likely to follow. If the user rules the area out of scope, add it to the Assumptions section, so that Codex rates later findings there at most P2.

First finish the rest of the round, so that only this decision is open. Then ask in three places:

- On the pull request, in a comment that starts with `@<login>`, so that GitHub notifies the user. Use the user's GitHub login if you know it, or else the repository owner's if the owner is a person. If you can name nobody, leave the mention out. The comment holds the decision and what the user needs to decide it: for a disagreement, the finding, Codex's argument and yours; for an area, the finding, the area's earlier fixes and the cost of going further. It ends by saying that the user answers in the Claude Code session.
- On the user's phone, with the `PushNotification` tool (load it with `ToolSearch` if it is deferred), naming the pull request and the decision.
- In the session: end your turn with the same question, in full.

Once the user has ruled on a finding, it is settled: record the ruling in a comment, and follow it if Codex raises the finding again. A ruling on an area covers the later findings in it.

## 4. Repeat or finish

Run another round if this round fixed a P0 or P1, or if it was round 1 and you fixed anything.

Count the rounds that found a P0 or P1, new or raised before. When that count reaches 5, ask the user before you run another round, as in "Ask the user". Summarize what those rounds changed: one line per round, with its P0 and P1 findings and what their fixes changed. If the user says to go on, ask again when the count reaches 10, 15 and so on. If the user says to stop, the review ends there: leave the pull request a draft, and tell the user which fixes no round has reviewed.

Otherwise, once no round is left to run, the review is finished, provided that no question to the user is open. Check that nobody else changed the pull request since the last commit that Codex reviewed. First note the full SHA of your local head, from `git rev-parse HEAD`, as `<head-sha>`, and check that one commit throughout, so that a commit that lands during the checks is not taken for it:

- The pull request's head on GitHub is `<head-sha>`.
- `<head-sha>` still contains the reviewed commit: `git merge-base --is-ancestor <reviewed-sha> <head-sha>` succeeds.
- Every commit in `git log <reviewed-sha>..<head-sha>` is a fix that you made in this review.
- The pull request's merge base is still the `Merge base` that the last round printed, so no new base brought in changes that the review did not see: `gh api repos/<owner>/<repo>/compare/<base-sha>...<head-sha> --jq .merge_base_commit.sha`, with `<base-sha>` from `gh pr view <pr-url> --json baseRefOid`.

If one of these is false, bring your checkout to the pull request's current head and run another round. If all are true, use the human-review skill with `<head-sha>` as the reviewed head and that merge base as the reviewed merge base: it writes what the person must decide into the body, marks the pull request ready, and requests their review. Then tell the user how many rounds it took, what was fixed, and which findings you declined or left.
