---
name: human-review
description: Tell the person who reviews a pull request what only they can decide, in a "For human review" section of its body, then, once the agents' review is finished, mark it ready and request their review. Use when the agents' review of a pull request is finished, as at the end of codex-pr-review, and when the user asks for a human review section.
---

# Human review

When the agents have finished reviewing a pull request, a person still has to decide what no agent can settle for them:

- **Intent**: does the result match what they asked for?
- **One-way doors**: which choices are costly to undo after the merge?
- **Lean statements**: in a Lean project, are the theorems what they want proved? The kernel checks that each proof proves its statement. Nothing checks that the statement says what the person meant.

This skill writes those decisions into the pull request's body, then marks the pull request ready and requests the person's review, if the agents' review of its head is finished. Invoking it authorizes you to edit the body, mark the pull request ready, request a review and comment. It changes no code. What the person answers is ordinary pull request work, after this skill ends.

Put the files the steps write in one scratch directory outside the repository.

## 1. Collect the intent

The **requester** is the person whose request started the work. Quote their words exactly: the request, every later change of direction, and every decision they made, wherever they wrote it (your conversation with them, the PR body, linked issues, comments and reviews). Write the quotes to `requests.md`, each with where it came from. If you did not work with the requester, take the request from the pull request and its linked issues, and say so in the section.

Codex reads `requests.md`, and the section is public wherever the pull request is. So in a quote from a private conversation, replace secrets, personal data and confidential details with a short summary in brackets before you write it to `requests.md`.

Done when every message of the requester that bears on the pull request is in `requests.md`.

## 2. Find the Lean changes

Skip this step if the repository has no Lake project (`lakefile.toml` or `lakefile.lean`).

A theorem means what its statement says, and the statement means what every declaration it mentions means, to the end: its **trusted surface**. Find the **main theorems**, the ones that state what the project proves:

1. The `theorem_names` of `comparator.json`, if there is one.
2. Otherwise, the theorems that the repository's CLAUDE.md, AGENTS.md or README names.
3. Otherwise, your own pick, which leaves out lemmas that only serve a proof. List your pick at the top of the Lean group, so the person can correct it.

From the Lake project's root, run this skill's script by its full path. The merge base is `git merge-base <base-sha> HEAD`, with the base commit from `gh pr view <pr-url> --json baseRefOid`.

```bash
<directory of this skill>/scripts/lean-surface.sh <merge-base> <table.tsv>        # with comparator.json
<directory of this skill>/scripts/lean-surface.sh <merge-base> <table.tsv> <module> <theorem>...
```

Without `comparator.json`, give the module that declares the main theorems and their full names, and compare the list of main theorems with the one at the merge base yourself. The script builds HEAD and the merge base from scratch, each in a temporary copy, and compares what Lean made of each statement and of each declaration on its surface. So it catches an edit that changes a theorem's meaning wherever the edit is, such as a `variable` line or a comment marker, and it ignores edits to the proofs of theorems, comments and layout. It prints:

- each main theorem that is new, whose statement or surface changed, or that depends on an axiom beyond the standard three (or beyond those `comparator.json` permits);
- each statement that changed, before and after, as Lean prints it with every `variable` filled in, or the words that differ when an implicit argument or an instance changed, or a note when the change is in a declaration without a line of its own;
- the declarations that changed, joined a surface or left one, grouped by the main theorems they are on, and apart from them the changed declarations of the toolchain or packages.

`<table.tsv>` gets each main theorem and every declaration on its surface. If the merge base does not build, the script says so and compares nothing: read each statement and its surface yourself. Do the same if the script stops because bubblewrap is missing, because Lean would read files from outside the copy of a commit, or because HEAD does not build: the build sees only the copy, the system's directories and the toolchain. If the script names lakefiles with code, read them: where one reads a file from outside the project, such as `../profile` or an absolute path, the builds may differ from the person's without an error, so read the statements and surfaces that the file can change yourself. In a project with Mathlib, each copy holds about 6 GB of Mathlib's build files: if `/tmp` is a tmpfs, run the script with `TMPDIR` set to a directory on disk.

Each of these is a **Lean change**:

- A main theorem is new, removed or renamed, or its statement changed.
- A declaration on a main theorem's surface changed, joined it or left it, even if the statement text is the same.
- The theorem list, the definition names or the permitted axioms of `comparator.json` changed, or an `opaque` declaration joined a surface.
- A main theorem depends on an axiom beyond `propext`, `Classical.choice` and `Quot.sound`, or beyond those that `comparator.json` permits.

Read the diff of each declaration that the script lists, to say in plain words what changed.

Then start the **blind reading** in the background, on the main theorems with a Lean change. Codex reads them in a read-only sandbox without network, so it sees neither the request nor your reading:

