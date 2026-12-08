#!/usr/bin/env python3
"""Builds OpenMic's on-device search model (Ask "match by meaning").

sentence-transformers/all-MiniLM-L6-v2 (Apache-2.0), 384-dim sentence vectors.
Bakes mean pooling + L2 normalisation into the Core ML model, quantises weights
to int8 (~23 MB), checks it against the PyTorch original on macOS, and writes:

  App/Resources/Models/MiniLM.mlpackage      Core ML model (inputs: input_ids, attention_mask
                                             int32 [1, 128]; output: embedding float [1, 384])
  App/Resources/Models/minilm-vocab.txt      WordPiece vocabulary (BERT uncased)
  App/Resources/Models/MiniLM.json           source revision, checks, sizes
  Packages/OpenMicCore/Tests/OpenMicCoreTests/Fixtures/wordpiece-golden.json
                                             reference token ids for the Swift tokenizer tests

Run by .github/workflows/minilm.yml on a macOS runner (needs network to Hugging Face):
  pip install torch transformers coremltools numpy && python3 scripts/convert_minilm.py
"""
import json
import os
import platform
import shutil

import coremltools as ct
import numpy as np
import torch
from transformers import AutoModel, AutoTokenizer

MODEL_ID = "sentence-transformers/all-MiniLM-L6-v2"
SEQ = 128
ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
OUT = os.path.join(ROOT, "App", "Resources", "Models")
FIXTURES = os.path.join(ROOT, "Packages", "OpenMicCore", "Tests", "OpenMicCoreTests", "Fixtures")

SAMPLES = [
    "What were the outcomes from Juan and Peter's meeting?",
    "We agreed to ship the beta on Friday; Maya owns the release notes.",
    "Don't forget: café at 3:30pm, naïve résumé — e-mail me!!",
    "I'll call the dentist tomorrow morning about Lana's appointment",
    "Unbelievably, the quarterly re-forecast was 12.5% higher (≈$1.2M).",
    "東京で会いましょう and then 🚀 launch",
    "   multiple   spaces\tand\nnewlines   ",
    "",
]


class Encoder(torch.nn.Module):
    def __init__(self, bert):
        super().__init__()
        self.bert = bert

    def forward(self, input_ids, attention_mask):
        hidden = self.bert(input_ids=input_ids, attention_mask=attention_mask)[0]
        mask = attention_mask.unsqueeze(-1).to(hidden.dtype)
        summed = (hidden * mask).sum(dim=1)
        count = mask.sum(dim=1).clamp(min=1e-9)
        pooled = summed / count
        return torch.nn.functional.normalize(pooled, p=2, dim=1)


def encode(tok, text):
    enc = tok(text, padding="max_length", truncation=True, max_length=SEQ, return_tensors="np")
    return enc["input_ids"].astype(np.int32), enc["attention_mask"].astype(np.int32)


def main():
    tok = AutoTokenizer.from_pretrained(MODEL_ID)
    bert = AutoModel.from_pretrained(MODEL_ID, torchscript=True).eval()
    revision = getattr(bert.config, "_commit_hash", None) or "unknown"
    model = Encoder(bert).eval()

    ids, mask = encode(tok, "hello world")
    traced = torch.jit.trace(model, (torch.from_numpy(ids), torch.from_numpy(mask)))
    mlmodel = ct.convert(
        traced,
        inputs=[ct.TensorType(name="input_ids", shape=(1, SEQ), dtype=np.int32),
                ct.TensorType(name="attention_mask", shape=(1, SEQ), dtype=np.int32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        minimum_deployment_target=ct.target.iOS17,
        compute_precision=ct.precision.FLOAT16,
        convert_to="mlprogram",
    )
    config = ct.optimize.coreml.OptimizationConfig(
        global_config=ct.optimize.coreml.OpLinearQuantizerConfig(mode="linear_symmetric", weight_threshold=2048))
    mlmodel = ct.optimize.coreml.linear_quantize_weights(mlmodel, config=config)
    mlmodel.short_description = "all-MiniLM-L6-v2 sentence embeddings (mean pooled, L2-normalised), int8 weights"
    mlmodel.license = "Apache-2.0 (sentence-transformers/all-MiniLM-L6-v2)"
    mlmodel.version = revision

    os.makedirs(OUT, exist_ok=True)
    package = os.path.join(OUT, "MiniLM.mlpackage")
    if os.path.exists(package):
        shutil.rmtree(package)
    mlmodel.save(package)
    tok.save_pretrained("/tmp/minilm-tok")
    shutil.copy("/tmp/minilm-tok/vocab.txt", os.path.join(OUT, "minilm-vocab.txt"))

    # Check Core ML against PyTorch (prediction needs macOS).
    checks = []
    if platform.system() == "Darwin":
        for text in SAMPLES[:6]:
            ids, mask = encode(tok, text)
            with torch.no_grad():
                ref = model(torch.from_numpy(ids), torch.from_numpy(mask)).numpy()[0]
            got = mlmodel.predict({"input_ids": ids, "attention_mask": mask})["embedding"].reshape(-1)
            cos = float(np.dot(ref, got) / (np.linalg.norm(ref) * np.linalg.norm(got)))
            checks.append({"text": text, "cosine": round(cos, 5)})
            assert cos > 0.98, f"Core ML drifted from PyTorch ({cos:.4f}) on {text!r}"
        # Meaning check: a paraphrase must beat an unrelated sentence.
        def vec(text):
            i, m = encode(tok, text)
            return mlmodel.predict({"input_ids": i, "attention_mask": m})["embedding"].reshape(-1)
        q, para, other = vec("What did we decide about the launch?"), \
            vec("We agreed to ship the beta on Friday."), vec("I need to buy milk and eggs.")
        assert float(np.dot(q, para)) > float(np.dot(q, other)), "paraphrase did not rank first"

    size = sum(os.path.getsize(os.path.join(d, f)) for d, _, fs in os.walk(package) for f in fs)
    with open(os.path.join(OUT, "MiniLM.json"), "w") as fh:
        json.dump({"model": MODEL_ID, "revision": revision, "license": "Apache-2.0",
                   "sequenceLength": SEQ, "dimension": 384, "weights": "int8 linear symmetric",
                   "bytes": size, "coremltools": ct.__version__, "torch": torch.__version__,
                   "checks": checks}, fh, indent=2, ensure_ascii=False)
        fh.write("\n")

    # Golden token ids for the Swift WordPiece tokenizer tests (no padding, with [CLS]/[SEP]).
    os.makedirs(FIXTURES, exist_ok=True)
    golden = [{"text": t, "ids": tok(t, truncation=True, max_length=SEQ)["input_ids"]} for t in SAMPLES]
    long_text = " ".join(["the meeting about the quarterly budget went well"] * 40)
    golden.append({"text": long_text, "ids": tok(long_text, truncation=True, max_length=SEQ)["input_ids"]})
    with open(os.path.join(FIXTURES, "wordpiece-golden.json"), "w") as fh:
        json.dump(golden, fh, ensure_ascii=False, indent=1)
        fh.write("\n")
    print(f"MiniLM.mlpackage {size / 1e6:.1f} MB, revision {revision}, checks {checks}")


if __name__ == "__main__":
    main()
