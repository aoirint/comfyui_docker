# Updating ComfyUI

This document describes the repeatable process for updating the ComfyUI version
used by this Docker image and verifying that the resulting image starts
correctly.

Use this procedure for routine ComfyUI updates, dependency lockfile refreshes,
and Docker image validation.

## Scope

The update normally touches these files:

- `Dockerfile`
- `pyproject.toml`
- `uv.lock`
- `CHANGELOG.md`

The repository uses `pyproject.toml` as the local dependency declaration, but
the source of truth for ComfyUI runtime dependencies is the upstream
`requirements.txt` at the selected ComfyUI commit.

## Prerequisites

Install or make available:

- Git
- Docker Engine with BuildKit
- `uv`
- `hadolint`

The validation commands below assume the image name `comfyui:cooldown-test`.
Use another temporary tag if that tag is already meaningful in your local
environment.

## 1. Select the version

List upstream version tags:

```shell
git ls-remote --tags https://github.com/Comfy-Org/ComfyUI.git 'refs/tags/v*'
```

For a candidate tag, fetch the exact commit and release date:

```shell
git clone --filter=blob:none --no-checkout https://github.com/Comfy-Org/ComfyUI.git /tmp/comfyui-upstream
git -C /tmp/comfyui-upstream fetch --tags origin
git -C /tmp/comfyui-upstream show --no-patch --format='%H %ci %s' vX.Y.Z
```

Wait at least seven days after the upstream release timestamp or tag commit
timestamp before selecting a ComfyUI release.

Record the selected commit SHA. Prefer the tag commit for released versions
instead of a branch name.

## 2. Read upstream requirements

Print the upstream requirements for the selected version:

```shell
git -C /tmp/comfyui-upstream show vX.Y.Z:requirements.txt
```

Update `pyproject.toml` so its `[project].dependencies` match the upstream
`requirements.txt`.

Keep the comment above the first dependency pointed at the exact upstream
commit, for example:

```toml
# https://github.com/Comfy-Org/ComfyUI/blob/<commit-sha>/requirements.txt
```

When translating requirements:

- Keep pinned versions exactly pinned.
- Keep lower bounds and compatible-release specifiers as upstream writes them.
- Include the dependencies listed under upstream comments such as
  `#non essential dependencies` when this image currently includes them.
- Preserve local package source settings such as the PyTorch CUDA index unless
  the update intentionally changes the CUDA or PyTorch packaging strategy.

## 3. Update the Dockerfile

Set `COMFYUI_COMMIT` to the selected upstream commit:

```dockerfile
ARG COMFYUI_COMMIT=<commit-sha>
```

Keep base images pinned by digest:

```dockerfile
ARG CUDA_RUNTIME_IMAGE=nvidia/cuda:<tag>@sha256:<digest>
ARG UV_IMAGE=ghcr.io/astral-sh/uv:<tag>@sha256:<digest>
```

To refresh a base image digest, inspect the image:

```shell
docker buildx imagetools inspect nvidia/cuda:<tag>
docker buildx imagetools inspect ghcr.io/astral-sh/uv:<tag>
```

Use the multi-architecture index digest unless the image is intentionally
limited to one platform.

The builder and runtime resolve Ubuntu packages from `UBUNTU_SNAPSHOT` in the
Dockerfile, using the signed [Ubuntu Snapshot Service][ubuntu-snapshot].
When advancing it, choose a timestamp at least seven days old. Review the
resolved package versions and Ubuntu security notices before building, then
confirm the installed versions with `dpkg-query -W` in both image stages.
The APT installs use only Ubuntu's snapshot. The pinned CUDA image supplies
CUDA and cuDNN.

[ubuntu-snapshot]: https://snapshot.ubuntu.com/

ComfyUI stores its local database outside the model and output directories by
default. This image keeps runtime data under `/data`, so the entrypoint should
continue to pass:

```shell
--database-url sqlite:////data/user/comfyui.db
```

Also ensure `/data/user` is created and owned by the runtime user.
Enable the assets system with `--enable-assets` to exercise this database.

## 4. Refresh `uv.lock`

Run lockfile resolution from the repository root or the update worktree:

```shell
uv lock --upgrade
```

The repository configures:

```toml
[tool.uv]
exclude-newer = "P7D"
```

Keep that setting enabled. It prevents newly published packages from being
selected before the cooldown window has passed.

