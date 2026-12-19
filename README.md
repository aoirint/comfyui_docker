# ComfyUI in Docker

- <https://github.com/Comfy-Org/ComfyUI>

## Documentation

- [Run ComfyUI in Docker](docs/guides/run-comfyui.md)
- [Documentation index](docs/README.md)

## License

This repository's Dockerfile, documentation, and project-specific files are
licensed under the MIT License. See [LICENSE](LICENSE).

The published Docker image bundles
[Comfy-Org/ComfyUI](https://github.com/Comfy-Org/ComfyUI) at the commit
specified by `COMFYUI_COMMIT` in the Dockerfile. ComfyUI is licensed under the
GNU General Public License v3.0. It uses the NVIDIA CUDA runtime image specified
by `CUDA_RUNTIME_IMAGE`, which is distributed under the
[NVIDIA Deep Learning Container License](https://developer.nvidia.com/ngc/nvidia-deep-learning-container-license).
See [THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) for details.
