---
name: create-pr
description: Create a pull request, including a PR stacked on another PR (gh stack), with rebase, Linear issue link, and a lean description with a flow diagram. Also use when writing or editing a PR description.
allowed-tools: Bash, Read, Grep, Glob
---

# Create PR

`create-pr.sh` owns the mechanics. This skill covers the judgment around it: when to split, how to title, and what to do after the PR is up.

## Script

`create-pr.sh` requires a Linear id in team-plain repos and refuses one anywhere else (no Linear issues for PewhProgrammer or other repos; there it skips the id, the `> Fixes` line, and `-e`). It renames the branch to `<LINEAR_ID>/<slug>` (or `<slug>` without an id) (slug from the description only, so `-l PE-521 -t "Fix: mute weekday only cron monitors"` → `PE-521/mute-weekday-only-cron-monitors`), commits all changes, runs the pre-push checks (typecheck + `format:fix` on JS/TS repos; typecheck goes through `~/.claude/bin/typecheck-changed`), rebases on the base, pushes, and opens a draft PR whose body starts with a `> Fixes [LINEAR_ID](url)` blockquote followed by an HTML comment containing GitHub callout templates (plus an Error Tracking skeleton with `-e`, see below) (NOTE, TIP, IMPORTANT, WARNING, CAUTION) for you to fill out. It injects the Linear id into the title (`Refactor: x` → `Refactor(PE-484): x`) and does nothing if a PR already exists for the branch.

```bash
./create-pr.sh [-l PE-192] -t "<Category>: <title>" [-m "<commit msg>"] [-b <base> | -s <parent branch>] [-e <error tracking url>] [-p <plain thread url> -r <T-ref>]
```

Prerequisite (team-plain repos only): a Linear id. If none exists, create it with the `create-linear-issue` skill; the script will not run without a valid id.

## Stacked PRs

A PR that builds on another open PR's branch is a GitHub stack, never a plain PR with `--base <that branch>` (that merges into the branch instead of `main`). Open it with `-s <parent branch>` from your own branch:

```bash
./create-pr.sh -l PE-193 -t "Feature: use the new column" -s PE-192/add-the-column
```

