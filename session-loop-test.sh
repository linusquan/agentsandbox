#!/usr/bin/env bash
# Usage: ./session-loop-test.sh [rounds=3]
for i in $(seq 1 "${1:-3}"); do
  sid=$(kagent agent session create --agent sonnet-agent -n kagent | grep -oE '[0-9a-f-]{36}' | head -1)
  echo "== round $i: $sid"
  kagent agent invoke --session "$sid" --task "draw a banana in html"
  ls -l test/sonnet-agent/"$sid"/
done
