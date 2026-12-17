# PR Description Style

The description is lean: a reviewer reads it in under a minute and understands the change before opening the diff. Every line serves that reviewer.

The default description is the summary sentence and `## Why`, 25 to 80 words together. Add nothing else unless a reviewer would misunderstand the PR without it. When unsure, leave it out: Thinh deletes extras, and a reviewer can ask.

Never add these, even when they are true and you know them: edge cases and fallbacks, what stays the same, how it is built, what already existed, side changes the diff shows, extra numbers once one has made the point.

Shape:

1. The `> Fixes` line (the script writes it), then the artifact callout when the PR has artifacts (`link-artifacts.py` in the create-pr skill writes it; keep the text between its markers when editing).
2. What changed, in one sentence: the outcome for users or the system, not the code.
3. Only when the summary cannot be understood without it: one unfamiliar term, as one bullet right under the sentence.
4. `## Why`: the problem behind the PR or what it unblocks, in one sentence, two at most. It only says what the summary does not. Leave it out when the summary already gives the reason (`..., so invited users see the invite`) or when the PR only puts something behind a flag or adds a domain, name or setting whose purpose is plain.
5. `## Changes`, only when the PR changes a flow that the summary cannot describe: one `Before` and one `Now` line. When the PR also changes a second behaviour (a request that failed now succeeds), it gets its own pair or a short sentence; never drop it.
6. `## Evidence`, only for production data from before the fix that sizes the problem or proves the cause and takes more than one number (error counts per case, an incident window), or when the PR changes a lint rule, a test or CI and the result is the point. One table or up to three lines. Numbers that show your own work is correct (a verified backfill, a clean dry run, passing tests) are not evidence.
7. `## Rollout`, only for a step that breaks the deploy or harms users when skipped: another PR that must ship first or together, a secret or index that must exist. One bullet per step, with what goes wrong without it. A check you want someone to run, before or after the merge, is not a step.

Everything else you checked or still doubt goes in the chat reply to Thinh when the PR is up, not in the description: passing tests, local runs, unverified caveats, open questions, and things to check or rerun after the deploy.

A small fix (a few lines of CI, config or a one line bug) has no terms and no `## Changes`: the reviewer reads the diff faster than a Before and Now diagram.

Say each fact once. The `Before` line already shows what breaks today, so `## Why` does not restate it, and the summary sentence already says what changed, so `## Changes` does not either.

The terms come first so every later section reads without a lookup. Write the term (domain language, internal names like "debt", "cold sync", "hub role") in quotes, with its plain meaning and a concrete example value. Skip terms any Plain engineer knows, and terms the diagram already makes obvious (a process name like "membership sync" needs no definition when the diagram shows what it does).

`## Why` justifies the PR from the goal it serves: what it lets us or the customer do next, and why that matters. Link the parent PR or project only when the reviewer has to open it to follow. No diagram, no bullets.

`## Changes` is the `Before` and `Now` lines in a code block, one pair per behaviour that changed; mark each broken `Before` with `✗` and the error. Nothing goes under it. Never implementation steps: no function names, no removed helpers, no settings the reviewer does not have to act on. For a race or a multi actor flow, a sequence diagram follows the `Before` and `Now` lines, with numbered steps walking it.

Every sentence says what the system now does with what. No vague verbs ("leave alone", "handle", "support", "safely", "respect"): a reader can take "sync leaves hub roles alone" to mean sync stops touching the org. Write "sync ignores hub roles and still applies the workspace role" instead. When a sentence names a component, say which part of its behaviour changed and which part stays.

Plain words describe what happens, not which function does it. Name code only where the reviewer needs it to find their way. Investigation detail (log trails, raw queries, prod lookups) lives in the Linear issue; a single number that justifies the PR goes in `## Why` instead of its own section.

When the change is a new rule or data shape rather than a broken flow, keep `## Changes` to the two or three points a reviewer must hold in their head (the defaults, the limits). Leave what the diff already shows (which layers carry a field, event defaults, permission checks, error codes) to the diff.

## Evidence

`## Evidence` sizes the problem with production data from before the fix (error counts, failed runs, affected workspaces), or gives the result when the PR is about a lint rule, a test, CI or speed (timings before and after). A run on dev-uk, plain:live or a browser that only shows the change works goes in the chat reply, and so does "tests pass".

