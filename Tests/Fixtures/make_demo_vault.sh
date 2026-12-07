#!/usr/bin/env bash
# Builds a realistic Moss folder (the day from the mockups) using only the moss CLI.
# Usage: Tests/Fixtures/make_demo_vault.sh <folder> [YYYY-MM-DD]
set -euo pipefail
V="${1:?folder}"; D="${2:-$(date +%Y-%m-%d)}"
MOSS="${MOSS_BIN:-$(dirname "$0")/../../.build/debug/moss}"
rm -rf "$V"
m() { MOSS_NO_BACKGROUND=1 "$MOSS" --vault "$V" --actor cli --no-garden "$@" >/dev/null; }
mm() { MOSS_NO_BACKGROUND=1 "$MOSS" --vault "$V" --actor cli "$@" >/dev/null; }
m person create "Priya Shah" --aliases "Priya S., priya" --now 2026-03-02T09:00
m person create "Marcus Lee" --aliases "marcus" --now 2026-03-02T09:00
m person create "Dana Okafor" --aliases "dana" --now 2026-03-02T09:00
m person create "Sam Rivera" --aliases "sam" --now 2026-03-02T09:00
m topic create "Ingestion v2" --aliases "ingestion" --now 2026-03-02T09:00
m topic create "Q1 tech strategy" --now 2026-03-02T09:00
m topic create "Platform on-call" --aliases "on-call, oncall" --now 2026-03-02T09:00
m note create --title "Retry logic everywhere" --now 2026-03-12T16:20 --body "# Retry logic everywhere

We should stop building bespoke retry logic per service. One idempotency layer, owned by platform. #ingestion

Eleven teams, eleven versions. Three are wrong under partition."
m jot "@marcus frustrated with the deploy pipeline, curious about infra" --now 2026-11-16T15:40
m jot "on-call load is uneven #on-call" --now 2026-11-30T11:02
m jot "on-call load is uneven again, same two people paged #on-call" --now 2026-12-03T17:15
m jot "[] get back to @sam on the staff hiring loop" --now 2026-12-03T10:05
m meeting add --title "1:1 · Priya Shah" --start "${D}T09:30" --end "${D}T10:00" --attendees "Priya S." --now "${D}T07:00"
m meeting add --title "Architecture review · Ingestion v2" --start "${D}T11:00" --end "${D}T12:00" --attendees "Dana Okafor, Priya Shah" --now "${D}T07:00"
m meeting add --title "Platform staff sync" --start "${D}T13:00" --end "${D}T13:45" --attendees "Sam Rivera, Dana Okafor" --now "${D}T07:00"
m meeting add --title "1:1 · Marcus Lee" --start "${D}T15:30" --end "${D}T16:00" --attendees "Marcus Lee" --now "${D}T07:00"
m note create --title "Ingestion v2: design doc" --now 2026-12-04T17:00 --body "# Ingestion v2

Status: draft · Owner: Erik · Review: Dec 7

## Problem

Every team that publishes events today writes its own retry and dedupe logic. We have eleven slightly different versions of the same idea, and three of them are wrong under partition.

Throughput is not the bottleneck. Cache invalidation downstream of ingestion is, and it fails quietly.

## Proposal

One idempotency layer, owned by platform, that every consumer goes through. Producers attach a stable event key; the layer guarantees each key is applied at most once per consumer, and we stop pretending we can offer exactly-once across the whole pipeline.

- Open: what happens to keys older than the 7-day window?
- [ ] Review Dana's rate-limiting RFC today #ingestion
"
m note create --title "Q1 tech strategy memo" --now 2026-11-27T09:00 --body "# Q1 tech strategy

- Platform first
- Fewer, better services
"
m jot "cache invalidation in #ingestion is the actual problem, not throughput" --now "${D}T08:12"
m jot "ask Sam about the hiring loop for the staff role" --now "${D}T08:40"
m jot "@priya promo: lead with the migration, not the on-call fixes" --now "${D}T08:55"
m jot "[] send @priya feedback on her promo packet by Friday" --now "${D}T09:41"
m jot "[] book Priya's promo dry run with Jen next Thursday" --now "${D}T09:52"
# Let the on-device gardener file today's jots (links and promises it notices), as it would in the app.
for id in $("$MOSS" --vault "$V" note list --kind jot --limit 6 --json | python3 -c 'import json,sys; [print(n["id"]) for n in json.load(sys.stdin)]'); do
  MOSS_NO_BACKGROUND=1 "$MOSS" --vault "$V" --actor system garden links --id "$id" >/dev/null || true
done
# Give each file the modification time of when it was written, as if it had been written then.
find "$V" -name '*.md' -not -path '*/.moss/*' | while read -r f; do
  c=$(sed -n 's/^created: \(....-..-..T..:..\).*/\1/p' "$f" | head -1)
  [ -n "$c" ] && touch -t "$(echo "$c" | sed 's/[-T:]//g')" "$f"
done
"$MOSS" --vault "$V" reindex >/dev/null
echo "$V"
