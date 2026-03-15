#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
MODEL_DIR="${ROOT_DIR}/asr-worker/models/realtime_eou_120m-v1-onnx"

mkdir -p "${MODEL_DIR}"

download() {
    local file="$1"
    local url="$2"
    echo "⬇️  Downloading ${file}..."
    curl -L "${url}" -o "${MODEL_DIR}/${file}"
}

download "encoder.onnx" "https://huggingface.co/altunenes/parakeet-rs/resolve/main/realtime_eou_120m-v1-onnx/encoder.onnx"
download "decoder_joint.onnx" "https://huggingface.co/altunenes/parakeet-rs/resolve/main/realtime_eou_120m-v1-onnx/decoder_joint.onnx"
download "tokenizer.json" "https://huggingface.co/altunenes/parakeet-rs/resolve/main/realtime_eou_120m-v1-onnx/tokenizer.json"

echo "✅ Model files downloaded to ${MODEL_DIR}"
