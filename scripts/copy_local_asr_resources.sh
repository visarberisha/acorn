#!/bin/bash

set -euo pipefail

if [ -z "${SRCROOT:-}" ] || [ -z "${TARGET_BUILD_DIR:-}" ] || [ -z "${UNLOCALIZED_RESOURCES_FOLDER_PATH:-}" ]; then
    echo "error: copy_local_asr_resources.sh requires Xcode build environment variables."
    exit 1
fi

WORKER_DIR="${SRCROOT}/asr-worker"
WORKER_BIN="${WORKER_DIR}/target/release/meetingnotes-asr-worker"
MODEL_DIR="${WORKER_DIR}/models/realtime_eou_120m-v1-onnx"
DEST_DIR="${TARGET_BUILD_DIR}/${UNLOCALIZED_RESOURCES_FOLDER_PATH}/LocalASR"
MODEL_FILES=(
    "encoder.onnx"
    "decoder_joint.onnx"
    "tokenizer.json"
)

if [ ! -x "${WORKER_BIN}" ]; then
    echo "error: Local ASR worker missing at ${WORKER_BIN}. Run ./scripts/build_asr_worker.sh first."
    exit 1
fi

if [ ! -d "${MODEL_DIR}" ]; then
    echo "error: Local ASR model directory missing at ${MODEL_DIR}"
    exit 1
fi

for model_file in "${MODEL_FILES[@]}"; do
    if [ ! -f "${MODEL_DIR}/${model_file}" ]; then
        echo "error: Missing local ASR model file ${MODEL_DIR}/${model_file}. Run ./scripts/download_parakeet_models.sh first."
        exit 1
    fi
done

mkdir -p "${DEST_DIR}"
cp "${WORKER_BIN}" "${DEST_DIR}/meetingnotes-asr-worker"
chmod +x "${DEST_DIR}/meetingnotes-asr-worker"

rm -rf "${DEST_DIR}/realtime_eou_120m-v1-onnx"
mkdir -p "${DEST_DIR}/realtime_eou_120m-v1-onnx"
for model_file in "${MODEL_FILES[@]}"; do
    cp "${MODEL_DIR}/${model_file}" "${DEST_DIR}/realtime_eou_120m-v1-onnx/${model_file}"
done

echo "✅ Copied local ASR runtime into ${DEST_DIR}"
