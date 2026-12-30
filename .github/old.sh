#!/bin/bash
# The same pictures from main.
set -eux
git apply .github/to-main.patch
echo "SIDE before"
cargo nextest run -p flectar-mail --locked --lib -E 'test(renderer::samples::)' --no-capture
