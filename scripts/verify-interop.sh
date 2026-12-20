#!/usr/bin/env bash
# Use a separate installation of the upstream parser. Never submit user data.
set -euo pipefail
cd "$(dirname "$0")/.."
: "${SNFORMAT_ROOT:?Set SNFORMAT_ROOT to a checkout of troussos/supernote-editor}"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
export INKRELAY_FIXTURE="$scratch/fixture.note"
swift test -c release --filter testTextRoundTripPreservesReferences "$@"
PYTHONPATH="$SNFORMAT_ROOT" python3 -m snformat verify "$INKRELAY_FIXTURE"
export INKRELAY_MEETING="$scratch/meeting.note"
swift test -c release --filter testClickTypeCommitAndReopen "$@"
PYTHONPATH="$SNFORMAT_ROOT" python3 -m snformat verify "$INKRELAY_MEETING"


export INKRELAY_PAGES="$scratch/pages.note"
swift test -c release --filter testPageOrderAndStructuralRoundTrip "$@"
PYTHONPATH="$SNFORMAT_ROOT" python3 -m snformat verify "$INKRELAY_PAGES"

export INKRELAY_TEMPLATE="$scratch/template.note"
swift test -c release --filter testTemplateRoundTrip "$@"
PYTHONPATH="$SNFORMAT_ROOT" python3 -m snformat verify "$INKRELAY_TEMPLATE"

export INKRELAY_CONTINUATION="$scratch/continuation.note"
swift test -c release --filter testContinuationRoundTrip "$@"
PYTHONPATH="$SNFORMAT_ROOT" python3 -m snformat verify "$INKRELAY_CONTINUATION"
