#!/usr/bin/env bash
# Shared helpers for the pipeline cancellation cost calculators. Source this file; do not run it.
#
# Repo discovery: load_template_dates, repo_slug, repo_since.
# Metrics (each prints a single integer for one repo since a date, so a future script can call
# several and show them side by side, e.g. PR count as the cost floor and push count as the ceiling):
#   metric_pr_count   <owner/repo> <since>   PRs created on or after <since>
#   metric_push_count <owner/repo> <since>   distinct (head branch, head sha) pairs with pull_request
#                                            workflow runs on or after <since>; the PR-opening push counts once.
#                                            Uses branch and sha, not the PR number: GitHub empties a run's
#                                            pull_requests field once the PR's head branch is deleted
#   metric_rerun_count <owner/repo> <since>  distinct commits with a run re-run after a cancelled attempt

# Workflows that are not required checks, so their concurrency settings are ignored.
excluded_workflows=(delete_failed_workflow_runs.yml markdown-linter.yml python-lint.yml)
# Common templates whose own concurrency block cancels runs in every repo that calls them.
inherited_templates=(codeql-template.yml deploy-dev-template.yml)
common_repo="ped-services-common"
declare -gA template_dates=()

# The Actions runs API returns at most 1000 results for filtered queries.
runs_api_result_cap=1000

# Concurrent API calls: weekly windows within one repo, pages within one window, and attempt lookups
# within one repo. Repos run in parallel on top of these (see run_metric_for_repos); the server scales
# well, but keep the product modest to avoid timeouts.
parallel_windows=6
parallel_pages=3
parallel_attempts=8
# Repos processed at once by the push and re-run scripts; override with PARALLEL_REPOS.
max_parallel_repos="${PARALLEL_REPOS:-3}"

# _gh <gh args...> - runs gh, retrying transient failures such as TLS handshake timeouts with a growing
# delay. Rate-limit errors are not retried: they fail immediately with a one-line message. A paginated
# call that fails partway re-emits earlier pages on retry; the metrics count distinct values, so
# duplicates are harmless.
_gh() {
  local attempt max_attempts=4 err_file rc=1
  err_file=$(mktemp)
  for (( attempt = 1; attempt <= max_attempts; attempt++ )); do
    if gh "$@" 2> "$err_file"; then
      rc=0
      break
    fi
    if grep -qi 'rate limit' "$err_file"; then
      echo "Error: GitHub API rate limit exceeded; rerun after the limit resets (gh api rate_limit)" >&2
      break
    fi
    if (( attempt == max_attempts )); then
      cat "$err_file" >&2
    else
      sleep $(( attempt * 5 ))
    fi
  done
  rm -f "$err_file"
  return $rc
}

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
  if ! _gh api -X GET search/issues -f q="repo:${slug} is:pr created:>=${since}" --jq '.total_count'; then
    echo "Error: failed to query PRs for $slug" >&2
    return 1
  fi
  # The search API allows 30 requests/minute.
  sleep 2
}

# _wait_slot <max> - waits until fewer than <max> background jobs are running; returns 1 if any job that
# finished while waiting failed. _wait_slot 1 waits for all of them.
_wait_slot() {
  local max=$1 rc=0
  while (( $(jobs -rp | wc -l) >= max )); do
    wait -n || rc=1
  done
  return $rc
}

