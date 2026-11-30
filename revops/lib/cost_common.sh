#!/usr/bin/env bash
# Shared helpers for the revops cost calculators. Source this file; do not run it.

# require_numbers <usage> <value>... - exits unless every value is a non-negative number.
require_numbers() {
  local usage="$1" value
  shift
  for value in "$@"; do
    if [[ ! "$value" =~ ^[0-9]+(\.[0-9]+)?$ ]]; then
      echo "$usage" >&2
      echo "Error: '$value' is not a valid number" >&2
      exit 1
    fi
  done
}

# require_date <usage> <value> - exits unless value is empty or YYYY-MM-DD.
require_date() {
  if [[ -n "$2" && ! "$2" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]]; then
    echo "$1" >&2
    echo "Error: '$2' is not a valid date (YYYY-MM-DD)" >&2
    exit 1
  fi
}

require_dir() {
  if [[ ! -d "$1" ]]; then
    echo "Error: base directory not found: $1" >&2
    exit 1
  fi
}

# print_cost_table <count_label> <cost_label> <minutes> <annual_salary> <multiplier> <with_since>
# Reads tab-separated rows from stdin: repo, [since,] count (since only when with_since=1).
# Cost per row is count * salary / 2080 hours * minutes / 60 * multiplier. Appends a TOTAL row.
print_cost_table() {
  awk -F '\t' -v count_label="$1" -v cost_label="$2" -v mins="$3" -v salary="$4" \
    -v mult="$5" -v with_since="$6" '
  function dashes(n,   s) { s = sprintf("%*s", n, ""); gsub(/ /, "-", s); return s }
  function row(a, b, c, d) {
    if (with_since) printf "%-45s  %10s  %*s  %12s\n", a, b, w, c, d
    else printf "%-45s  %*s  %12s\n", a, w, c, d
  }
  BEGIN {
    rate = salary / 2080 * mins / 60 * mult
    w = length(count_label) > 10 ? length(count_label) : 10
    row("repo", "since", count_label, cost_label)
    row("----", "-----", dashes(length(count_label)), dashes(length(cost_label)))
  }
  {
    n = $NF
    row($1, $2, sprintf("%d", n), sprintf("$%.2f", n * rate))
    total += n
  }
  END {
    row("----", "-----", dashes(length(count_label)), dashes(length(cost_label)))
    row("TOTAL", "", sprintf("%d", total), sprintf("$%.2f", total * rate))
  }'
}
