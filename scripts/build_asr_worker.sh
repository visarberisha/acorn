#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
WORKER_DIR="${ROOT_DIR}/asr-worker"

if [ ! -f "${WORKER_DIR}/Cargo.toml" ]; then
    echo "❌ Rust ASR worker manifest not found at ${WORKER_DIR}/Cargo.toml"
    exit 1
fi

echo "🦀 Building local ASR worker..."
cargo build --manifest-path "${WORKER_DIR}/Cargo.toml" --release

echo "✅ Built worker at ${WORKER_DIR}/target/release/meetingnotes-asr-worker"
