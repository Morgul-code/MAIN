# M6 local image generation — experimental, text-to-image only

## Scope

MAIN's separate image preview supports one explicit local operation: **FLUX.2 Klein 4B Q4**, 512×512, 4 steps, one seeded PNG. No account/token, paid API, inference gateway, model-assisted prompt rewrite, remote download, editing, batch, LoRA, custom flags, arbitrary executable, or chat-memory access. The result remains in memory until the owner uses the Save dialog; temporary files are removed only from the job-specific directory. CPU/GPU speed, actual output quality, availability of the macOS sandbox and real generation have not been verified by the cloud build.

## Exact sources (verified metadata 26.12.2026)

- MFLUX 0.25.0, MIT: [signed release tag v.0.25.0](https://github.com/mflux-community/mflux/releases/tag/v.0.25.0), [PyPI distribution](https://pypi.org/project/mflux/0.25.0/). Wheel SHA-256: `7a24a0abcb9b89021f2698d4f67e9592a2a2615ede82647e9a0e11880228abf6`.
- Original model [Black Forest Labs FLUX.2 Klein 4B](https://huggingface.co/black-forest-labs/FLUX.2-klein-4B), Apache-2.0. MFLUX-community conversion, pinned repository `mflux-community/flux2-klein-4b-mflux-q4`, revision `794cd159538149ad9830848508c31f0ea7088e58`. [Model card](https://huggingface.co/mflux-community/flux2-klein-4b-mflux-q4); [exact revision API metadata](https://huggingface.co/api/models/mflux-community/flux2-klein-4b-mflux-q4/revision/794cd159538149ad9830848508c31f0ea7088e58?blobs=true). About 4.61 GB of local weights. Swift pins the public metadata sizes and LFS SHA-256 / Git blob hashes for all 11 required files. No third-party mirror or `main` branch.
- CLI sources at the **pinned release**: [`flux2_generate.py`](https://github.com/mflux-community/mflux/blob/v.0.25.0/src/mflux/models/flux2/cli/flux2_generate.py), [`parsers.py`](https://github.com/mflux-community/mflux/blob/v.0.25.0/src/mflux/cli/parser/parsers.py), [`prompt_util.py`](https://github.com/mflux-community/mflux/blob/v.0.25.0/src/mflux/utils/prompt_util.py), [`common/README.md`](https://github.com/mflux-community/mflux/blob/v.0.25.0/src/mflux/models/common/README.md). Local `--model`, exact `--base-model`, 4 steps/512×512, `--prompt -` (stdin), `--low-ram`, `--no-exif` and `--output` are implemented there. The prequantized checkpoint requires no further `--quantize` parameter.

## Optional preparation on the owner's Mac (manual, not performed by MAIN)

Only for eligible users who choose to download these public weights and software. Allow enough disk space for the 4.61GB weights, Python packages, and temporary staging (suggest at least 15 GB free). Use a Mac with Apple Silicon and the **Python.org Python 3.13 framework** installed manually in `/Library/Frameworks/Python.framework/Versions/3.13`. Do not change the existing MAIN Python/LLM configuration. **Do not run this as a background or automatic installer.** Review the source and licenses first. Run from the MAIN repository; if the directory already exists, inspect it instead of overwriting it.

```bash
ROOT="$HOME/Library/Application Support/MAIN/ImagePreview-v1"
PYTHON="/Library/Frameworks/Python.framework/Versions/3.13/bin/python3.13"
mkdir -p "$ROOT"
cd "$ROOT"
# Download the exact pinned wheel from PyPI, manually. Do not execute it before checking its SHA.
curl -fL 'https://files.pythonhosted.org/packages/da/ac/f6265457e4c493a9b2fd9ee7d9cc4abef0613bc6f868d5624a91ac2f4ede/mflux-0.25.0-py3-none-any.whl' -o mflux-0.25.0-py3-none-any.whl
shasum -a 256 mflux-0.25.0-py3-none-any.whl
# STOP unless the digest equals exactly: 7a24a0abcb9b89021f2698d4f67e9592a2a2615ede82647e9a0e11880228abf6
"$PYTHON" -m venv --copies "$ROOT/runtime"
"$ROOT/runtime/bin/python3.13" -m pip install "$ROOT/mflux-0.25.0-py3-none-any.whl"
"$ROOT/runtime/bin/python3.13" -m pip freeze > "$ROOT/runtime-installed.txt"
# This separate manual download is the public checkpoint, not an inference call.
"$ROOT/runtime/bin/hf" download mflux-community/flux2-klein-4b-mflux-q4 \
  --revision 794cd159538149ad9830848508c31f0ea7088e58 --local-dir "$ROOT/staging"
mkdir "$ROOT/model"
# Copy the four exact component folders to exclude the Hugging Face downloader cache.
cp -R "$ROOT/staging/text_encoder" "$ROOT/staging/tokenizer" "$ROOT/staging/transformer" "$ROOT/staging/vae" "$ROOT/model/"
```

Return to the MAIN repository and run (only after the preparation has finished):

```bash
/Library/Frameworks/Python.framework/Versions/3.13/bin/python3.13 scripts/seal_local_image_runtime.py \
  --wheel "$HOME/Library/Application Support/MAIN/ImagePreview-v1/mflux-0.25.0-py3-none-any.whl"
```

The seal script **does not execute, download or install anything**. It hashes every regular installed runtime file, validates the wheel SHA, expected package metadata and Python configuration, and writes a new seal exclusively once. Symlinked runtime files are rejected. The seal is a local trusted-preparation integrity baseline, not a third-party code-signing certificate or proof of authenticity of every dependency; the owner is responsible for a trusted Python/pip installation. Keep the installation unchanged; do not re-seal changed code without reviewing its origin. Never share the seal or private paths. The original weights' hashes are independently embedded in MAIN.

## Execution boundaries

1. Button click starts an integrity verification off the UI thread; all required model files and the **entire recorded runtime** are checked again, no automatic repair. It may take time to hash several GB.
2. MAIN creates one UUID job directory with mode `0700`. `Process` runs only the fixed `/usr/bin/sandbox-exec` plus the sealed Python interpreter, first a fixed loopback negative probe, then the pinned MFLUX CLI module. No shell, user-supplied path, executable, interpreter code or flags. `HF_HUB_OFFLINE`, `TRANSFORMERS_OFFLINE`, no telemetry and an empty job-specific cache; no inherited token, proxy, Python path, or user home environment. Prompt is passed only through stdin; no stdout/stderr logs or EXIF.
3. The sandbox profile denies direct network, additional process launches, writes outside the job and home-directory data reads outside the prepared folders. A fixed Python probe (IPv4+IPv6 loopback connect with no payload) requires `EPERM` or `EACCES` for both. If unavailable, invalid, or blocking is not proven the renderer is **not** launched. `sandbox-exec` is a deprecated macOS facility; unsupported systems may reject it. No unsandboxed fallback. The probe tests direct socket denial, not a claim of complete formal system isolation against a deliberately malicious runtime or indirect OS IPC. The sealed trusted runtime is necessary too. No real network request is required by this path.
4. A single child runs for at most 10 minutes, can be cancelled, and is terminated before the temporary job is removed. No automatic retries. Check PNG signature, complete decodable single image, exact 512×512 dimensions, max 8 MiB. Re-encode pixels without metadata. Unexpected output is discarded even after successful process exit. Save dialog lets the user choose a destination; no silent publication or permanent output.
5. MFLUX may still expect additional local assets or macOS GPU services and fail under this restrictive profile. That is a blocked preview, not permission to download or loosen isolation automatically. First native trial should use synthetic prompt and test on a Mac with owner-prepared files; measure memory, time and visual result honestly. Keep one local heavy model at a time; don't start simultaneous LLM inference. This code has not invoked an actual model.
