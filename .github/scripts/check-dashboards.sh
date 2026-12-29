#!/usr/bin/env bash
# Checks every provisioned Grafana dashboard before it can reach Grafana: docs/dashboards.md
set -euo pipefail
shopt -s nullglob globstar

grafana=monitoring/core/grafana
# Grafana also reads subfolders
dashboards=("$grafana"/dashboards/**/*.json)
if [ "${#dashboards[@]}" -eq 0 ]; then
  echo "::error::No dashboards found in $grafana/dashboards/"
  exit 1
fi

known_uids="$(sed -n 's/^ *uid: *//p' "$grafana"/provisioning/datasources/*.yml \
  | jq -Rn '[inputs] + ["-- Grafana --", "-- Mixed --", "-- Dashboard --", "grafana", "__expr__"]')"

# A V2 resource keeps its UID in metadata.name and names data sources by .name, a classic dashboard by .uid
v2='def v2: .kind == "Dashboard" and (.apiVersion | strings | startswith("dashboard.grafana.app/v2"));'

failed=0
declare -A uids=()
for f in "${dashboards[@]}"; do
  errors=()
  # -s: jq alone accepts several JSON values in one file
  if ! jq -es 'length == 1 and (.[0] | type == "object")' "$f" >/dev/null 2>&1; then
    errors+=("is not a valid dashboard JSON object")
  else
    # Grafana's own UID rule
    uid="$(jq -r "$v2"' if v2 then .metadata.name? else .uid end | strings | select(test("\\A[a-zA-Z0-9_-]{1,40}\\z"))' "$f")"
    if [ -z "$uid" ]; then
      errors+=("has no valid uid (1 to 40 letters, digits, - or _)")
    elif [ -n "${uids[$uid]:-}" ]; then
      errors+=("uses uid \"$uid\", like ${uids[$uid]}")
    else
      uids[$uid]="$f"
    fi
    # A string is a name or a variable, and an object without uid means "the default": neither is a fixed UID
    unknown="$(jq -r --argjson known "$known_uids" "$v2"'
      (if v2 then "name" else "uid" end) as $ref
      | [.. | objects | select(has("datasource")) | .datasource | select(. != null)
        | if type == "object" then .[$ref] else . end]
      | unique - $known | map(if . == null then "(no uid)" else tojson end) | join(", ")' "$f")"
    [ -z "$unknown" ] || errors+=("uses unknown data sources: $unknown (known: $(jq -r 'join(", ")' <<<"$known_uids"))")
    # Without one, Grafana silently queries the default data source; a panel's targets inherit the panel's, unless it's Mixed
    unset="$(jq -r "$v2"'
      def unset_v2: any(.. | objects | select(.kind | IN("DataQuery", "AdhocVariable", "GroupByVariable")); .datasource == null);
      if v2 then
        [ (.spec.elements[]? | select(unset_v2) | "panel \(.spec.title // .spec.id | tojson)"),
          (.. | objects | .variables? | arrays | .[] | select(unset_v2) | "variable \(.spec.name | tojson)"),
          (.. | objects | .annotations? | arrays | .[] | select(unset_v2) | "annotation \(.spec.name | tojson)") ]
      else
        [ (.. | objects | select(.targets | arrays)
            | select(.datasource | . == null or (objects | .uid == "-- Mixed --"))
            | select(any(.targets[]; .datasource == null)) | "panel \(.title // .id | tojson)"),
          (.templating.list[]? | select((.type | IN("query", "adhoc", "groupby")) and .datasource == null) | "variable \(.name | tojson)"),
          (.annotations.list[]? | select(.datasource == null) | "annotation \(.name | tojson)") ]
      end
      | join(", ")' "$f")"
    [ -z "$unset" ] || errors+=("has queries without a data source: $unset")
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
