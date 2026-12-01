#!/usr/bin/env bash
# Counts PRs created in each ped-services* repo cloned under ~/source/repos since cancel-in-progress
# concurrency reached that repo's required checks, and estimates the cost of manually re-running
# checks cancelled by duplicate pipeline triggers. Defaults to 15 minutes per PR at a $125k annual
# salary (2080 work hours/year).
#
# Each repo's start date is the earliest of: the first commit on its default branch (origin/HEAD,
# first-parent, so merge dates are used) that added cancel-in-progress to a workflow other than the
# non-required ones in excluded_workflows, and the date it began calling a common template listed in
# inherited_templates whose own concurrency block cancels runs, for repos that call it (the template's
# merge date to common's default branch; open PRs inherit it by syncing, so repo adoption date is ignored).
# Repos with neither are listed with 0 PRs. Run `git fetch` in each repo first so history is current.
# The GitHub owner/repo is taken from each clone's origin remote; requires `gh` authenticated
# against that host.
#
# Usage: pipeline_cancellation_cost_calculator.sh [minutes_per_pr] [annual_salary]

set -euo pipefail

lib_dir="$(dirname "${BASH_SOURCE[0]}")/lib"
source "$lib_dir/cost_common.sh"
source "$lib_dir/cancellation_common.sh"

base_dir="$HOME/source/repos"
minutes_per_pr="${1:-15}"
annual_salary="${2:-125000}"

require_numbers minutes_per_pr annual_salary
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

  printf '%s\t%s\t%d\n' "$repo" "$since" "$(metric_pr_count "$slug" "$since")"
done | print_cost_table "pr count" "cost" "$minutes_per_pr" "$annual_salary" 1 1
