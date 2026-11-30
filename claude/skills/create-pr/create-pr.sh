#!/usr/bin/env bash
# create-pr.sh — enforce the Linear-driven PR workflow.
# Companion to the create-pr skill (see SKILL.md).
#
# Forces, in order:
#   1. A Linear issue id in team-plain repos (you must have created the ticket first);
#      no Linear id anywhere else
#   2. Branch renamed to <LINEAR_ID>/<slug>, or <slug> outside team-plain (no plain-thinh-tran/ prefix)
#   3. All working-tree changes committed
#   4. Pre-push checks (typecheck + format:fix) when the repo defines them;
#      typecheck goes through ~/.claude/bin/typecheck-changed
#   5. Rebase on origin/<base> (or origin/<parent> with -s), then push
#   6. A PR with a proper title and a body that is ONLY the Linear link,
#      or the Error Tracking skeleton when -e is given; -p adds the Plain thread to the Fixes line
#   7. With -s <parent branch>: the PR goes on top of the parent's open PR and is linked
#      into its GitHub stack (gh stack link), staying a draft
#
# Usage:
#   create-pr.sh [-l <LINEAR_ID>] -t "<Category>: <title>" [-m "<commit msg>"] [-b <base> | -s <parent branch>] [-e <error tracking url>] [-p <plain thread url> [-r <T-ref>]]
#
# Example:
#   create-pr.sh -l PE-192 -t "Fix: correlationId propagation for DLQ debugging"
#   create-pr.sh -l PE-1120 -t "Fix: tolerate legacy customer emails" \
#     -e https://app.datadoghq.eu/error-tracking/issue/42245ec8-b37b-11f1-a5b0-da7ad0900005
#   create-pr.sh -l PE-193 -t "Feature: use the new column" -s PE-192/add-the-column
#   create-pr.sh -l CORE-3013 -t "Fix: keep Next in queue in the board's column order" \
#     -p https://app.plain.com/workspace/w_01G0EZ1XTM37C5X11SQTDNCTM1/thread/th_01M5DGNQJHXYQE6HXM58JB6KAP -r T-37240

set -euo pipefail

die() { printf 'error: %s\n' "$1" >&2; exit 1; }

LINEAR_ID=""
TITLE=""
COMMIT_MSG=""
BASE="main"
ERROR_URL=""
PLAIN_URL=""
PLAIN_REF=""
PARENT=""

while getopts ":l:t:m:b:s:e:p:r:h" opt; do
  case "$opt" in
    l) LINEAR_ID="$OPTARG" ;;
    t) TITLE="$OPTARG" ;;
    m) COMMIT_MSG="$OPTARG" ;;
    b) BASE="$OPTARG" ;;
    s) PARENT="$OPTARG" ;;
    e) ERROR_URL="$OPTARG" ;;
    p) PLAIN_URL="$OPTARG" ;;
    r) PLAIN_REF="$OPTARG" ;;
    h) grep '^#' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    :) die "-$OPTARG needs a value" ;;
    \?) die "unknown flag -$OPTARG" ;;
  esac
done

[ -n "$TITLE" ] || die "missing -t <title>"
git rev-parse --is-inside-work-tree >/dev/null 2>&1 || die "not a git repo"

ORIGIN_URL="$(git remote get-url origin 2>/dev/null || true)"
if printf '%s' "$ORIGIN_URL" | grep -Eq '[:/]team-plain/'; then
  [ -n "$LINEAR_ID" ] || die "missing -l <LINEAR_ID> (create the Linear ticket first with the create-linear-issue skill)"
  printf '%s' "$LINEAR_ID" | grep -Eq '^[A-Z]+-[0-9]+$' \
    || die "LINEAR_ID must look like PE-192, got: $LINEAR_ID"
else
  [ -z "$LINEAR_ID" ] || die "no Linear issues outside team-plain repos (origin: ${ORIGIN_URL:-none}); drop -l"
  [ -z "$ERROR_URL" ] || die "-e needs a Linear issue, which only team-plain repos use"
  [ -z "$PLAIN_URL" ] || die "-p needs a Linear issue, which only team-plain repos use"
fi
if [ -n "$PLAIN_URL" ]; then
  printf '%s' "$PLAIN_URL" | grep -Eq '^https://(app|beta)\.plain\.com/workspace/w_[A-Z0-9]+/thread/th_[A-Z0-9]+/?$' \
    || die "-p must be a Plain thread url, got: $PLAIN_URL"
fi
if [ -n "$PLAIN_REF" ]; then
  [ -n "$PLAIN_URL" ] || die "-r needs -p <plain thread url>"
  printf '%s' "$PLAIN_REF" | grep -Eq '^T-[0-9]+$' || die "-r must look like T-37240, got: $PLAIN_REF"
