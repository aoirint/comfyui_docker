# syntax=docker/dockerfile:1

ARG CUDA_RUNTIME_IMAGE=nvidia/cuda:13.3.1-cudnn-runtime-ubuntu24.04@sha256:2c9730db1d78ce3a7503a2f4ff2d64add3e7d1a47d57da504376192dda335242
ARG UV_IMAGE=ghcr.io/astral-sh/uv:0.13.1@sha256:4a1f3666816dafadd20ceb71eac9a7d56d7ef30279f7d64048519ab901ada336
ARG PYTHON_VERSION=3.12.15
# Maintainer-approved cooldown exception for this snapshot to retain security fixes.
ARG UBUNTU_SNAPSHOT=20261126T000000Z
ARG COMFYUI_REPO=https://github.com/Comfy-Org/ComfyUI.git
ARG COMFYUI_COMMIT=a277b5bf213e8a44fa34817b7770b54f86ef4cea

FROM ${UV_IMAGE} AS uv

FROM ${CUDA_RUNTIME_IMAGE} AS ubuntu-snapshot
ARG UBUNTU_SNAPSHOT
RUN <<SH
    set -eu
    mkdir -p /snapshot
    # Historical archives retain signed metadata after its original expiry.
    sed -E \
        -e "s@^URIs: .*@URIs: https://snapshot.ubuntu.com/ubuntu/${UBUNTU_SNAPSHOT}/@" \
        -e '/^Suites: /s/ noble-backports//' \
        -e 's/^Components: .*/Components: main universe/' \
        -e '/^URIs: /a Check-Valid-Until: no' \
        /etc/apt/sources.list.d/ubuntu.sources > /snapshot/ubuntu.sources
    printf '%s\n' \
        'Dir::Etc::sourcelist "/run/ubuntu-snapshot/ubuntu.sources";' \
        'Dir::Etc::sourceparts "-";' > /snapshot/apt.conf
SH

FROM ${CUDA_RUNTIME_IMAGE} AS builder

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ARG PYTHON_VERSION
ARG COMFYUI_REPO
ARG COMFYUI_COMMIT

ENV DEBIAN_FRONTEND=noninteractive \
    UV_NO_PROGRESS=1 \
    UV_LINK_MODE=copy \
    UV_CACHE_DIR=/root/.cache/uv \
    UV_PYTHON_INSTALL_DIR=/opt/python \
    UV_PROJECT_ENVIRONMENT=/opt/python-venv \
    PATH=/opt/python-venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin

# Ubuntu dependencies are pinned by the signed archive snapshot.
# hadolint ignore=DL3008
RUN --mount=type=bind,from=ubuntu-snapshot,source=/snapshot,target=/run/ubuntu-snapshot \
    --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked <<'SH'
    apt-get -c /run/ubuntu-snapshot/apt.conf update --error-on=any

    apt-get -c /run/ubuntu-snapshot/apt.conf install -y --no-install-recommends \
        ca-certificates \
        ffmpeg \
        git \
        libgl1 \
        libglib2.0-0t64 \
        libsm6 \
        libxext6 \
        libxrender1
SH

COPY --from=uv /uv /usr/local/bin/uv

WORKDIR /opt/app

COPY pyproject.toml uv.lock ./

RUN --mount=type=cache,target=/root/.cache/uv,sharing=locked <<SH
    uv python install "${PYTHON_VERSION}"
    uv sync --frozen --no-dev --no-install-project --python "${PYTHON_VERSION}"
SH

RUN <<SH
    git clone "${COMFYUI_REPO}" /opt/ComfyUI
    git -C /opt/ComfyUI checkout --detach "${COMFYUI_COMMIT}"
SH


FROM ${CUDA_RUNTIME_IMAGE} AS runtime

SHELL ["/bin/bash", "-euo", "pipefail", "-c"]

ENV DEBIAN_FRONTEND=noninteractive \
    UV_PYTHON_INSTALL_DIR=/opt/python \
    UV_PROJECT_ENVIRONMENT=/opt/python-venv \
    PATH=/opt/python-venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    COMFYUI_HOME=/opt/ComfyUI

# Ubuntu dependencies are pinned by the signed archive snapshot.
# hadolint ignore=DL3008
RUN --mount=type=bind,from=ubuntu-snapshot,source=/snapshot,target=/run/ubuntu-snapshot \
    --mount=type=cache,target=/var/cache/apt,sharing=locked \
    --mount=type=cache,target=/var/lib/apt/lists,sharing=locked <<'SH'
    apt-get -c /run/ubuntu-snapshot/apt.conf update --error-on=any

    apt-get -c /run/ubuntu-snapshot/apt.conf install -y --no-install-recommends \
        ca-certificates \
        ffmpeg \
        libgl1 \
        libglib2.0-0t64 \
        libsm6 \
        libxext6 \
        libxrender1
SH

COPY --from=builder /usr/local/bin/uv /usr/local/bin/uv
COPY --from=builder /opt/python /opt/python
COPY --from=builder /opt/python-venv /opt/python-venv
COPY --from=builder /opt/ComfyUI /opt/ComfyUI

RUN <<'SH'
    groupadd -o -g 1000 comfy
    useradd -m -o -u 1000 -g 1000 -g comfy -s /bin/bash comfy

    mkdir -p \
        /data/input \
        /data/output \
        /data/models/checkpoints \
        /data/models/controlnet \
        /data/models/loras \
        /data/custom_nodes \
        /data/user
    chown -R comfy:comfy /data /opt/ComfyUI
SH

WORKDIR /opt/ComfyUI

USER 1000:1000

EXPOSE 8188

ENTRYPOINT ["python", "main.py", "--listen", "0.0.0.0", "--base-directory", "/data", "--database-url", "sqlite:////data/user/comfyui.db"]