```bash
<directory of this skill>/scripts/codex-reading.sh <table.tsv> <reading.md> <theorem>...
```

Done when you know, for each theorem that the script lists, which edits changed its meaning and how.

## 3. Write the section

Write `section.md`. It opens with `## For human review` and the line `For commit <short head sha>.`. Then come these groups, in this order, each under a `###` heading and only when it has items. Number the items across all groups, so the person can answer "3: yes".

1. **Lean statements**: one item for each decision about what a main theorem means. One change that sits on several theorems' surfaces is one item. Ask "Is this what you want proved?", and give the statement after the change in a ```lean block, the changed declarations that decide the question (in a `<details>` block when long), and the other changed declarations by name. Then say in plain words what the statement promises, what it assumes, what it does not promise, and whether an `example` shows that its hypotheses can all hold. End with where it differs from the request, quoting the request. Lean changes belong here however easy they are to undo.
2. **Intent**: each place where the result departs from the request: an ambiguity resolved one way, work nobody asked for, or something asked for and left out. Quote the part of the request the item is about.
3. **One-way doors**: choices that are costly to undo after the merge, the costliest first: public names, APIs and config keys; data formats and saved data; changes to a specification; deleted or weakened tests and checks; new dependencies, permissions or trust; and actions taken outside the diff, such as posts, releases or deletions.
4. **Only you can do**: actions that only a person can take, such as changing a repository setting, adding a secret, or telling someone.

Each item is a numbered, bold question that the person can answer by quoting it. It is **self-contained**: everything the decision needs is in the item, so the person never has to put it together from the rest of the body, comments, issues or documents. Quote or summarize what the decision needs from those, say what was chosen, what the other option was, and why it is costly to undo. Say only what the decision needs, in plain paragraphs. Links are evidence, never a step the person needs: pin them to the head commit (`https://<host>/<repo>/blob/<head-sha>/<file>#L<first>-L<last>`).

A decision the requester already made is settled, so it is no item. Choices that are easy to undo, style, and gaps in testing belong elsewhere, apart from Lean changes.

If nothing qualifies, write the section anyway: `Nothing to decide.`, the quoted request, and one sentence on why nothing qualifies.

## 4. Check it with Codex

Run the check in the background, from the checkout of the pull request at its pushed head:

```bash
<directory of this skill>/scripts/codex-check.sh <pr-url> <section.md> <requests.md> <check.md>
```

Codex gets the diff, the section and the quotes, reads the whole pull request, and reports what the section misses, what it gets wrong, and which items are not self-contained. It may run code in your worktree: when it exits, remove what its log, `<check.md>.log`, shows it made, and keep any other change.

Wait for the check and for the blind reading. Check each point against the code and the request. Then add the missed items you agree with, fix the wrong items, and complete the items that are not self-contained. Compare the blind reading with your own reading and with the request. Where they differ, read the Lean again: a real difference becomes an item, or goes into the item that is already there. Each script runs once; this is not a loop.

Done when you have applied every point of both answers, or rejected it with a reason you can show from the code or the request.

## 5. Publish

Put the section into the body, with the head commit that the section and the Codex check are about:

```bash
<directory of this skill>/scripts/put-section.sh <pr-url> <head-sha> <section.md>
```

It replaces the section between its hidden markers, or adds it at the end. If the pull request's head has moved, it stops: the new commits have had no agents' review. Then go back to codex-pr-review for another round, which ends with this skill again, or tell the user if you run this skill on its own. If the body also has an older "For human review" section without markers that an agent wrote, move its open items into yours and delete it.

Mark the pull request ready and request the review only when the agents' review of its head is finished: you came here at the end of codex-pr-review, or the user told you the review is finished. Otherwise stop here, and tell the user that the section is in the body and that the pull request stays as it is until the agents' review of its head is finished, as at the end of codex-pr-review.

Right before you mark the pull request ready, check again that `gh pr view <pr-url> --json headRefOid` is the full head SHA that you passed to the script: if not, go back as above. If the pull request is a draft, run `gh pr ready <pr-url>`. Then request the review of the requester, if you know their GitHub login, or else of the repository's owner, with `gh pr edit <pr-url> --add-reviewer <login>`. If neither is a person you can name, because the owner is an organization, ask the user whom to request. This also asks again when they have reviewed before. If GitHub refuses because your account cannot request reviews in this repository, post a comment that mentions them instead: `@<login> This pull request is ready for your review: <n> decisions in "For human review".` Skip the request when that person is the pull request's author.

Tell the user how many items each group has, and whom you asked to review. If you had to comment instead of requesting the review, add that triage access for your account would let you request reviews.
