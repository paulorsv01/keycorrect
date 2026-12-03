#!/usr/bin/env bash
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
export MACOSX_DEPLOYMENT_TARGET=27.0
cargo build --locked --release --manifest-path "$root/rust/Cargo.toml" --target-dir "$root/.build/rust"
