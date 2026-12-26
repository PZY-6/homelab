#!/usr/bin/env bash
# Checks every provisioned Grafana dashboard before it can reach Grafana: docs/dashboards.md
set -euo pipefail
shopt -s nullglob

grafana=monitoring/core/grafana
dashboards=("$grafana"/dashboards/*.json)
if [ "${#dashboards[@]}" -eq 0 ]; then
  echo "::error::No dashboards found in $grafana/dashboards/"
  exit 1
fi

# Provisioned data source UIDs, plus Grafana's built-in ones
known="$(sed -n 's/^ *uid: *//p' "$grafana"/provisioning/datasources/*.yml \
  | jq -Rn '[inputs] + ["-- Grafana --", "-- Mixed --", "-- Dashboard --", "grafana"]')"

failed=0
declare -A uids=()
for f in "${dashboards[@]}"; do
  errors=()
  if ! jq -e 'type == "object"' "$f" >/dev/null 2>&1; then
    errors+=("is not a valid dashboard JSON object")
  else
    uid="$(jq -r '.uid | strings' "$f")"
    if [ -z "$uid" ]; then
      errors+=("has no uid")
    elif [ -n "${uids[$uid]:-}" ]; then
      errors+=("uses uid \"$uid\", like ${uids[$uid]}")
    else
      uids[$uid]="$f"
    fi
    # A string datasource is a name or a variable, never one of the fixed UIDs
    unknown="$(jq -r --argjson known "$known" '
      [.. | objects | select(has("datasource")) | .datasource
        | if type == "object" then .uid else . end | strings]
      | unique - $known | join(", ")' "$f")"
    [ -z "$unknown" ] || errors+=("uses unknown data sources: $unknown (known: $(jq -r 'join(", ")' <<<"$known"))")
  fi
  # Left by "Export for sharing externally": Grafana can't resolve it when provisioning
  if grep -qF "\${DS_" "$f"; then
    errors+=("contains a \${DS_...} placeholder: replace it with the data source's UID")
  fi
  if [ "${#errors[@]}" -eq 0 ]; then
    echo "$f: OK"
  else
    for e in "${errors[@]}"; do echo "::error file=$f::$f $e"; done
    failed=1
  fi
done
exit "$failed"