The script checks the parent has an open PR and is the top of its stack, rebases on `origin/<parent>`, runs the pre-push checks against the parent, opens the draft with the usual title and body, then runs `gh stack link --remote origin <parent pr> <new pr>` (a new stack, or the parent's stack grown by one) and keeps both PRs drafts (link can mark them ready). Check it with `gh api repos/<owner>/<repo>/stacks?pull_request=<n>`.

- Several layers: open the bottom PR as usual, then each next one with `-s` on the branch below, bottom to top.
- The script refuses, before touching anything, when you are on `main`/`master`, the parent has no open PR, the parent is mid stack or already has an open PR on top, or the parent targets another branch without being in a GitHub stack (link that chain first: `gh stack link --remote origin <bottom pr> ... <top pr>`). To insert mid stack, do it by hand: `gh stack unstack <stack>`, then `gh stack link` the full order.
- `-b` is only for a plain PR on another long lived base (a release branch) when Thinh asks for it; `-s` and `-b` together fail.
- Merge stacks with `gh stack merge <pr> --yes --squash`; auto merge does not work on stacked PRs.

## Error Tracking Issues

Before running the script, fetch the Linear issue (Linear MCP `get_issue`). It is an Error Tracking issue when the description contains a `https://app.datadoghq.eu/error-tracking/issue/<id>` link. These are created by Datadog and usually sit in the "Error Tracking Issues" milestone.

For those, pass the link with `-e`. The script then adds it to the `> Fixes` line and scaffolds a summary, `## Why` and `## Changes` with placeholders. Fill them per `~/dotfiles/PR-DESCRIPTION-STYLE.md`.

## Plain Threads

When a Plain thread reported the bug, link it on the `> Fixes` line with `-p <thread url> -r <T-ref>`; the script appends `[Plain T-37240](url)` after the Linear (and Error Tracking) link.

Find the thread in the Linear issue's attachments (`get_issue` with `fields: ["attachments"]`): the attachment whose url matches `https://app.plain.com/workspace/w_…/thread/th_…`. Its title carries no ref, so read it with the Plain MCP `getThreadDetails(threadId, timelineFirst: 1)` and take `ref`. If this session started from `/thread`, that thread is the one. No linked thread → no `-p`.

## Description

Write and edit every PR description by `~/dotfiles/PR-DESCRIPTION-STYLE.md`: lean shape, diagram choice, an example, and how to edit without overwriting.

## Evidence

Before running the script, try to produce evidence that the change is needed and that it works, so the description can carry a `## Evidence` section:

- Size the problem: Datadog error and event counts, failed CI runs, affected workspaces or PRs.
- Prove it works: run the change against a real environment (dev-uk with plain:live, the support app in a browser via chrome-devtools) and record what happened per case; for performance, time before and after on the same build.
- Read-only queries are fine. Anything that creates or changes data in a shared environment needs Thinh's go-ahead first.

The section is optional: add it only when the result has substantial numbers or shows the change working, formatted per Evidence in `~/dotfiles/PR-DESCRIPTION-STYLE.md`. When nothing worth showing came out, leave it out and say in one line how the change was checked. If evidence needs something you cannot get (a login, an account in the right state), say so and ask rather than skipping silently.

## Artifacts

An artifact is an HTML or Markdown page shown in the PR's Artifacts tab. Publish one when a picture explains the change faster than the description can: an architecture or flow that changed, a before and after, a report too long for `## Evidence`. Most PRs have none.

Once the description is written, publish the page and link it:

```bash
gh pr-artifact publish <pr url> "<file>.html#<Name>"
./link-artifacts.py <pr url> "<Name>=<what it shows, as a short phrase>"
```

`link-artifacts.py` puts a callout under the `> Fixes` line that links every artifact on the PR, including ones a bot or teammate published. Run it again after publishing another artifact, or after a description edit that dropped the callout. Done when the live description shows one link with text per artifact.

- Make interactive pages with CSS alone (radio inputs and `:has()`), because GitHub's preview did not run inline JavaScript when tried.
- Publishing again under the same name replaces the page and keeps its link.
- The page follows the Evidence rules on placeholders and private data in `~/dotfiles/PR-DESCRIPTION-STYLE.md`.

## Before running

- One logical change per PR. If you can't summarize it in one title, split it.
- Don't mix unrelated changes (formatting, refactors, feature work → separate PRs).
- Smaller is better. If it touches 20+ files with different concerns, break it up.

## Title format

Format: `<Category>(<LINEAR_ID>): <description>`, under 70 characters. Pass `-t "<Category>: <description>"`; the script adds the `(<LINEAR_ID>)`.

| Category | When to use |
|----------|-------------|
| `Fix:` | Bug fixes, broken behavior |
| `Feature:` | New functionality |
| `Refactor:` | Code restructuring, no behavior change |
| `Chore:` | Dependencies, config, CI, tooling |
| `Docs:` | Documentation only |
| `Perf:` | Performance improvements |
| `Test:` | Adding or updating tests only |

Example: `-t "Fix: correlationId propagation for DLQ debugging"` with `-l PE-192` → `Fix(PE-192): correlationId propagation for DLQ debugging`

## After the PR is up

### Generated Code

The script rebases on the base after its checks run, so a branch with generated output (codemod, codegen) can land on a base the generator never saw. Rerun the generator's check after the script pushes; if it reports pending edits, regenerate the output commit and force push.

### Cursor Bugbot

Bugbot analyzes the diff and may leave review comments. Check them:

```bash
unset GH_TOKEN && gh api repos/<owner>/<repo>/pulls/<number>/comments
```

For each finding: evaluate against the code, fix if valid (commit + push), then reply and resolve. Reply format, factual, no "good catch":

```
Fixed in <short-sha>. <One sentence explaining the fix.>
```

If the finding is not valid, reply explaining why and resolve.

### CI failures

Use the `monitor-ci` skill. If `Deploy / Deploy SST Stage` fails, reach for its `deploy-doctor.py` before rerunning anything: PR-stage deploys usually fail on environment drift, not on the PR's code.
