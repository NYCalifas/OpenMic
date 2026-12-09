# Third-party notices

## all-MiniLM-L6-v2 (Ask "match by meaning")
- Files: `App/Resources/Models/MiniLM.mlpackage` (converted to Core ML with int8 weights by `scripts/convert_minilm.py`) and `App/Resources/Models/minilm-vocab.txt`.
- Source: [sentence-transformers/all-MiniLM-L6-v2](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2), revision recorded in `App/Resources/Models/MiniLM.json`.
- License: Apache License 2.0 (https://www.apache.org/licenses/LICENSE-2.0). Modified: converted to Core ML, mean pooling and L2 normalisation added, weights quantised to int8.
- The app's Settings › About should list this notice before public release (see docs/BACKLOG.md, legal review).

## WhisperKit and Whisper large-v3 turbo (Settings › Transcripts › Whisper)
- Code: [argmaxinc/WhisperKit](https://github.com/argmaxinc/WhisperKit) (Swift package, linked into the app). License: MIT.
- Model: `openai_whisper-large-v3-v20240930_turbo_632MB` from [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml), downloaded on the iPhone only when the user picks Whisper. Converted from [openai/whisper-large-v3-turbo](https://huggingface.co/openai/whisper-large-v3-turbo). License: MIT.
- Not bundled in the app. Audio never leaves the iPhone; only the model is downloaded.
