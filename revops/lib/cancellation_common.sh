#!/usr/bin/env bash
# Shared helpers for the pipeline cancellation cost calculators. Source this file; do not run it.
#
# Repo discovery: load_template_dates, repo_slug, repo_since.
# Metrics (each prints a single integer for one repo since a date, so a future script can call
# several and show them side by side, e.g. PR count as the cost floor and push count as the ceiling):
#   metric_pr_count   <owner/repo> <since>   PRs created on or after <since>
#   metric_push_count <owner/repo> <since>   distinct (head branch, head sha) pairs with pull_request
#                                            workflow runs on or after <since>; the PR-opening push counts once

# Workflows that are not required checks, so their concurrency settings are ignored.
excluded_workflows=(delete_failed_workflow_runs.yml markdown-linter.yml python-lint.yml)
# Common templates whose own concurrency block cancels runs in every repo that calls them.
inherited_templates=(codeql-template.yml deploy-dev-template.yml)
common_repo="ped-services-common"
declare -gA template_dates=()

# The Actions runs API returns at most 1000 results for filtered queries.
runs_api_result_cap=1000

# load_template_dates - fills template_dates with the date each template merged cancel-in-progress to
# the common repo's default branch. Run from the directory containing the clones.
load_template_dates() {
  [[ -d "$common_repo" ]] || return 0
  local common_ref template
  common_ref=$(git -C "$common_repo" rev-parse --abbrev-ref origin/HEAD 2>/dev/null || echo HEAD)
  for template in "${inherited_templates[@]}"; do
    template_dates[$template]=$(git --no-pager -C "$common_repo" log --first-parent --reverse --format=%cs \
      -G'cancel-in-progress' "$common_ref" -- ".github/workflows/$template" | head -n 1)
  done
}

# repo_slug <repo_dir> - prints owner/name from the clone's origin remote. Fails when there is no
# origin; prints nothing for wiki remotes.
repo_slug() {
  local url slug
  url=$(git -C "$1" remote get-url origin 2>/dev/null) || return 1
  # Turns https://host/owner/name.git or git@host:owner/name.git into owner/name.
  slug=$(sed -E 's#^.*[:/]([^/]+/[^/]+)$#\1#; s#\.git$##' <<< "$url")
  [[ "$slug" == *.wiki ]] || echo "$slug"
}

# repo_since <repo_dir> - prints the date cancel-in-progress reached the repo's required checks, or
# nothing if it never did. This is the earliest of the first commit adding cancel-in-progress to a
# non-excluded workflow and the merge date of any inherited template the repo calls (open PRs inherit
# a template by syncing, so the repo's own adoption date is ignored).
repo_since() {
  local repo=$1 ref since template inherited uses_template workflow
  local pathspec=(.github/workflows)
  for workflow in "${excluded_workflows[@]}"; do
    pathspec+=(":(exclude).github/workflows/$workflow")
  done

  ref=$(git -C "$repo" rev-parse --abbrev-ref origin/HEAD 2>/dev/null || echo HEAD)
  since=$(git --no-pager -C "$repo" log --first-parent --reverse --format=%cs \
    -G'cancel-in-progress' "$ref" -- "${pathspec[@]}" | head -n 1)

  for template in "${inherited_templates[@]}"; do
    inherited="${template_dates[$template]:-}"
    [[ -z "$inherited" ]] && continue
    uses_template=$(git --no-pager -C "$repo" log --first-parent --format=%h -1 \
      -G"$template" "$ref" -- .github/workflows)
    [[ -z "$uses_template" ]] && continue
    if [[ -z "$since" || "$inherited" < "$since" ]]; then
      since="$inherited"
    fi
  done
  echo "$since"
}

metric_pr_count() {
  local slug=$1 since=$2
  if ! gh api -X GET search/issues -f q="repo:${slug} is:pr created:>=${since}" --jq '.total_count'; then
    echo "Error: failed to query PRs for $slug" >&2
    return 1
  fi
  # The search API allows 30 requests/minute.
  sleep 2
}

# _push_pairs <slug> <start> <end> - prints "branch<TAB>sha" for every pull_request workflow run created
# in the inclusive date range, splitting the range in half whenever it would exceed the API result cap.
# The run's pull_requests field is not used: GitHub empties it once a PR's head branch is deleted.
_push_pairs() {
  local slug=$1 start=$2 end=$3 total days mid
  total=$(gh api -X GET "repos/$slug/actions/runs" -f event=pull_request -f created="$start..$end" \
    -f per_page=1 --jq '.total_count') || return 1
  if (( total > runs_api_result_cap )); then
    if [[ "$start" == "$end" ]]; then
      echo "Warning: $slug has $total pull_request runs on $start; count truncated to $runs_api_result_cap runs" >&2
    else
      days=$(( ( $(date -d "$end" +%s) - $(date -d "$start" +%s) ) / 86400 ))
      mid=$(date -d "$start + $(( days / 2 )) days" +%F)
      _push_pairs "$slug" "$start" "$mid" || return 1
      _push_pairs "$slug" "$(date -d "$mid + 1 day" +%F)" "$end"
      return
    fi
  fi
  (( total == 0 )) && return 0
  gh api -X GET "repos/$slug/actions/runs" -f event=pull_request -f created="$start..$end" \
    -f per_page=100 --paginate \
    --jq '.workflow_runs[] | [.head_branch, .head_sha] | @tsv'
}

metric_push_count() {
  local slug=$1 since=$2 pairs
  pairs=$(_push_pairs "$slug" "$since" "$(date +%F)") || {
    echo "Error: failed to query workflow runs for $slug" >&2
    return 1
  }
  [[ -z "$pairs" ]] && { echo 0; return; }
  sort -u <<< "$pairs" | wc -l | tr -d ' '
}
