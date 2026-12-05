# vllm-cpp

CFFI + native overlays for [`localai-org/vllm.cpp`](https://github.com/localai-org/vllm.cpp) (`libvllm`, C ABI `VLLM_ABI_VERSION` 30, upstream pinned at 2a2059c). Not the LLM protocol.

Carried upstream fixes live in `patches/*.patch`; the build scripts apply them after checking out the pin. Each header names its upstream PR and says when to drop it. 0.2.4: [vllm.cpp#3363](https://github.com/localai-org/vllm.cpp/pull/3363), eos/bos from `tokenizer_config.json`, so a Qwen tool-call turn stops after its call.

| Overlay | Build | Default device |
|---------|-------|----------------|
| `linux/amd64` | **CUDA** (`-DVLLM_CPP_CUDA=ON`, archs `80;86;89;90a`) | `:cuda` |
| `linux/arm64` | CPU | `:auto` |
| `darwin/arm64` | Metal `AUTO` | `:auto` |
| `windows/amd64` | CPU (MSVC 2022 `/MT`) | `:auto` |

`arrange-native-artifacts` keys **os-arch only**, so the published linux/amd64 overlay **is** the CUDA build. CPU on linux/amd64 is local-only (`VLLM_CPP_FLAVOR=cpu` → `lib/linux-amd64-cpu/`). linux/arm64 published overlay is CPU (`lib/linux-arm64/`). MLX is local-only (`VLLM_CPP_FLAVOR=mlx` → `lib/darwin-arm64-mlx/`). No second OCI platform, no `:release "cuda"`.

User-mode CUDA runtime (`libcudart` / `libcublas` / `libcublasLt`) is staged next to `libvllm` with `RPATH=$ORIGIN`. The NVIDIA **driver** (`libcuda`) is never shipped — the host must provide it. No `LD_LIBRARY_PATH`.

`:device :cuda` fails if the loaded `libvllm` was built without CUDA (ABI v14, no silent CPU fallback). `default-device` is `:cuda` on linux/amd64 unless `VLLM_CPP_FLAVOR=cpu` or `VLLM_DEVICE` overrides.

```lisp
(asdf:load-system "vllm-cpp")
(vllm-cpp:vllm-available-p)   ; NIL until libvllm is on the overlay / VLLM_CPP_NATIVE
(vllm-cpp:default-device)     ; :cuda on linux/amd64, :auto elsewhere
(let ((e (vllm-cpp:load-engine :model-path "/models/qwen")))
  (unwind-protect
       (vllm-cpp:complete e "ping" :max-tokens 32 :temperature 0)
    (vllm-cpp:free-engine e)))
```

`load-engine` sizes the KV pool with `:num-blocks` (exact; one block is the null block) or `:kv-cache-memory-bytes`; with neither it is 256 blocks of `:block-size` 32, 8192 tokens, so a longer `:max-model-len` needs one of them (0.2.3, #20). Also `:kv-cache-dtype` ("auto" | "fp8"), `:enable-prefix-caching` (:default | :on | :off) and `:max-num-batched-tokens`.

Chat is engine-side (`vllm_chat` — OpenAI `/v1/chat/completions` JSON in/out).
`vllm-cpp:embed` is the pooling/`vllm_embed` entry (text engines refuse).
llm-protocol lives in [`llm-backend-vllm-cpp`](https://github.com/egao1980/llm-backend-vllm-cpp).

Build: `./scripts/build-vllm.sh` (`VLLM_CPP_FLAVOR=cuda|cpu|mlx`, `VLLM_CPP_REF`, `MLX_ROOT`, `VLLM_CPP_CUDA_ARCHITECTURES`). Linux default flavor is `cuda` and requires `nvcc`. Windows: `pwsh -File scripts/build-vllm.ps1` (VS 2022 x64, static CRT, no CUDA — upstream Windows CUDA is still pending; if it ships it becomes this overlay).

## License

Lisp / this repo: MIT. Vendored `include/vllm.h` + `libvllm`: Apache-2.0 ([NOTICE](NOTICE)).
