#!/usr/bin/env bash
# 将站点认证解锁补丁叠加到一个上游 MoviePilot 源码检出目录上。
#
# 用法: scripts/apply_patch.sh [上游检出根目录]   (默认当前目录)
#
# 做三件事，均幂等：
#   1) 复制自愈补丁模块 _sites_unlock.py 到 app/helper/
#   2) 确保 app/helper/__init__.py 在包导入时调用 _sites_unlock.install()
#      （保留上游 __init__.py 原有内容，仅在缺失时追加我们的调用）
#   3) 给上游 docker/Dockerfile 的系统包清单补上 libatomic1：
#      Playwright 1.65+ 内置 Node.js 26，运行需要 libatomic.so.1，
#      而上游基于 python:*-slim 的镜像默认没有它，导致构建时
#      `playwright install-deps chromium` 以 exit code 127 失败
#      （驱动进程起不来，还没机会自己安装系统依赖）。
#      prepare_package 同时是 final 阶段的基础，运行时也需要这个库。
set -euo pipefail

ROOT="${1:-.}"
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
HELPER="$ROOT/app/helper"

if [ ! -d "$HELPER" ]; then
  echo "ERROR: $HELPER 不存在——参数应为上游 MoviePilot 源码检出根目录" >&2
  exit 1
fi

# 1) 放入自愈补丁模块
cp -f "$SCRIPT_DIR/../patch/app/helper/_sites_unlock.py" "$HELPER/_sites_unlock.py"

# 2) 在包 __init__ 中挂载调用（追加式，保留上游内容）
INIT="$HELPER/__init__.py"
touch "$INIT"
MARKER="_sites_unlock.install()"
if ! grep -qF "$MARKER" "$INIT"; then
  cat >> "$INIT" <<'PY'

# 站点认证解锁补丁（本地自用 / 学习研究）：包导入时就地修补编译扩展 sites.*.so，
# 使其内部 get_auth_level 恒返回等级 2，解锁站点搜索/索引。必须早于编译模块
# app.helper.sites 首次加载执行（包 __init__ 先于子模块导入）。自愈、幂等、失败安全。
from app.helper import _sites_unlock  # noqa: E402
_sites_unlock.install()
PY
  echo "apply_patch: __init__.py 已挂载补丁调用"
else
  echo "apply_patch: __init__.py 已包含补丁调用，跳过"
fi

# 3) 给上游 Dockerfile 的 apt 安装清单补 libatomic1（锚点：libjemalloc2 一行）
DOCKERFILE="$ROOT/docker/Dockerfile"
if [ ! -f "$DOCKERFILE" ]; then
  echo "ERROR: $DOCKERFILE 不存在——无法补 libatomic1" >&2
  exit 1
fi
if grep -q 'libatomic1' "$DOCKERFILE"; then
  echo "apply_patch: Dockerfile 已包含 libatomic1，跳过"
else
  sed -i '/^[[:space:]]*libjemalloc2[[:space:]]*\\$/a\    libatomic1 \\' "$DOCKERFILE"
  if grep -q 'libatomic1' "$DOCKERFILE"; then
    echo "apply_patch: Dockerfile 已补上 libatomic1"
  else
    echo "ERROR: 未能在 Dockerfile 中找到 libjemalloc2 锚点行，libatomic1 未补上" >&2
    echo "       上游 Dockerfile 结构可能已变化，请人工检查 $DOCKERFILE" >&2
    exit 1
  fi
fi

echo "apply_patch: 补丁已应用到 $ROOT"
