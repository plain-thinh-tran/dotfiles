---
name: monitor-ci
description: Monitor PR CI checks, rerun failed GitHub Actions jobs on failure, check for new reviewer comments, and proactively report status. Use when user asks to monitor tests, check CI, or watch PR checks.
allowed-tools: Bash, Read
---

# Monitor CI

Monitor CI for a PR on `team-plain/services`. `ci-monitor.sh` runs the loop; this skill covers analysing a real failure, which the script deliberately leaves to you.

## Script

`ci-monitor.sh` runs the strict loop: prints a fixed layout every poll, ignores the `Mergify Merge Protections` gate, auto-reruns only known-flaky jobs (max 3 rounds), and stops on any non-flaky failure instead of retriggering blindly.

```bash
./ci-monitor.sh [-p <PR>] [-i <interval_sec>] [-t <timeout_sec>]
```

Defaults: PR from current branch, interval 300s, timeout 3600s. Between polls it waits on GitHub Event Streams (`gh event listen` for check suite, head and state changes, gh 2.105+), so it re-reads checks as soon as a check suite completes; the interval is only the cap. Without stream access (an account not in the preview gets a 403) it falls back to sleeping the interval. Run it from a checkout of the PR's repo. Exit codes: `0` all green, `1` real failure or flaky exhausted, `2` timeout.

The script does not read review comments. Between polls, check for new PR review comments (skip bugbot) and surface them.

## Mergify Merge Protections

Always ignore the `Mergify Merge Protections` check. It is a merge gate (draft, approvals, queue rules), not CI, and it stays red until the PR is mergeable. Never list it as a failure, never investigate or rerun it, and leave it out of status reports. When querying checks by hand, filter it out:

```bash
gh pr checks <PR> --repo team-plain/services --json name,bucket,link --jq '[.[] | select(.name != "Mergify Merge Protections")]'
```

## GitHub CLI Reference

Only `gh`. Never the GitHub MCP server, always `unset GH_TOKEN` first. All commands verified against real `team-plain/services` PRs.

### Checks (`gh pr checks`, [manual](https://cli.github.com/manual/gh_pr_checks))

```bash
gh pr checks <PR> --repo team-plain/services                                    # human table: name, bucket, elapsed, link
gh pr checks <PR> --repo team-plain/services --json name,state,bucket,link      # machine readable
gh pr checks <PR> --repo team-plain/services --required                        # required checks only
gh pr checks <PR> --repo team-plain/services --watch --fail-fast                # blocks until done or first failure
```

The table output, exit codes and `--watch --fail-fast` all count the Mergify gate as a failure. Use the filtered `--json` query above to judge pass/fail.

- `--json` exposes `bucket` (`pass`/`fail`/`pending`/`skipping`/`cancel`), a normalized view of the many raw `state` values (`SUCCESS`, `FAILURE`, `IN_PROGRESS`, `QUEUED`, `SKIPPED`, ...). Prefer filtering on `bucket` over hardcoding a list of `state` strings.
- Exit codes without `--json`: `0` all pass, `1` failure present, `8` still pending. `--repo` is required off a fork/other cwd; `gh` otherwise infers the repo from the current directory.
- `link` for an Actions check is `https://github.com/<repo>/actions/runs/<RUN_ID>/job/<JOB_ID>`; non-Actions checks (Mergify, Greptile, Cursor Bugbot) link elsewhere and have no job id.

### Job logs (`gh run view`)

```bash
gh run view --job <JOB_ID> --repo team-plain/services --log-failed   # only failed steps
gh run view --job <JOB_ID> --repo team-plain/services --log          # full log
gh run view <RUN_ID> --repo team-plain/services --json jobs          # list jobs in a run
```

`--repo` is mandatory unless cwd is inside that repo's checkout; a bare job id with the wrong cwd 404s instead of erroring clearly.

### Reading PR content

