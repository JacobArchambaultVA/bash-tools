#!/usr/bin/env bash
# Counts pushes to open pull requests in each ped-services* repo cloned under ~/source/repos since
# cancel-in-progress concurrency reached that repo's required checks, and estimates the cost of
# manually re-running checks cancelled by those pushes. Defaults to 15 minutes per push at a $125k
# annual salary (2080 work hours/year).
#
# A push is a distinct (head branch, head sha) pair with pull_request workflow runs created since the
# repo's start date, so the push that opens a PR counts once and a push of several commits counts once. Runs
# are fetched in date windows that are split to stay under the Actions API's 1000-result cap. See
# pipeline_cancellation_cost_calculator.sh for how each repo's start date is chosen. Run `git fetch` in
# each repo first so history is current; requires `gh` authenticated against the repos' host.
#
# Usage: pipeline_cancellation_push_cost_calculator.sh [minutes_per_push] [annual_salary]

set -euo pipefail

lib_dir="$(dirname "${BASH_SOURCE[0]}")/lib"
source "$lib_dir/cost_common.sh"
source "$lib_dir/cancellation_common.sh"

base_dir="$HOME/source/repos"
minutes_per_push="${1:-15}"
annual_salary="${2:-125000}"

require_numbers minutes_per_push annual_salary
require_dir "$base_dir"

cd "$base_dir"
load_template_dates

for repo in ped-services*/; do
  repo="${repo%/}"
  slug=$(repo_slug "$repo") || continue
  [[ -z "$slug" ]] && continue

  since=$(repo_since "$repo")
  if [[ -z "$since" ]]; then
    printf '%s\t-\t0\n' "$repo"
    continue
  fi

  printf '%s\t%s\t%d\n' "$repo" "$since" "$(metric_push_count "$slug" "$since")"
done | print_cost_table "push count" "cost" "$minutes_per_push" "$annual_salary" 1 1
