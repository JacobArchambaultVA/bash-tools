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

# One repo at a time: the search API allows 30 requests/minute.
rows=$(run_metric_for_repos metric_pr_count 1)
print_cost_table "pr count" "cost" "$minutes_per_pr" "$annual_salary" 1 1 <<< "$rows"
