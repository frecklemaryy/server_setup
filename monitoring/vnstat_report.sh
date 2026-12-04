#!/bin/bash
# Первая строка: IPv4, hostname, интерфейс since YYYY-MM-DD. Дальше итоги и yesterday/today.
set -euo pipefail

out="${1:?usage: vnstat_report.sh OUTPUT_FILE}"
ipv4="$(ip -4 route get 1.1.1.1 | awk '{for (i = 1; i <= NF; i++) if ($i == "src") { print $(i + 1); exit }}')"
name="$(hostname)"
[[ -n "$ipv4" && -n "$name" ]]
tmp="$(mktemp "${out}.XXXXXX")"
trap 'rm -f "$tmp"' EXIT

{
/usr/bin/vnstat | awk -v ipv4="$ipv4" -v name="$name" '
  function amount(n, u) { return n " " u }
  function dayline(label,    i, line) {
    line = label
    for (i = 2; i <= NF; i++) {
      if ($i == "|") continue
      line = line " " amount($i, $(i + 1))
      i++
    }
    return line
  }
  !iface && $2 == "since" && $3 ~ /^[0-9]{4}-[0-9]{2}-[0-9]{2}$/ { iface = $1; since_date = $3; next }
  iface && !totals && $1 == "rx:" { rx = amount($2, $3); tx = amount($5, $6); total = amount($8, $9); totals = 1; next }
  $1 == "daily" { in_daily = 1; next }
  in_daily && ($1 == "monthly" || $1 == "hourly" || $1 == "top") { in_daily = 0 }
  in_daily && $1 == "yesterday" { yesterday = dayline($1); next }
  in_daily && $1 == "today" { today = dayline($1); next }
  END {
    if (iface == "" || totals == "") exit 1
    print ipv4 " " name " " iface " since " since_date
    print "rx " rx " tx " tx " total " total
    if (yesterday != "") print yesterday
    if (today != "") print today
  }
'
} > "$tmp"

if [[ ! -s "$tmp" ]]; then
  exit 1
fi
mv "$tmp" "$out"
trap - EXIT
chmod 644 "$out"
