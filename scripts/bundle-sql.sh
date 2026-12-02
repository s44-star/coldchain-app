#!/usr/bin/env bash
# Builds one paste-able SQL file per stage for the Supabase SQL Editor.
#   ./scripts/bundle-sql.sh            write supabase/bundles/stage-*.sql
#   ./scripts/bundle-sql.sh --check    fail if any bundle is out of date (CI)
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
M="${ROOT}/supabase/migrations"

# stage name → files, in order
declare -A STAGES=(
  [stage-1]="$(echo "${M}"/00{01..13}_*.sql) ${ROOT}/supabase/seed/plans.sql"
  [stage-2]="$(echo "${M}"/0014_*.sql)"
  [stage-3]="$(echo "${M}"/0015_*.sql)"
  [stage-4]="$(echo "${M}"/0016_*.sql)"
  [stage-5]="$(echo "${M}"/0017_*.sql)"
  [stage-6]="$(echo "${M}"/0018_*.sql)"
  [stage-7]="$(echo "${M}"/0019_*.sql) ${ROOT}/supabase/seed/plans_in.sql"
  [stage-8]="$(echo "${M}"/0020_*.sql)"
  [stage-9]="$(echo "${M}"/0021_*.sql)"
  [stage-10]="$(echo "${M}"/0022_*.sql)"
  [stage-11]="$(echo "${M}"/0023_*.sql)"
  [stage-12]="$(echo "${M}"/0024_*.sql)"
  [stage-13]="$(echo "${M}"/0025_*.sql)"
  [stage-14]="$(echo "${M}"/0026_*.sql)"
  [stage-15]="$(echo "${M}"/0027_*.sql)"
)

build() {
  local stage="$1"
  echo "-- ============================================================================="
  echo "-- ColdChain OS · ${stage} database changes (generated — do not edit)"
  echo "-- Paste into Supabase → SQL Editor → Run, once. Run earlier stages first."
  echo "-- ============================================================================="
  for f in ${STAGES[$stage]}; do
    echo
    echo "-- >>> $(basename "$f")"
    cat "$f"
  done
}

status=0
for stage in $(printf '%s\n' "${!STAGES[@]}" | sort); do
  out="${ROOT}/supabase/bundles/${stage}.sql"
  if [[ "${1:-}" == "--check" ]]; then
    if ! diff -q <(build "$stage") "$out" >/dev/null 2>&1; then
      echo "supabase/bundles/${stage}.sql is out of date — run ./scripts/bundle-sql.sh" >&2
      status=1
    fi
  else
    mkdir -p "$(dirname "$out")"
    build "$stage" > "$out"
    echo "Wrote ${out}"
  fi
done
[[ "${1:-}" == "--check" && $status -eq 0 ]] && echo "SQL bundles are up to date"
exit $status
