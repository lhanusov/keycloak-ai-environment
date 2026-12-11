#!/usr/bin/env bash
set -euo pipefail

fail() { printf '%s\n' "$*" >&2; exit 1; }

# Locate the cell by its labels. The public table uses the same team and columns.
dashboard=https://www.keycloak.org/dashboard/bugs
table="//div[normalize-space(.)='CVEs per team - Private']/following-sibling::div[1]//table"
header=".//tr/th[normalize-space(.)='Triage']"
column="count(ancestor::table[1]/$header/preceding-sibling::th) + 1"
cell="$table[count($header)=1]//tr[td[1][normalize-space(.)='core-protocols']]/td[position()=$column]/a"
selection=$(curl --fail --silent --show-error --location "$dashboard" |
    xmllint --html --xpath "concat(count($cell),' ',normalize-space($cell),' ',string($cell/@href))" -) ||
    fail 'Could not read the Keycloak dashboard Triage cell.'
read -r matches count url <<< "$selection"
[[ $matches == 1 && $count =~ ^[0-9]+$ ]] || fail 'Expected one numeric private core-protocols Triage cell.'

# The repository endpoint fails on denied access and paginates beyond GitHub search limits.
# Check that its filters still match the dashboard before querying private metadata.
prefix='https://github.com/keycloak/keycloak-private/issues?q='
[[ $url == "$prefix"* ]] || fail 'The private Triage link points to an unexpected repository.'
query=${url#"$prefix"}
filters=$(printf '%s\n' "${query//%20/+}" | tr '+' '\n' |
    sed 's/%3[Aa]/:/g; s|%2[Ff]|/|g; /^$/d' | LC_ALL=C sort)
[[ $filters == $'is:issue\nis:open\nlabel:status/triage\nlabel:team/core-protocols' ]] ||
    fail 'The private Triage filters have changed. Check the dashboard query.'

report=$(gh api --hostname github.com --method GET repos/keycloak/keycloak-private/issues \
    -f state=open -f labels=status/triage,team/core-protocols -F per_page=100 --paginate |
    jq -se --argjson count "$count" '
      if length == 0 or any(.[]; type != "array") then error("Missing issue page") else . end
      | [.[][] | select(has("pull_request") | not)] as $issues
      | if any($issues[]; (.assignees | type) != "array") then error("Missing assignees") else . end
      | {dashboard_triage: $count, live_triage: ($issues | length),
         unassigned: [$issues[] | select(.assignees == []) | {number, url: .html_url}]}
    ') || fail 'GitHub could not return a complete private issue list. Check repository Issues read access.'
printf '%s\n' "$report"
