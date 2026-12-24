#!/usr/bin/env bash
# Copies public dangerous-site lists into this repository's "latest" release, so PacketCage
# phones download from here instead of putting load on the volunteer-run publishers.
# A list is only replaced if the new copy downloaded fully and isn't less than half the old size.
set -euo pipefail
TAG=latest
WORK=$(mktemp -d)
cd "$WORK"

gh release view "$TAG" --repo "$GITHUB_REPOSITORY" >/dev/null 2>&1 || \
  gh release create "$TAG" --repo "$GITHUB_REPOSITORY" --title "Latest lists" --notes "Updated daily. See README and NOTICE."

# name|url|refresh. The big list is published weekly (Mondays, or when missing); every day we
# also publish "added": what is in today's big list but not in the weekly copy, so phones can
# download the big list weekly and a small file daily.
LISTS=(
  "phishing-database-active|https://phish.co.za/latest/phishing-domains-ACTIVE.txt|weekly"
  "cert-polska|https://hole.cert.pl/domains/v2/domains.txt|daily"
)

published_lines() { # lines in the published copy of $1, 0 if none; leaves it as old-$1.txt
  if gh release download "$TAG" --repo "$GITHUB_REPOSITORY" --pattern "$1.txt.gz" --output "old-$1.gz" --clobber 2>/dev/null; then
    gzip -dc "old-$1.gz" > "old-$1.txt"
    wc -l < "old-$1.txt"
  else
    : > "old-$1.txt"
    echo 0
  fi
}

ua="PacketCage list mirror (support@packetcage.com)"
status=0
for entry in "${LISTS[@]}"; do
  IFS='|' read -r name url refresh <<<"$entry"
  if ! curl -fsSL --retry 3 --max-time 300 -A "$ua" -o "$name.txt" "$url"; then
    echo "::warning::$name: download failed, keeping the published copy"
    status=1
    continue
  fi
  sed -i -e 's/\r$//' -e '/^\s*#/d' -e '/^\s*$/d' "$name.txt"
  new=$(wc -l < "$name.txt")
  old=$(published_lines "$name")
  if [[ "$new" -eq 0 || ( "$old" -gt 1000 && "$new" -lt $((old / 2)) ) ]]; then
    echo "::warning::$name: new copy looks broken ($new lines, was $old), keeping the published copy"
    status=1
    continue
  fi
  if [[ "$refresh" == weekly && "$old" -gt 0 && "$(date -u +%u)" != 1 && "${GITHUB_EVENT_NAME:-}" != workflow_dispatch ]]; then
    # Not the weekly day: publish only what's new since the weekly copy.
    sort -u "$name.txt" > today.txt
    sort -u "old-$name.txt" > base.txt
    comm -13 base.txt today.txt > "${name%-active}-added.txt"
    added=$(wc -l < "${name%-active}-added.txt")
    gzip -9nf "${name%-active}-added.txt"
    gh release upload "$TAG" "${name%-active}-added.txt.gz" --repo "$GITHUB_REPOSITORY" --clobber
    echo "$name: published $added added since the weekly copy"
    continue
  fi
  gzip -9nf "$name.txt"
  gh release upload "$TAG" "$name.txt.gz" --repo "$GITHUB_REPOSITORY" --clobber
  if [[ "$refresh" == weekly ]]; then
    # New weekly copy: nothing added since it yet.
    : > "${name%-active}-added.txt"
    gzip -9nf "${name%-active}-added.txt"
    gh release upload "$TAG" "${name%-active}-added.txt.gz" --repo "$GITHUB_REPOSITORY" --clobber
  fi
  echo "$name: published $new lines"
done
# GitHub pauses scheduled jobs in a public repository after 60 days without commits. This job
# only updates release files, so once a month it records the date in a small file and commits
# it as GitHub's own bot.
if [[ "$(date -u +%d)" == 01 ]]; then
  cd "$GITHUB_WORKSPACE"
  date -u +%Y-%m-%d > last-check.txt
  git config user.name "github-actions[bot]"
  git config user.email "41898283+github-actions[bot]@users.noreply.github.com"
  git add last-check.txt
  git commit -m "Monthly check-in (keeps the daily job active)" && git push || true
fi

exit $status
