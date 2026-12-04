#!/bin/bash
# Fail if XCTest made an automatic screen recording during the UI tests.
# The DreaMailUITests scheme turns it off (captureScreenshotsAutomatically:
# false in project.yml): the recording wedged testmanagerd on CI runners and
# every later test hung. Deleted-on-success recordings leave no attachment,
# so the runner's session logs are the evidence: they log each start.
# Usage: check-no-screen-recording.sh <result bundle>
set -euo pipefail

bundle=${1:?usage: $0 <result bundle>}
out=$(mktemp -d)
trap 'rm -rf "$out"' EXIT

xcrun xcresulttool export diagnostics --path "$bundle" --output-path "$out" >/dev/null

logs=$(find "$out" -type f -name 'Session-*.log' | wc -l | tr -d ' ')
if [ "$logs" -eq 0 ]; then
  echo "::error::no XCTest session log in $bundle: cannot tell whether the screen was recorded"
  exit 1
fi

# "Starting diagnostic screen recording" is logged only when a recording
# starts. Every test still logs "requesting to start screen recording", then
# "Not starting diagnostic screen recording - system attachments are
# disabled." when the scheme turns it off, so neither of those counts.
pattern='Starting diagnostic screen recording|kXCTAttachmentScreenRecording'
if grep -rqE --include="Session-*.log" "$pattern" "$out"; then
  echo "::error::XCTest recorded the screen ($(grep -rlE --include="Session-*.log" "$pattern" "$out" | wc -l | tr -d ' ') of $logs session logs): the scheme setting did not take effect"
  exit 1
fi
echo "No screen recording in $logs XCTest session log(s)"