After the lockfile update, verify it is consistent:

```shell
uv lock --check
```

Review the resolver output and `uv.lock` diff for unexpected package upgrades.
If a package appears newer than the cooldown policy should allow, stop and
investigate before building the image.

## 5. Run static checks

Run Dockerfile linting:

```shell
hadolint Dockerfile
```

Run Docker's build checks:

```shell
docker build --check .
```

Both commands should complete without warnings for routine updates.

The Dockerfile suppresses `DL3008` for the two snapshot-backed installation blocks.
If hadolint reports `DL3003` or `SC2164` around a `cd`, prefer `git -C` or `WORKDIR`
instead of changing directories inside a shell block.

## 6. Build the image

Build the image:

```shell
docker build --progress=plain -t comfyui:cooldown-test .
```

The first build after a dependency update can take several minutes because the
CUDA, PyTorch, and ComfyUI workflow-template wheels are large.

If the build fails while pulling `ghcr.io/astral-sh/uv`, check local Docker
authentication state first. The image may still be publicly readable even when
an expired local credential causes Docker to fail.

## 7. Run smoke tests

Check that core Python packages import:

```shell
docker run --rm --entrypoint python comfyui:cooldown-test -c \
  'import torch, torchvision; print(torch.__version__); print(torchvision.__version__)'
```

Start ComfyUI in CPU mode with the assets system enabled. Do not mount an
existing data directory: the test uses a fresh database inside the disposable
container.

```shell
docker run --rm -d \
  --name comfyui-cooldown-test \
  -p 127.0.0.1:18188:8188 \
  comfyui:cooldown-test \
  --cpu --enable-assets
```

Wait for the frontend route and API to respond:

```shell
for i in $(seq 1 60); do
  if curl -fsS --max-time 5 -o /dev/null http://127.0.0.1:18188/; then
    echo ready
    break
  fi
  sleep 2
done

curl -fsS --max-time 5 http://127.0.0.1:18188/system_stats
curl -fsS --max-time 5 "http://127.0.0.1:18188/api/assets?limit=1"
docker logs --tail 140 comfyui-cooldown-test
```

Confirm:

- `/` returns HTTP 200.
- `/system_stats` reports the selected ComfyUI version.
- `required_frontend_version` matches the upstream frontend package version.
- `installed_templates_version` matches the upstream workflow templates version.
- The log reaches `Starting server`.
- The assets request returns HTTP 200 and a JSON asset list. The frontend can
  start even when the asset database is unavailable, so check this response
  separately.
- The log shows no database initialization or migration errors.

Stop the test container after validation:

```shell
docker stop comfyui-cooldown-test
```

## 8. Record the update

Review the diff:

```shell
git diff --stat
git diff --check
git diff -- Dockerfile pyproject.toml CHANGELOG.md
```

Update `CHANGELOG.md` under `Unreleased` with maintainer-facing notes. Include:

- The target ComfyUI version.
- Any base image digest updates.
- Any persistence, entrypoint, or runtime behavior changes.
- Any noteworthy validation result or limitation.

## 9. Commit

Commit the completed update after the checks pass:

```shell
git add CHANGELOG.md Dockerfile pyproject.toml uv.lock
# If this procedure changed, also stage docs/update-comfyui.md.
git commit -m "build: update ComfyUI to vX.Y.Z"
```

If an AI coding agent materially authored the change, include the repository's
expected co-author trailer.

## Troubleshooting

### Database initialization fails

If the log contains `Failed to initialize database` and the server still starts,
verify the entrypoint includes:

```shell
--database-url sqlite:////data/user/comfyui.db
```

Also verify `/data/user` exists and is owned by the runtime UID/GID.

### The first curl fails with connection reset

This can happen while ComfyUI is still starting. Continue polling until the
server is ready or until the retry loop times out.

### Docker build takes a long time at `exporting layers`

This is expected for full CUDA/PyTorch images. The final virtual environment
layer is large.

### The smoke test runs without GPU

The documented smoke test intentionally uses `--cpu` so it can run on machines
without NVIDIA runtime access. A separate GPU test can be run with:

```shell
docker run --gpus all --rm --init -it \
  -v "./data:/data" \
  -p "127.0.0.1:8188:8188/tcp" \
  comfyui:cooldown-test
```

Use the GPU test when validating CUDA hardware compatibility or runtime
configuration changes.
