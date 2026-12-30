#!/bin/bash
# Both sides in an optimized build, by turns.
set -euxo pipefail
binary() { cargo test --release -p flectar-renderer-probe --locked --test=costs --no-run --message-format=json | jq -r 'select(.executable != null and .target.name == "costs").executable'; }
cp "$(binary)" /tmp/new
git apply .github/to-main.patch
cp "$(binary)" /tmp/old
cmp /tmp/new /tmp/old || true
set +x
for side in old new; do /tmp/$side costs --exact --nocapture | grep COST | sed "s/^/$side whole /"; done
for turn in $(seq 30); do for side in old new; do
  ONLY='5000 plain rows,5000 plain nested tables' /tmp/$side costs --exact --nocapture | grep COST | sed "s/^/$side turn $turn /"
done; done