For technical test results or CI timings, lead with one plain sentence that gives the main result. Keep failures and important caveats visible. Always put the supporting details in a GitHub disclosure widget below the headline. Use `<details>` with a descriptive `<summary>` such as `Test results` or `CI timings`. Leave it collapsed by default. Put the setup, individual runs, tables and links inside, with a blank line after `</summary>` and before `</details>`.

Shape:

- One or two sentences on the setup first: where it ran, what data it ran on, how each run started.
- Then the data, in the smallest form that holds it: a table of three or four short columns, a timing bar chart, or two or three bullets. Bold the key value in each row. No URLs, paths or query strings inside table cells; link a run id or PR number instead.
- Caveats and untested cases go in a `> [!NOTE]` callout, a hint about prod in `> [!TIP]`, never in a closing paragraph.
- Replace customer and workspace names and ids with placeholders (`Workspace A`), and never include test credentials or personal emails.

Example sizing a problem:

```markdown
## Evidence

54 failed `PR Stage - Removal` runs between 2026-10-21 and 2026-10-22:

| Cause | Runs |
| --- | --- |
| `Workspace "prNNNNN" doesn't exist` (this PR) | **31** |
| `DescribeNetworkInterfaces` 403 (infrastructure#716) | 17 |
| Other | 6 |
```

## Picking the Diagram

The `Before` and `Now` lines are the default diagram. Add a bigger one under them only when two lines cannot show the flow that breaks:

| Flow | Diagram |
|------|---------|
| Actors exchanging calls over time (races, retries, ordering) | Sequence: one column per actor, arrows top to bottom |
| Data moving through stages | Pipeline: `a → b → c` |
| An entity moving between states | State transitions |
| A ranking or ordering | Ranked list, highest first, with the values in the left column |
| The same structure for several customers | Side by side columns, shared rows aligned across them |

Draw with box characters (`│ ─ ┼ ▶ ◀`), keep columns aligned (generate it with a short script once arrows cross columns), and annotate the failing arrow at the end of its line with `✗` and the error. Show nesting with `├─` and `└─` indented under the parent.

Keep every diagram line under 80 characters so GitHub shows it without a horizontal scrollbar. Name each step in words ("Plain's picker", "last used hub workspace"), not by URL or query string, and leave out hops the reviewer does not need. When a line is still too long, shorten the words before splitting the flow across lines:

```
Before  pick hub ─▶ Plain's picker ─▶ pick again   ✗
After   pick hub ─▶ last used hub workspace
```

Prefer an ASCII block over a markdown table whenever a cell would need a list or `<br>`. A note that is only a reminder for Thinh is a sentence, not a table.

Ranked list example:

```
5000  Owner
4000  Admin
3000  Support
2501    ├─ v0 SME
2500    └─ CSE
2000  Viewer
1000  None
```

## Examples

````markdown
> Fixes [LINEAR-ID](linear url)

Plain now picks the highest priority role when the IdP gives someone several.

- A "role slug" is the id WorkOS sends Plain for a role, like `viewer` or `billing-team`, mapped from the customer's IdP groups.
- A "priority" is a number on each Plain role, from Owner 5000 down to None 1000. The highest one wins.

## Why

Customers manage access through IdP groups, so a user in a Viewer group and a custom role group has to end up on the custom role for custom roles to be usable at all.

## Changes

```
Before   WorkOS ── role  = viewer ────────────────────────────────────▶ Plain: Viewer        ✗ custom role lost
Now      WorkOS ── roles = [viewer, billing team] ── highest priority ─▶ Plain: Billing team
```
````

Race variant, when the flow needs a sequence diagram:

````markdown
## Changes

```
Before   <one line, ending in ✗ and the error>
Now      <one line>

caller                  store                  handler
    │                       │                       │
    │── write ─────────────▶│                       │
    │── call ───────────────┼──────────────────────▶│
    │                       │◀─ read ───────────────│
    │                       │── old value ─────────▶│  stale read
    │                       │◀─ act on it ──────────│
    │                       │── conflict ──────────▶│  ✗ <error code>
```

1. <One sentence per arrow group, in plain words.>
2. <...>
````

## Final Cut

Before you post, read each sentence, bullet and diagram line and ask: would the reviewer still know what changed and why without it? If yes, delete it. Then check that the why is still there.

## Editing

Thinh edits descriptions on GitHub. Before `gh pr edit --body-file`, fetch the live body (`gh pr view <number> --json body -q .body`) and patch only the section you are changing. Delete leftover placeholder comments from the `create-pr.sh` skeleton.
