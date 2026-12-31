#!/usr/bin/env bash
# Idempotent, non-interactive Ubuntu environment setup for Foundation Sunshine
# Web UI development and Linux CI checks.
#
# Note: The C++ host service and installer builds target Windows (MSYS2 UCRT64);
# see CMakePresets.json and .github/workflows/main.yml.
set -euo pipefail

repo_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$repo_root"

# Strip any non-interactive early-return guard from ~/.bashrc so non-interactive
# shells pick up PATH exports.
touch "$HOME/.bashrc"
sed -i '/case \$- in/,/esac/d' "$HOME/.bashrc" 2>/dev/null || true

mkdir -p "$HOME/.local/bin"

add_bashrc_export() {
  local line="$1"
  grep -qxF "$line" "$HOME/.bashrc" || printf '%s\n' "$line" >> "$HOME/.bashrc"
}

# 1. Node.js matching .node-version (via nvm when present)
node_version="$(tr -d '[:space:]' < "$repo_root/.node-version")"
current_node="$(node -v 2>/dev/null || true)"
node_bin_dir=""

if [[ "$current_node" != "v${node_version}" ]]; then
  nvm_dir="${NVM_DIR:-}"
  if [[ -z "$nvm_dir" ]]; then
    if [[ -s /opt/nvm/nvm.sh ]]; then
      nvm_dir=/opt/nvm
    elif [[ -s "$HOME/.nvm/nvm.sh" ]]; then
      nvm_dir="$HOME/.nvm"
    fi
  fi

  if [[ -n "$nvm_dir" && -s "$nvm_dir/nvm.sh" ]]; then
    export NVM_DIR="$nvm_dir"
    # nvm.sh is not compatible with `set -u`
    set +u
    # shellcheck source=/dev/null
    . "$NVM_DIR/nvm.sh"
    if ! nvm ls "$node_version" >/dev/null 2>&1; then
      nvm install "$node_version"
    fi
    nvm alias default "$node_version" >/dev/null
    nvm use "$node_version" >/dev/null
    set -u
    if [[ -d "$NVM_DIR/versions/node/v${node_version}/bin" ]]; then
      node_bin_dir="$NVM_DIR/versions/node/v${node_version}/bin"
      if [[ -w "$NVM_DIR" ]]; then
        ln -sfn "$NVM_DIR/versions/node/v${node_version}" "$NVM_DIR/current"
      fi
    fi
  fi
fi

if [[ -n "$node_bin_dir" ]]; then
  export PATH="${node_bin_dir}:$HOME/.local/bin:$PATH"
  add_bashrc_export "export PATH=\"${node_bin_dir}:\$HOME/.local/bin:\$PATH\""
else
  export PATH="$HOME/.local/bin:$PATH"
  add_bashrc_export 'export PATH="$HOME/.local/bin:$PATH"'
fi

actual_node="$(node -v 2>/dev/null || true)"
if [[ "$actual_node" != "v${node_version}" ]]; then
  echo "error: expected Node.js v${node_version} (from .node-version), found '${actual_node:-none}'" >&2
  exit 1
fi

# 2. Pinned sibling foundation-ui checkout (package.json: "file:../ds5-ui-m3e")
ui_sha="$(tr -d '[:space:]' < "$repo_root/scripts/ci/foundation-ui.sha")"
ui_dir="$(dirname "$repo_root")/ds5-ui-m3e"
if [[ ! -d "$ui_dir/.git" ]]; then
  git init -q "$ui_dir"
fi
if git -C "$ui_dir" remote get-url origin >/dev/null 2>&1; then
  git -C "$ui_dir" remote set-url origin https://github.com/AlkaidLab/foundation-ui
else
  git -C "$ui_dir" remote add origin https://github.com/AlkaidLab/foundation-ui
fi
if [[ "$(git -C "$ui_dir" rev-parse HEAD 2>/dev/null || true)" != "$ui_sha" ]]; then
  git -C "$ui_dir" fetch -q --depth 1 origin "$ui_sha"
  git -C "$ui_dir" -c advice.detachedHead=false checkout -q --detach FETCH_HEAD
fi
test "$(git -C "$ui_dir" rev-parse HEAD)" = "$ui_sha"

# 3. Install npm dependencies when node_modules is missing or lockfile changed
npm_ci_if_needed() {
  local dir="$1"
  local lock="$dir/package-lock.json"
  local stamp="$dir/node_modules/.env-setup-lock.sha256"
  local want
  want="$(sha256sum "$lock" | awk '{print $1}')"
  if [[ ! -d "$dir/node_modules" || "$(cat "$stamp" 2>/dev/null || true)" != "$want" ]]; then
    npm ci --prefix "$dir" --no-audit --no-fund
    printf '%s\n' "$want" > "$stamp"
  fi
}

npm_ci_if_needed "$ui_dir"
npm_ci_if_needed "$repo_root"

# 4. Python dependencies for CI & maintenance scripts
if ! python3 -c "import yaml, babel; assert babel.__version__ == '2.18.0'" >/dev/null 2>&1; then
  python3 -m pip install --quiet PyYAML "Babel==2.18.0"
fi

if ! command -v clang-format >/dev/null 2>&1; then
  sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq clang-format
fi

# 5. Pinned actionlint + shellcheck for .github/workflows validation
ACTIONLINT_VERSION="1.7.12"
ACTIONLINT_SHA256="8aca8db96f1b94770f1b0d72b6dddcb1ebb8123cb3712530b08cc387b349a3d8"
if [[ "$(uname -s)" == "Linux" && "$(uname -m)" == "x86_64" ]]; then
  if ! "$HOME/.local/bin/actionlint" -version 2>/dev/null | head -n1 | grep -qx "$ACTIONLINT_VERSION"; then
    tmp="$(mktemp -d)"
    trap 'rm -rf "$tmp"' EXIT
    curl -fsSL -o "$tmp/actionlint.tgz" "https://github.com/rhysd/actionlint/releases/download/v${ACTIONLINT_VERSION}/actionlint_${ACTIONLINT_VERSION}_linux_amd64.tar.gz"
    echo "${ACTIONLINT_SHA256}  $tmp/actionlint.tgz" | sha256sum -c -
    tar -xzf "$tmp/actionlint.tgz" -C "$tmp" actionlint
    install -m 0755 "$tmp/actionlint" "$HOME/.local/bin/actionlint"
  fi
fi

if ! command -v shellcheck >/dev/null 2>&1; then
  sudo DEBIAN_FRONTEND=noninteractive apt-get update -qq
  sudo DEBIAN_FRONTEND=noninteractive apt-get install -y -qq shellcheck
fi
