# Local Parakeet Model Assets

Place the following files in this directory before building a release:

- `encoder.onnx`
- `decoder_joint.onnx`
- `tokenizer.json`

Recommended source:

- [altunenes/parakeet-rs realtime_eou_120m-v1-onnx](https://huggingface.co/altunenes/parakeet-rs/tree/main/realtime_eou_120m-v1-onnx)

The release build copies this entire directory into the macOS app bundle at `Contents/Resources/LocalASR/realtime_eou_120m-v1-onnx`.
