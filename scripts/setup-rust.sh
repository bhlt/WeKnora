#!/bin/bash
# 安装 Rust 工具链并配置 Cargo crates 镜像（用于 Docker 构建阶段）。
#
# 依次尝试多个镜像源下载 rustup-init 和工具链，避免单一源不可达导致构建失败；
# 安装完成后探测可用的 Cargo sparse 镜像并写入 $CARGO_HOME/config.toml。
set -euo pipefail

cargo_home="${CARGO_HOME:-/usr/local/cargo}"
rustup_home="${RUSTUP_HOME:-/usr/local/rustup}"
export CARGO_HOME="$cargo_home"
export RUSTUP_HOME="$rustup_home"

case "$(uname -m)" in
  x86_64|amd64)  rust_arch="x86_64" ;;
  aarch64|arm64) rust_arch="aarch64" ;;
  armv7l|arm)    rust_arch="armv7" ;;
  *)
    echo "error: unsupported architecture for rustup: $(uname -m)" >&2
    exit 1
    ;;
esac

target="${rust_arch}-unknown-linux-gnu"

# 每项为 "RUSTUP_DIST_SERVER RUSTUP_UPDATE_ROOT"
candidates=()
if [ -n "${RUSTUP_DIST_SERVER:-}" ] && [ -n "${RUSTUP_UPDATE_ROOT:-}" ]; then
  candidates+=("${RUSTUP_DIST_SERVER} ${RUSTUP_UPDATE_ROOT}")
fi
candidates+=(
  "https://rsproxy.cn https://rsproxy.cn/rustup"
  "https://mirrors.tuna.tsinghua.edu.cn/rustup https://mirrors.tuna.tsinghua.edu.cn/rustup/rustup"
  "https://mirrors.ustc.edu.cn/rust-static https://mirrors.ustc.edu.cn/rust-static/rustup"
  "https://static.rust-lang.org https://static.rust-lang.org/rustup"
)

installed=0
for entry in "${candidates[@]}"; do
  read -r dist update_root <<< "$entry"
  init_url="${update_root%/}/dist/${target}/rustup-init"
  echo "Trying rustup mirror: $init_url"
  if ! curl -fSL --http1.1 --connect-timeout 10 --max-time 180 --retry 2 --retry-delay 2 \
      -o /tmp/rustup-init "$init_url"; then
    echo "warning: failed to download rustup-init from $init_url" >&2
    continue
  fi
  chmod +x /tmp/rustup-init
  if env RUSTUP_DIST_SERVER="$dist" RUSTUP_UPDATE_ROOT="$update_root" \
      /tmp/rustup-init -y --profile minimal --default-toolchain stable; then
    if [ -x "$cargo_home/bin/cargo" ]; then
      installed=1
      echo "Rust installed from $dist"
      break
    fi
  fi
  echo "warning: rust install via $dist failed, trying next mirror" >&2
done
rm -f /tmp/rustup-init

if [ "$installed" != "1" ]; then
  echo "error: unable to install Rust from any configured mirror" >&2
  exit 1
fi

export PATH="$cargo_home/bin:$PATH"
cargo --version
rustc --version

# 配置 Cargo crates 镜像：优先使用传入的 CARGO_REGISTRY_MIRROR，否则依次探测
cargo_candidates=()
if [ -n "${CARGO_REGISTRY_MIRROR:-}" ]; then
  cargo_candidates+=("${CARGO_REGISTRY_MIRROR%/}")
fi
cargo_candidates+=(
  "https://rsproxy.cn/index"
  "https://mirrors.ustc.edu.cn/crates.io-index"
  "https://mirrors.tuna.tsinghua.edu.cn/crates.io-index"
)

mkdir -p "$cargo_home"
for idx in "${cargo_candidates[@]}"; do
  idx="${idx%/}"
  if curl -fsSL --connect-timeout 10 --max-time 15 -o /dev/null "${idx}/config.json"; then
    cat > "$cargo_home/config.toml" <<EOF
[source.crates-io]
replace-with = "mirror"

[source.mirror]
registry = "sparse+${idx}/"
EOF
    echo "Cargo mirror: sparse+${idx}/"
    break
  fi
done
