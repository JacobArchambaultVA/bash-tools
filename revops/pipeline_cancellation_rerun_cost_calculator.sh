#!/usr/bin/env bash
# Counts commits whose workflow runs were manually re-run after a cancelled attempt in each
# ped-services* repo cloned under ~/source/repos since cancel-in-progress concurrency reached that repo's
# required checks, and estimates the cost of those re-runs. Defaults to 15 minutes per commit at a $125k
# annual salary (2080 work hours/year).
#
# A re-run is another attempt on the same workflow run, so each run with run_attempt > 1 has its earlier
# attempts looked up, and its commit counts once if any of them was cancelled. This makes one API call per
# earlier attempt. See pipeline_cancellation_cost_calculator.sh for how each repo's start date is chosen.
# Run `git fetch` in each repo first so history is current; requires `gh` authenticated against the
# repos' host.
#
# Usage: pipeline_cancellation_rerun_cost_calculator.sh [minutes_per_commit] [annual_salary]

set -euo pipefail

lib_dir="$(dirname "${BASH_SOURCE[0]}")/lib"
source "$lib_dir/cost_common.sh"
source "$lib_dir/cancellation_common.sh"

base_dir="$HOME/source/repos"
minutes_per_commit="${1:-15}"
annual_salary="${2:-125000}"

require_numbers minutes_per_commit annual_salary
require_dir "$base_dir"

cd "$base_dir"
load_template_dates

rows=$(run_metric_for_repos metric_rerun_count "$max_parallel_repos")
print_cost_table "rerun commits" "cost" "$minutes_per_commit" "$annual_salary" 1 1 <<< "$rows"