```bash
gh pr view <PR> --repo team-plain/services --json title,body,author,state,statusCheckRollup   # description + rollup
gh pr view <PR> --repo team-plain/services --json reviews --jq '.reviews[] | {author: .author.login, state, body}'   # top-level review verdicts
gh api repos/team-plain/services/pulls/<PR>/comments --jq '.[] | select(.user.login != "greptile-apps[bot]" and .user.login != "cursor[bot]") | {user: .user.login, path, line, body}'   # inline review comments, bots filtered
gh pr diff <PR> --repo team-plain/services   # full unified diff
```

Inline review comments (line-anchored) only come from `gh api .../pulls/<PR>/comments`, not `gh pr view --json reviews` (that's just the top-level review verdict/body per reviewer).

## When the script stops on a real failure

Never blindly retrigger. Analyse first:

1. Fetch the failing job's logs (run/job id from the check link URL `.../actions/runs/<RUN_ID>/job/<JOB_ID>`):
   ```bash
   unset GH_TOKEN && gh pr checks <PR> --repo team-plain/services --json name,state,bucket,link
   unset GH_TOKEN && gh run view --job <JOB_ID> --repo team-plain/services --log-failed
   ```
   `-R/--repo` is required whenever cwd isn't a checkout of `team-plain/services` (job/run ids are not repo-scoped by themselves; `gh` infers the repo from cwd and silently 404s against the wrong one otherwise).
2. Review our diff: `git diff origin/main..HEAD --stat`
3. Check if main already has a fix: `git fetch origin main && git diff origin/main -- <failing-file>`

Then decide:

| Diagnosis | Action |
|-----------|--------|
| Our changes broke it | Fix, commit, push, resume monitoring |
| Fix already on main | Rebase onto main, push, resume monitoring |
| Broken on main too, no fix | Fix the test, commit, push, resume monitoring |
| Flaky / unrelated | Rerun failed jobs, resume monitoring |
| `Deploy / Deploy SST Stage` failed | Run `deploy-doctor.py`, see below |
| Stack CREATE fails with "Validation failed" | `deploy-doctor.py orphans` |
| Stack stuck in DELETE_IN_PROGRESS | `deploy-doctor.py stuck-delete` |
| Stack stuck in UPDATE_ROLLBACK_FAILED | `deploy-doctor.py rollback-fix` |
| "Function not found" on a healthy stack | `deploy-doctor.py phantoms` |
| `Deploy plain services` fails with state lock | Stale OpenTofu lock in DynamoDB; clear it (see below) |
| Deploy checks SKIPPED | Empty commit or ignored-files-only change; rebase on main and push |
| All integration tests fail with same DB error | Environment database is corrupt; nuke and redeploy (see below) |
| All integration tests fail with 404s | `Deploy plain services` likely failed; fix that first |
| Deploy passed but env gutted (<10 stacks) | Close/reopen the PR. `gh run rerun` reuses cached job results and won't create missing stacks. Only `action: reopened` forces a full deploy. Verify stack count before/after with `aws cloudformation list-stacks` |
| Email E2E fails with `FailedToStartTransactionError` | DB connections exhausted (often after heavy deploy churn). Reruns don't help. Wait 30 min for connections to drain, or rebase to get a different env |

Known flaky: `Email E2E Test` (the script auto-reruns this one).

## Deploy failures on a PR stage

You have AWS `devlocal` profile access to modify or delete CloudFormation stacks, SSM parameters, SQS queues, and other infra resources. Fix infra problems yourself; do not ask the user unless it requires a code change or is beyond what deploy-doctor and direct AWS access can resolve.

`Deploy / Deploy SST Stage` failing almost never means the PR's code is wrong. `Setup` failing alongside it is not a second failure; it gates the integration test workflow on the deploy and its whole log is `Deploy / Deploy SST Stage completed with conclusion: failure`. Diagnose the deploy, ignore `Setup`.

`deploy-doctor.py` covers six environment failures that cost the most time. All are read-only by default. Hardwired to the `devlocal` AWS profile; no other profile is accepted.

```bash
./deploy-doctor.py drift -s pr-indigo [--repair]
./deploy-doctor.py phantoms -s pr-indigo [--repair]
./deploy-doctor.py stuck-delete -s pr-indigo [--repair]
./deploy-doctor.py rollback-fix -s pr-indigo [--repair]
./deploy-doctor.py orphans -s pr-indigo --stack CoreApiStack [--repair]
./deploy-doctor.py artifact -r <run-id> [--fix]
```

### AWS.SimpleQueueService.NonExistentQueue

Symptom: event source mappings go `CREATE_FAILED` with `The specified queue does not exist`, the owning stacks hit `ROLLBACK_COMPLETE`, and `DEPENDENCY_FAILED` cascades into most other stacks.

Cause: the queues were deleted outside CloudFormation. The state stacks holding them still report `CREATE_COMPLETE`, so `pre-deploy-cleanup` (which only deletes stacks in a *failed* state) never touches them and every rerun repeats the same failure. Rerunning cannot fix this.

`drift --repair` recreates them from the stack templates, reusing the exact names. Queue ARNs derive from names, so existing SNS subscriptions and S3 bucket notification configs, which survive the queue deletion, wire straight back up. It also reapplies the `AWS::SQS::QueuePolicy` documents, which die with the queue and would otherwise leave S3 and SNS unable to send.

Check the whole stage, not just the queues named in the error log. Only the queues with a failing event source mapping show up there; others drift silently until something references them.

After `drift --repair`, stacks that were in `ROLLBACK_COMPLETE` may have been deleted by `pre-deploy-cleanup`. SST then tries to UPDATE them but they no longer exist, failing with `Stack [name] does not exist`. A `--failed` rerun hits the same error. Use a full rerun (`gh run rerun <id>`, not `gh run rerun <id> --failed`) so SST issues a CREATE instead of an UPDATE.

If the environment is gutted (most stacks gone), even a full `gh run rerun` can pass vacuously: it reuses cached successful job results, the deploy step sees nothing to update, and exits 0 with the env still empty. Close/reopen the PR instead. That triggers `action: reopened`, which forces a brand new workflow run. Note: close/reopen may reassign the PR to a different stage; check which stage was claimed in the deploy logs.

### Orphaned Named Resources (Validation Failed)

Symptom: a stack (typically `CoreApiStack`) fails CREATE with `Validation failed with N error(s)` and immediately rolls back. No resource-level events appear in CloudFormation; no resources are attempted. The template validates fine standalone.

Cause: the stack was previously deleted (manually or by cleanup), but some of its named resources survived. SSM parameters are the most common orphans since they aren't deleted when a `ROLLBACK_COMPLETE` stack is removed. CloudFormation rejects the CREATE because the named resources already exist outside the stack.

`orphans --repair` finds the template (from the failed stack or CDK assets bucket), extracts hardcoded resource names, checks which ones exist in AWS, deletes the orphans, and cleans up the `ROLLBACK_COMPLETE` stack. Covers SSM parameters, Lambda functions, and API Gateway V2 APIs.

Diagnosis shortcut: if the deploy log shows `Validation failed with 2 error(s)` and only 4 stack-level events (CREATE_IN_PROGRESS, CREATE_FAILED, ROLLBACK_IN_PROGRESS, ROLLBACK_COMPLETE), it's almost certainly orphaned resources.

### Stuck Stack Delete (Step Functions Blocking)

Symptom: deploy fails with `stack ... is in DELETE_IN_PROGRESS state and can not be updated`. The stack hangs in DELETE_IN_PROGRESS indefinitely.

Cause: a Step Functions state machine in the stack has running executions. CloudFormation waits for the state machine to delete, but it can't delete while executions are running. This loops forever.

`stuck-delete --repair` finds all DELETE_IN_PROGRESS stacks in the stage, lists Step Functions state machines with running executions, stops all executions, and waits for the stack deletes to complete.

### UPDATE_ROLLBACK_FAILED (Rollback Fix)

Symptom: deploy fails with a stack stuck in `UPDATE_ROLLBACK_FAILED`. CloudFormation tried to roll back an update but the rollback itself failed because the resources it tried to restore no longer exist.

Cause: phantom resources (deleted outside CloudFormation). The rollback tries to update them back to their previous state, but they're gone.

`rollback-fix --repair` reads the failing logical resource IDs from stack events (with full CDK hash suffixes), calls `continue-update-rollback --resources-to-skip` to skip the phantom resources, and waits for the stack to reach UPDATE_ROLLBACK_COMPLETE. No need to manually find CDK hash suffixes; the script reads them from CloudFormation events.

### Phantom Lambda Resources (Function Not Found)

Symptom: a stack fails with `Function not found: arn:aws:lambda:...:function:pr-<stage>-services-<Name>`. The stack that owns the Lambda shows `CREATE_COMPLETE` but the Lambda was deleted outside CloudFormation.

Cause: severe environment drift where CloudFormation's state is completely wrong. The owning stack looks healthy so `pre-deploy-cleanup` never touches it, and SST skips it because it thinks nothing changed. Other stacks that reference the Lambda (permissions, integrations, event source mappings) fail on CREATE.

`phantoms --repair` scans all healthy stacks for Lambda functions, checks each against the Lambda API, empties any S3 buckets in affected stacks (non-empty buckets block CFN delete), and deletes the stacks. SST recreates them on the next deploy.

Unlike `drift` (which recreates resources in place), phantom Lambdas can't be recreated outside CFN (they need code bundles, IAM roles, environment variables). The only fix is deleting the stale stack.

### Artifact 404

Symptom: the deploy fails in seconds, never reaching CloudFormation, with `Unable to download artifact(s): Failed to GetSignedArtifactURL: ... (404) Not Found: workflow run not found`.

Cause: the artifact was uploaded on an early attempt and later attempts cannot resolve it, while it still lists as present and unexpired. `Check SST build artifact` therefore keeps skipping the build, so the deploy keeps trying to download something it cannot fetch. This loops forever.

`artifact --fix` deletes the artifacts and triggers a **full** rerun. A `--failed` rerun is not enough: it skips the build job again and reproduces the 404.

### Stale OpenTofu State Lock

Symptom: `Deploy plain services` fails with `Error acquiring the state lock` and `operation error DynamoDB: PutItem`. Reruns hit the same error. Integration tests then fail with 404s because the plain services API endpoints aren't deployed.

Cause: a dead CI runner left a lock in the `plain-tofu-state-lock` DynamoDB table. The lock never got released.

Fix:

```bash
aws dynamodb scan --table-name plain-tofu-state-lock --profile devlocal --region eu-west-2 \
  --filter-expression "contains(LockID, :stage)" \
  --expression-attribute-values '{":stage":{"S":"pr-<stage>"}}'
```

Check the `Created` timestamp in the `Info` field. If stale (>30 min), delete:

```bash
aws dynamodb delete-item --table-name plain-tofu-state-lock --key \
  '{"LockID":{"S":"plain-tofu-state-707421297763/env:/<stage>/plain-services/terraform.tfstate"}}' \
  --profile devlocal --region eu-west-2
```

Then rerun the failed `Deploy plain services` job.

### Corrupt Environment (Nuke and Redeploy)

Symptom: all integration test shards fail with the same database-level error (e.g. `customer_already_exists_with_external_id`), or multiple deploy-doctor subcommands are needed in sequence, or stacks have cascading phantom resources. The environment is too far gone for incremental repair.

Always prefer cleaning up yourself using the `devlocal` AWS profile over triggering `pr-cleanup-manual.yml`. You have more control, can parallelize deletions, handle dependency ordering, empty S3 buckets, stop Step Functions executions, and resolve issues the workflow can't (it runs sequentially and fails on the first blocker).

Nuke procedure (local, preferred). Order matters; do NOT skip step 1.

1. **Stop ALL Step Functions executions FIRST** (they block stack deletion indefinitely):
   ```bash
   # Find all state machines for the stage
   for arn in $(aws stepfunctions list-state-machines --profile devlocal --region eu-west-2 \
     --query 'stateMachines[?starts_with(name,`pr<stage>`)].stateMachineArn' --output text); do
     aws stepfunctions list-executions --state-machine-arn "$arn" --status-filter RUNNING \
       --profile devlocal --region eu-west-2 --query 'executions[].executionArn' --output text \
       | tr '\t' '\n' | xargs -P 8 -I {} aws stepfunctions stop-execution --execution-arn {} \
       --profile devlocal --region eu-west-2
   done
   ```
   Also check state machines inside stacks (physical resource IDs) since they may not match the stage prefix.

2. **Empty ALL S3 buckets** in parallel:
   ```bash
   aws s3api list-buckets --profile devlocal --region eu-west-2 \
     --query 'Buckets[?starts_with(Name,`pr-<stage>`)].Name' --output text \
     | tr '\t' '\n' | xargs -P 8 -I {} aws s3 rm s3://{} --recursive --profile devlocal --region eu-west-2
   ```

3. **Clear any stale OpenTofu state locks**:
   ```bash
   aws dynamodb scan --table-name plain-tofu-state-lock --profile devlocal --region eu-west-2 \
     --filter-expression "contains(LockID, :s)" --expression-attribute-values '{":s":{"S":"pr-<stage>"}}'
   # Delete any items found
   ```

4. **Delete stacks in waves** (P4 concurrency, P16 hits API throttling):
   ```bash
   aws cloudformation list-stacks --stack-status-filter CREATE_COMPLETE UPDATE_COMPLETE \
     ROLLBACK_COMPLETE DELETE_FAILED UPDATE_ROLLBACK_FAILED --profile devlocal --region eu-west-2 \
     --query 'StackSummaries[?starts_with(StackName,`pr-<stage>`)].StackName' --output text \
     | tr '\t' '\n' | xargs -P 4 -I {} sh -c 'sleep $((RANDOM % 5)); aws cloudformation delete-stack \
     --stack-name {} --profile devlocal --region eu-west-2 2>&1 || echo "FAILED: {}"'
   ```

5. **Wait for wave to drain, then repeat** until zero stacks remain. Cross-stack exports block deletion, so each wave unlocks the next. Resubmit healthy stacks after each drain; they become deletable once their importers are gone.

6. **Verify zero stacks remain**, then push a rebase on main (not an empty commit) to trigger fresh deploy.

Key gotchas:
- Step Functions with running executions block CloudFormation delete indefinitely; check BEFORE deleting stacks
- S3 buckets must be emptied before stack delete
- P16 xargs hits CloudFormation API throttling; use P4 with random sleep
- `continue-update-rollback --resources-to-skip` needs full CDK logical IDs (e.g. `MSTeamsWebhookHandlerMessageGrouper0867310A`)
- Empty commits don't trigger deploy (evaluate step skips)
- After nuking, push a rebase on main or a real file change, not an empty commit
- VPC Lambda ENI cleanup takes 5-20 min per Lambda; expect slow deletes on VPC stacks

Fallback (if SSO token expires or local access is unavailable):

```bash
unset GH_TOKEN && gh workflow run pr-cleanup-manual.yml \
  -f github-username=$(gh api user --jq '.login') \
  -f stage-name=pr-<stage>
```

This is slower (sequential, can't handle all blockers) but works without local AWS credentials.

### Retry discipline

Set a retry budget before starting and say what it is. Two distinct infra failures in a row means the environment needs repair, not another rerun. If the diagnosis genuinely changes (root cause fixed, new unrelated error), it is fine to continue, but say so rather than quietly resetting the count.
