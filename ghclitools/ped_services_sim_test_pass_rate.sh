#!/usr/bin/env bash
# For each repo in an org whose name starts with a prefix, reports the run count and pass rate of the
# "Simulation Tests with Code Coverage" workflow since a given date.
# Pass rate = success / (success + failure); cancelled and in-progress runs are counted in "runs" only.
# Usage: ped_services_sim_test_pass_rate.sh <since-date YYYY-MM-DD> [org] [repo-prefix]

set -euo pipefail

since="${1:-}"
org="${2:-software}"
prefix="${3:-ped-services}"
workflow="Simulation Tests with Code Coverage"

if [[ ! "$since" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
  echo "Usage: $0 <since-date YYYY-MM-DD> [org] [repo-prefix]" >&2
  exit 1
fi

printf "%-45s %6s %7s %s\n" "REPO" "RUNS" "PASSED" "PASS_RATE"

# Read the repo list up front: commands inside a `while read` pipe can swallow the rest of the list from stdin.
# Uses search rather than `gh repo list`, which is capped at 1000 repos and the org has more than that.
mapfile -t repos < <(gh search repos "$prefix" --owner "$org" --match name --archived=false --limit 1000 \
  --json name --jq '.[].name' | grep "^${prefix}" | tr -d '\r' || true)
echo "Found ${#repos[@]} repos matching '${prefix}*' in ${org}" >&2

# Rows are tab-separated: rate (-1 = no rate), total, passed, repo. Sorted by rate then total, descending.
for repo in "${repos[@]}"; do
    # One conclusion per line (empty for in-progress runs); gh's built-in --jq avoids needing jq installed.
    if ! conclusions=$(gh run list -R "${org}/${repo}" -w "$workflow" --created ">=${since}" \
      --limit 1000 --json conclusion --jq '.[] | .conclusion // "none"' 2>/dev/null </dev/null); then
      printf -- "-2\t0\t0\t%s\n" "$repo"
      continue
    fi
    total=$(grep -c . <<<"$conclusions" || true)
    passed=$(grep -cx success <<<"$conclusions" || true)
    failed=$(grep -cx failure <<<"$conclusions" || true)
    done_count=$((passed + failed))
    if ((done_count > 0)); then
      rate=$(awk -v p="$passed" -v d="$done_count" 'BEGIN { printf "%.4f", p / d * 100 }')
    else
      rate=-1
    fi
    printf "%s\t%d\t%d\t%s\n" "$rate" "$total" "$passed" "$repo"
    sleep 1
done |
  sort -t$'\t' -k1,1nr -k2,2nr |
  awk -F'\t' '{
    if ($1 == -2) printf "%-45s %6s\n", $4, "n/a"
    else if ($1 == -1) printf "%-45s %6d %7d %s\n", $4, $2, $3, "-"
    else printf "%-45s %6d %7d %.1f%%\n", $4, $2, $3, $1
  }'