# _fetch_window <slug> <start> <end> <jq_filter> [gh api args...] - applies jq_filter to every workflow run
# created in the inclusive date range. The first page also reports total_count, which decides whether the
# range must be split in half to stay under the API result cap; the remaining pages are fetched in
# parallel. Extra args are query filters such as "-f event=pull_request".
_fetch_window() {
  local slug=$1 start=$2 end=$3 jq_filter=$4 page1 total pages page days mid tmp fail=0
  shift 4
  page1=$(_gh api -X GET "repos/$slug/actions/runs" "$@" -f created="$start..$end" \
    -f per_page=100 -f page=1 \
    --jq '"#total\t" + (.total_count | tostring), ('"$jq_filter"')') || return 1
  total=$(sed -n 's/^#total\t//p' <<< "$page1")
  if (( total > runs_api_result_cap )); then
    if [[ "$start" == "$end" ]]; then
      echo "Warning: $slug has $total matching runs on $start; count truncated to $runs_api_result_cap runs" >&2
      total=$runs_api_result_cap
    else
      days=$(( ( $(date -d "$end" +%s) - $(date -d "$start" +%s) ) / 86400 ))
      mid=$(date -d "$start + $(( days / 2 )) days" +%F)
      _fetch_window "$slug" "$start" "$mid" "$jq_filter" "$@" || return 1
      _fetch_window "$slug" "$(date -d "$mid + 1 day" +%F)" "$end" "$jq_filter" "$@"
      return
    fi
  fi
  sed '/^#total/d' <<< "$page1"
  (( total <= 100 )) && return 0

  pages=$(( (total + 99) / 100 ))
  tmp=$(mktemp -d)
  for (( page = 2; page <= pages; page++ )); do
    _wait_slot "$parallel_pages" || fail=1
    _gh api -X GET "repos/$slug/actions/runs" "$@" -f created="$start..$end" \
      -f per_page=100 -f page="$page" --jq "$jq_filter" > "$tmp/$page" &
  done
  _wait_slot 1 || fail=1
  if (( fail )); then
    rm -rf "$tmp"
    return 1
  fi
  cat "$tmp"/*
  rm -rf "$tmp"
}

# _fetch_runs <slug> <start> <end> <jq_filter> [gh api args...] - runs _fetch_window over consecutive
# 7-day windows from <start> to <end>, which rarely need splitting to stay under the result cap. Windows
# are fetched in parallel; output order is by window.
_fetch_runs() {
  local slug=$1 start=$2 end=$3 window_start window_end tmp n=0 fail=0
  shift 3
  tmp=$(mktemp -d)
  window_start=$start
  while [[ ! "$window_start" > "$end" ]]; do
    window_end=$(date -d "$window_start + 6 days" +%F)
    [[ "$window_end" > "$end" ]] && window_end=$end
    n=$(( n + 1 ))
    _wait_slot "$parallel_windows" || fail=1
    _fetch_window "$slug" "$window_start" "$window_end" "$@" > "$tmp/$n" &
    window_start=$(date -d "$window_end + 1 day" +%F)
  done
  _wait_slot 1 || fail=1
  if (( fail )); then
    rm -rf "$tmp"
    return 1
  fi
  for (( window_start = 1; window_start <= n; window_start++ )); do
    cat "$tmp/$window_start"
  done
  rm -rf "$tmp"
}

# _count_distinct - prints the number of distinct non-empty lines on stdin.
_count_distinct() {
  sort -u | grep -c . || true
}

metric_push_count() {
  local slug=$1 since=$2 pairs
  pairs=$(_fetch_runs "$slug" "$since" "$(date +%F)" '.workflow_runs[] | [.head_branch, .head_sha] | @tsv' \
    -f event=pull_request) || {
    echo "Error: failed to query workflow runs for $slug" >&2
    return 1
  }
  _count_distinct <<< "$pairs"
}

# metric_rerun_count <owner/repo> <since> - prints the number of distinct commits with a workflow run
# that was manually re-run after an attempt was cancelled. A re-run is another attempt on the same run
# (same run id), and the cleanup workflow judges a run by its latest attempt, so a retained re-run keeps
# its cancelled earlier attempts. Counting commits, not runs, keeps one click that re-runs several
# workflows from being counted several times.
metric_rerun_count() {
  local slug=$1 since=$2 rows lookups shas id attempt sha attempt_number tmp n=0 fail=0
  rows=$(_fetch_runs "$slug" "$since" "$(date +%F)" \
    '.workflow_runs[] | select(.run_attempt > 1) | [.id, .run_attempt, .head_sha] | @tsv') || {
    echo "Error: failed to query workflow runs for $slug" >&2
    return 1
  }
  # Every attempt before the latest was followed by a re-run.
  lookups=$(
    while IFS=$'\t' read -r id attempt sha; do
      [[ -z "$id" ]] && continue
      for (( attempt_number = 1; attempt_number < attempt; attempt_number++ )); do
        printf '%s\t%s\t%s\n' "$id" "$attempt_number" "$sha"
      done
    done <<< "$rows"
  )
  tmp=$(mktemp -d)
  while IFS=$'\t' read -r id attempt_number sha; do
    [[ -z "$id" ]] && continue
    n=$(( n + 1 ))
    _wait_slot "$parallel_attempts" || fail=1
    (
      conclusion=$(_gh api "repos/$slug/actions/runs/$id/attempts/$attempt_number" --jq '.conclusion') || exit 1
      [[ "$conclusion" == "cancelled" ]] && echo "$sha" > "$tmp/$n"
      exit 0
    ) &
  done <<< "$lookups"
  _wait_slot 1 || fail=1
  if (( fail )); then
    rm -rf "$tmp"
    echo "Error: failed to query run attempts for $slug" >&2
    return 1
  fi
  shas=$(cat "$tmp"/* 2>/dev/null || true)
  rm -rf "$tmp"
  _count_distinct <<< "$shas"
}

# run_metric_for_repos <metric_function> <max_parallel> - from the directory containing the clones, runs
# the metric (called as <metric> <owner/repo> <since>) for each ped-services* repo, up to <max_parallel>
# repos at a time, and prints "repo<TAB>since<TAB>count" rows in repo order. Repos that never gained
# cancel-in-progress print a count of 0 without calling the metric. Returns 1 if any metric fails.
run_metric_for_repos() {
  local metric=$1 max_parallel=$2 repo slug since tmp i=0 fail=0 j
  tmp=$(mktemp -d)
  for repo in ped-services*/; do
    repo="${repo%/}"
    slug=$(repo_slug "$repo") || continue
    [[ -z "$slug" ]] && continue
    i=$(( i + 1 ))
    since=$(repo_since "$repo")
    if [[ -z "$since" ]]; then
      printf '%s\t-\t0\n' "$repo" > "$tmp/$i"
      continue
    fi
    _wait_slot "$max_parallel" || fail=1
    (
      count=$("$metric" "$slug" "$since") || exit 1
      printf '%s\t%s\t%d\n' "$repo" "$since" "$count" > "$tmp/$i"
    ) &
  done
  _wait_slot 1 || fail=1
  if (( fail )); then
    rm -rf "$tmp"
    echo "Error: a repo's metric failed; no results printed" >&2
    return 1
  fi
  for (( j = 1; j <= i; j++ )); do
    cat "$tmp/$j"
  done
  rm -rf "$tmp"
}
