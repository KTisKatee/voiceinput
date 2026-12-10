#!/usr/bin/env python3
"""Build download manifest from checked-in file hashes."""
import json
from pathlib import Path
import sys

repo, model, output = Path(sys.argv[1]), sys.argv[2], Path(sys.argv[3])
repos = {
    "Qwen3-ASR-1.7B-MLX-8bit": "Qwen3-ASR-1.7B-8bit",
    "Qwen3-ASR-0.6B-MLX-8bit": "Qwen3-ASR-0.6B-8bit",
}
commits = {
    "Qwen3-ASR-1.7B-MLX-8bit": "a8379a2e2f9e313c9292cdf1af4055ab56d50d55",
    "Qwen3-ASR-0.6B-MLX-8bit": "89e96d92ba34aca20b3e29fb10cc284097d1219f",
}
name = repos[model]
files = [item for item in json.loads((repo / "vendor" / f"{model}.files.json").read_text())
         if not item["name"].lower().endswith(".md")]
# ModelScope has no immutable revision, but is fastest for these buyers. A changed
# file fails SHA-256 and falls through to the two commit-pinned mirrors below.
sources = [
    f"https://www.modelscope.cn/models/mlx-community/{name}/resolve/master/",
    f"https://hf-mirror.com/mlx-community/{name}/resolve/{commits[model]}/",
    f"https://huggingface.co/mlx-community/{name}/resolve/{commits[model]}/",
]
output.write_text(json.dumps({"model": model, "files": files, "sources": sources}, indent=2) + "\n")