fi
if [ -n "$ERROR_URL" ]; then
  printf '%s' "$ERROR_URL" | grep -Eq '^https://app\.datadoghq\.(eu|com)/error-tracking' \
    || die "-e must be a Datadog error tracking url, got: $ERROR_URL"
fi

if [ -n "$PARENT" ]; then
  [ "$BASE" = main ] || die "-s stacks on the parent's PR; drop -b"
  BASE="$PARENT"
fi

# inject the Linear id into the category prefix: "Refactor: x" -> "Refactor(PE-484): x"
# leave the title untouched if it already carries a (ID) or has no category prefix
DESCRIPTION="$TITLE"
if [[ "$TITLE" =~ ^([A-Za-z]+):[[:space:]]*(.*)$ ]]; then
  DESCRIPTION="${BASH_REMATCH[2]}"
  [ -z "$LINEAR_ID" ] || TITLE="${BASH_REMATCH[1]}(${LINEAR_ID}): ${DESCRIPTION}"
fi

# gh auth in this repo can choke on a stale GH_TOKEN
unset GH_TOKEN || true

BRANCH="$(git branch --show-current)"
[ -n "$BRANCH" ] || die "detached HEAD; checkout a branch"
[ "$BRANCH" != "$BASE" ] || die "refusing to open a PR from $BASE; make a feature branch"
case "$BRANCH" in main|master) die "refusing to open a PR from $BRANCH; make a feature branch" ;; esac

# 0. if a PR already exists for this branch, do nothing (no commit, push, or edit)
if EXISTING_URL="$(gh pr view "$BRANCH" --json url --jq '.url' 2>/dev/null)" && [ -n "$EXISTING_URL" ]; then
  echo "PR already exists, nothing to do: $EXISTING_URL"
  exit 0
fi

# stacked PRs need the parent's PR open, so fail before touching the branch
if [ -n "$PARENT" ]; then
  PARENT_JSON="$(gh pr view "$PARENT" --json number,state,isDraft,url,baseRefName 2>/dev/null || true)"
  [ "$(printf '%s' "$PARENT_JSON" | jq -r '.state // empty')" = OPEN ] \
    || die "no open PR for parent branch $PARENT; open it first (create-pr.sh on that branch)"
  PARENT_PR="$(printf '%s' "$PARENT_JSON" | jq -r '.number')"
  PARENT_DRAFT="$(printf '%s' "$PARENT_JSON" | jq -r '.isDraft')"
  PARENT_REPO="$(printf '%s' "$PARENT_JSON" | jq -r '.url' | cut -d/ -f4,5)"
  STACK_TOP="$(gh api "repos/$PARENT_REPO/stacks?pull_request=$PARENT_PR" --jq '.[0].pull_requests[-1].number // empty' 2>/dev/null || true)"
  [ -z "$STACK_TOP" ] || [ "$STACK_TOP" = "$PARENT_PR" ] \
    || die "#$PARENT_PR is mid stack (top is #$STACK_TOP); stack on the top PR's branch, or insert by hand (gh stack unstack, then gh stack link in order)"
  PARENT_BASE="$(printf '%s' "$PARENT_JSON" | jq -r '.baseRefName')"
  if [ -z "$STACK_TOP" ] && [ "$PARENT_BASE" != main ] && [ "$PARENT_BASE" != master ]; then
    die "#$PARENT_PR targets $PARENT_BASE but is not in a GitHub stack; link its chain first (gh stack link --remote origin <bottom pr> ... <top pr>)"
  fi
  CHILDREN="$(gh pr list --base "$PARENT" --state open --json number --jq 'map("#\(.number)") | join(" ")')"
  [ -z "$CHILDREN" ] || die "#$PARENT_PR already has PRs on top ($CHILDREN); stack on the top PR's branch"
fi

# 2. rename branch to <LINEAR_ID>/<slug> unless it already carries the id; <slug> without a Linear id
slug() {
  local s
  s="$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]' \
    | sed -E 's/[^a-z0-9]+/-/g; s/^-+//; s/-+$//')"
  if [ "${#s}" -le 48 ]; then
    printf '%s' "$s"
  else
    printf '%s' "${s:0:48}" | sed -E 's/-[^-]*$//'
  fi
}
if [ -n "$LINEAR_ID" ]; then
  NEW_BRANCH="${LINEAR_ID}/$(slug "$DESCRIPTION")"
  printf '%s' "$BRANCH" | grep -Eq "^${LINEAR_ID}/" && NEW_BRANCH="$BRANCH"
else
  NEW_BRANCH="$(slug "$DESCRIPTION")"
fi
if [ "$NEW_BRANCH" != "$BRANCH" ]; then
  echo "renaming branch: $BRANCH -> $NEW_BRANCH"
  git branch -m "$BRANCH" "$NEW_BRANCH"
  git push origin --delete "$BRANCH" 2>/dev/null || true
  BRANCH="$NEW_BRANCH"
fi

