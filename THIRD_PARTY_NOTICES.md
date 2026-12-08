# Third-party notices

## all-MiniLM-L6-v2 (Ask "match by meaning")
- Files: `App/Resources/Models/MiniLM.mlpackage` (converted to Core ML with int8 weights by `scripts/convert_minilm.py`) and `App/Resources/Models/minilm-vocab.txt`.
- Source: [sentence-transformers/all-MiniLM-L6-v2](https://huggingface.co/sentence-transformers/all-MiniLM-L6-v2), revision recorded in `App/Resources/Models/MiniLM.json`.
- License: Apache License 2.0 (https://www.apache.org/licenses/LICENSE-2.0). Modified: converted to Core ML, mean pooling and L2 normalisation added, weights quantised to int8.
- The app's Settings › About should list this notice before public release (see docs/BACKLOG.md, legal review).
