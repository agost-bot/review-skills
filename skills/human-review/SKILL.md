---
name: human-review
description: Tell the person who reviews a pull request what only they can decide, in a "For human review" section of its body, then, once the agents' review is finished, mark it ready and request their review. Use when the agents' review of a pull request is finished, as at the end of codex-pr-review, and when the user asks for a human review section.
---

# Human review

When the agents have finished reviewing a pull request, a person still has to decide what no agent can settle for them:

- **Intent**: does the result match what they asked for?
- **One-way doors**: which choices are costly to undo after the merge?

This skill writes those decisions into the pull request's body, then marks the pull request ready and requests the person's review, if the agents' review of its head is finished. Invoking it authorizes you to edit the body, mark the pull request ready, request a review and comment. It changes no code. What the person answers is ordinary pull request work, after this skill ends.

Every step is about what the agents' review saw: the **reviewed head**, the full SHA of the pull request's head on which the review finished, and the **reviewed merge base**, the commit that the review's diff started from. codex-pr-review names both at its end. If you run this skill on its own, the review is finished only if the user says so. Then the reviewed head and merge base are the ones that the user names, or else the ones in codex-pr-review's last round comment on the pull request, if the user says that the review finished there. Otherwise, use the pull request's current head and the merge base that `<directory of this skill>/scripts/check-reviewed.sh <pr-url> <head-sha>` prints, and the review is not finished.

If a script stops because the pull request's head or merge base is no longer the reviewed one, the review did not see what the pull request now holds. Go back to codex-pr-review for another round, which ends with this skill again, or tell the user if you run this skill on its own.

Put the files the steps write in one scratch directory outside the repository.

## 1. Collect the intent

The **requester** is the person whose request started the work. Quote their words exactly: the request, every later change of direction, and every decision they made, wherever they wrote it (your conversation with them, the PR body, linked issues, comments and reviews). Write the quotes to `requests.md`, each with where it came from. If you did not work with the requester, take the request from the pull request and its linked issues, and say so in the section.

Codex reads `requests.md`, and the section is public wherever the pull request is. So in a quote from a private conversation, replace secrets, personal data and confidential details with a short summary in brackets before you write it to `requests.md`.

Done when every message of the requester that bears on the pull request is in `requests.md`.

## 2. Write the section

Write `section.md`. It opens with `## For human review` and the line `For commit <short reviewed head>.`. Then come these groups, in this order, each under a `###` heading and only when it has items. Number the items across all groups, so the person can answer "3: yes".

1. **Intent**: each place where the result departs from the request: an ambiguity resolved one way, work nobody asked for, or something asked for and left out. Quote the part of the request the item is about.
2. **One-way doors**: choices that are costly to undo after the merge, the costliest first: public names, APIs and config keys; data formats and saved data; changes to a specification; deleted or weakened tests and checks; new dependencies, permissions or trust; and actions taken outside the diff, such as posts, releases or deletions.
3. **Only you can do**: actions that only a person can take, such as changing a repository setting, adding a secret, or telling someone.

Each item is a numbered, bold question that the person can answer by quoting it. It is **self-contained**: everything the decision needs is in the item, so the person never has to put it together from the rest of the body, comments, issues or documents. Quote or summarize what the decision needs from those, say what was chosen, what the other option was, and why it is costly to undo. Say only what the decision needs, in plain paragraphs. Links are evidence, never a step the person needs: pin them to the reviewed head (`https://<host>/<repo>/blob/<reviewed-head>/<file>#L<first>-L<last>`).

A decision the requester already made is settled, so it is no item. Choices that are easy to undo, style, and gaps in testing belong elsewhere.

If the body has an older "For human review" section without the hidden markers of step 4, which an agent wrote, take the items that are still open into yours. Step 4 deletes the old section.

GitHub closes an issue when the merged pull request's body has a closing keyword (close, fix or resolve, in any form) before the issue's reference, even in a quote. Wherever the section has such a keyword before a reference, write the reference in brackets without its `#`, as in `close [issue 42]`.

If nothing qualifies, write the section anyway: `Nothing to decide.`, the quoted request, and one sentence on why nothing qualifies.

## 3. Check it with Codex

Run the check in the background, from the checkout of the pull request at the reviewed head:

```bash
<directory of this skill>/scripts/codex-check.sh <pr-url> <reviewed-head> <reviewed-merge-base> <section.md> <requests.md> <check.md>
```

Codex gets the diff, the section and the quotes, reads the whole pull request, and reports what the section misses, what it gets wrong, and which items are not self-contained. If the script says that Codex did not read the whole pull request, or gave no full answer, run it again. It may run code in your worktree: when it exits, remove what its log, `<check.md>.log`, shows it made, and keep any other change.

Wait for the check. Check each point against the code and the request. Then add the missed items you agree with, fix the wrong items, and complete the items that are not self-contained. The check runs once; this is not a loop.

Done when you have applied every point of the check, or rejected it with a reason you can show from the code or the request.

## 4. Publish

Put the section into the body:

```bash
<directory of this skill>/scripts/put-section.sh <pr-url> <reviewed-head> <reviewed-merge-base> <section.md>
```

It replaces the section between its hidden markers, or adds it at the end. Then delete the older section without markers, if step 2 found one.

Mark the pull request ready and request the review only when the agents' review of its head is finished: you came here at the end of codex-pr-review, or the user told you the review is finished. Otherwise stop here, and tell the user that the section is in the body and that the pull request stays as it is until the agents' review of its head is finished, as at the end of codex-pr-review.

First choose the reviewer: the requester, if you know their GitHub login, or else the repository's owner. If neither is a person you can name, because the owner is an organization, ask the user whom to request. Make no request when the reviewer is the pull request's author.

Then, right before you mark the pull request ready, run `<directory of this skill>/scripts/check-reviewed.sh <pr-url> <reviewed-head> <reviewed-merge-base>`. If the pull request is a draft, run `gh pr ready <pr-url>`. Run `check-reviewed.sh` again, because a push or a new base can land while you mark the pull request ready, and a review request cannot be taken back: if it stops now, run `gh pr ready <pr-url> --undo` if this step marked the pull request ready, and go back as above. Then request the review with `gh pr edit <pr-url> --add-reviewer <login>`, which also asks again when they have reviewed before. If GitHub refuses because your account cannot request reviews in this repository, post a comment that mentions them instead: `@<login> This pull request is ready for your review: <n> decisions in "For human review".`

Last, run `check-reviewed.sh` once more, because a push or a new base can land while you request the review. If it stops now, run `gh pr ready <pr-url> --undo` if this step marked the pull request ready, and go back as above.

Tell the user how many items each group has, and whom you asked to review. If you had to comment instead of requesting the review, add what would let your account request reviews: being a collaborator on a personal repository, or triage access in an organization's.
