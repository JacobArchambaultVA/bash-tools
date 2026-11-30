#!/usr/bin/env bash
# Counts commits that modified any .inspector-ignore file in each ped-services* repo
# under ~/source/repos (all branches, merges included) and estimates a cost floor for that effort.
# Defaults to 15 minutes per change at a $125k annual salary (2080 work hours/year).
# Each change involves 3 actors (committer, dev lead review, CM lead review), so cost is tripled.
# Run `git fetch --all` in each repo first so remote branches are included.
#
# Usage: inspector_ignore_cost_calculator.sh [minutes_per_change] [annual_salary]

set -euo pipefail

source "$(dirname "${BASH_SOURCE[0]}")/lib/cost_common.sh"

base_dir="$HOME/source/repos"
minutes_per_change="${1:-15}"
annual_salary="${2:-125000}"
actors_per_change=3

require_numbers "Usage: $0 [minutes_per_change] [annual_salary]" "$minutes_per_change" "$annual_salary"
require_dir "$base_dir"

cd "$base_dir"

for repo in ped-services*/; do
  repo="${repo%/}"
  git -C "$repo" rev-parse --is-inside-work-tree >/dev/null 2>&1 || continue
  # --full-history keeps merge commits that touched the file; the default simplification drops them.
  count=$(git --no-pager -C "$repo" log --all --full-history --format=%H -- ':(glob)**/.inspector-ignore' | wc -l)
  printf '%s\t%d\n' "$repo" "$count"
done | print_cost_table "change count" "cost floor" "$minutes_per_change" "$annual_salary" "$actors_per_change" 0