# 3. commit all changes if the tree is dirty
# --porcelain, not git diff: git diff cannot see untracked files, so a change that only adds new
# files reads as a clean tree and never gets committed.
if [ -n "$(git status --porcelain)" ]; then
  git add -A
  git commit -m "${COMMIT_MSG:-$TITLE}"
fi

git rev-parse --verify "origin/$BASE" >/dev/null 2>&1 || git fetch origin "$BASE"
[ -n "$(git log "origin/$BASE..HEAD" --oneline)" ] \
  || die "no commits ahead of origin/$BASE; nothing to open a PR for"

# 4. pre-push checks for JS/TS repos (matches the global pre-push checklist)
# Pick the package manager from the lockfile, and only run scripts the repo defines.
if [ -f package.json ]; then
  PM=""
  if   [ -f pnpm-lock.yaml ]    && command -v pnpm >/dev/null 2>&1; then PM="pnpm"
  elif [ -f package-lock.json ] && command -v npm  >/dev/null 2>&1; then PM="npm"
  elif [ -f yarn.lock ]         && command -v yarn >/dev/null 2>&1; then PM="yarn"
  fi

  if [ -n "$PM" ]; then
    for script in gen:monorepo typecheck lint format:fix; do
      if jq -e --arg s "$script" '.scripts[$s] // empty' package.json >/dev/null 2>&1; then
        if [ "$script" = typecheck ]; then
          "$HOME/.claude/bin/typecheck-changed" -b "$BASE"
        else
          echo "$PM run $script"
          "$PM" run "$script"
        fi
      else
        echo "skipping $script (not defined in package.json)"
      fi
    done
    if [ -n "$(git status --porcelain)" ]; then
      git add -A && git commit -m "chore: format:fix"
    fi
  fi
fi

# 5. rebase on latest base, then push
git fetch origin "$BASE"
git rebase "origin/$BASE"
git push -u --force-with-lease origin "$BRANCH"

# 6. create the PR; body is the Linear link (when there is one), plus the Error Tracking skeleton when -e is given
LINEAR_URL="https://linear.app/plain/issue/${LINEAR_ID}"
CALLOUTS=$(cat <<'BODYEOF'
<!--

Write this description per ~/dotfiles/PR-DESCRIPTION-STYLE.md (create-pr skill).

> [!NOTE]
> Useful information that users should know, even when skimming content.

> [!TIP]
> Helpful advice for doing things better or more easily.

> [!IMPORTANT]
> Key information users need to know to achieve their goal.

> [!WARNING]
> Urgent info that needs immediate user attention to avoid problems.

> [!CAUTION]
> Advises about risks or negative outcomes of certain actions.

-->
BODYEOF
)

if [ -n "$ERROR_URL" ]; then
  BODY=$(cat <<'BODYEOF'
> Fixes [__LINEAR_ID__](__LINEAR_URL__), [Error Tracking Issue](__ERROR_URL__)

<!-- What changed, in one sentence. Then one bullet per non trivial "term" with its plain meaning. -->

## Why

<!-- What this PR unlocks, in one or two plain sentences. See ~/dotfiles/PR-DESCRIPTION-STYLE.md. -->

## Changes

<!-- The Before and Now lines, then one line on what stays the same. -->
BODYEOF
)
elif [ -n "$LINEAR_ID" ]; then
  BODY="> Fixes [__LINEAR_ID__](__LINEAR_URL__)"
else
  BODY=""
fi
BODY="${BODY:+${BODY}

}${CALLOUTS}"
BODY="${BODY//__LINEAR_ID__/$LINEAR_ID}"
BODY="${BODY//__LINEAR_URL__/$LINEAR_URL}"
BODY="${BODY//__ERROR_URL__/$ERROR_URL}"
if [ -n "$PLAIN_URL" ]; then
  FIXES_LINE="${BODY%%$'\n'*}"
  BODY="${FIXES_LINE}, [Plain ${PLAIN_REF:-thread}](${PLAIN_URL})${BODY#"$FIXES_LINE"}"
fi

gh pr create --draft --base "$BASE" --head "$BRANCH" --title "$TITLE" --body "$BODY"

# 7. link a stacked PR into the parent's stack; link can mark PRs ready, so restore drafts
if [ -n "$PARENT" ]; then
  NEW_PR="$(gh pr view "$BRANCH" --json number --jq '.number')"
  gh stack link --remote origin "$PARENT_PR" "$NEW_PR"
  gh pr ready "$NEW_PR" --undo >/dev/null 2>&1 || true
  [ "$PARENT_DRAFT" != true ] || gh pr ready "$PARENT_PR" --undo >/dev/null 2>&1 || true
fi

gh pr view "$BRANCH" --json url --jq '.url'
echo "Write the description per ~/dotfiles/PR-DESCRIPTION-STYLE.md (create-pr skill)." >&2
