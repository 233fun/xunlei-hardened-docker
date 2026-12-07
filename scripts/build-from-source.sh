#!/usr/bin/env bash
# build-from-source.sh — 从上游源码构建可追溯的干净镜像
#
# 可信根 = 上游 GitHub 源码，不经过任何第三方构建产物。
# 脚本使用上游仓库自带的 Dockerfile 构建（源码干净，产物即干净），
# 构建完成后自动调用 audit-image.sh 做自检。
#
# 用法:
#   ./build-from-source.sh                        # 默认 ref
#   ./build-from-source.sh --ref v3.20.2          # 指定 tag / 分支 / commit
#   ./build-from-source.sh --ref main --no-audit
#   ./build-from-source.sh --src /path/to/clone   # 用已 clone 的源码（离线/慢网）
#
# 产物: xunlei-hardened:<ref>

set -uo pipefail

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; RST=$'\033[0m'
if [ ! -t 1 ]; then RED=""; GRN=""; YEL=""; DIM=""; RST=""; fi
step() { printf '\n%s==>%s %s\n' "$GRN" "$RST" "$1"; }
info() { printf '    %s%s%s\n' "$DIM" "$1" "$RST"; }
warn() { printf '%s[WARN]%s %s\n' "$YEL" "$RST" "$1"; }
err()  { printf '%s[FAIL]%s %s\n' "$RED" "$RST" "$1"; }
die()  { err "$1"; exit 1; }

UPSTREAM="https://github.com/cnk3x/xunlei.git"
REF="v3.20.2"
SRC=""
AUDIT=1
IMAGE_PREFIX="xunlei-hardened"
SCRIPT_DIR=$(cd "$(dirname "$0")" && pwd)

while [ $# -gt 0 ]; do
  case "$1" in
    --ref)       REF="${2:-}"; shift ;;
    --src)       SRC="${2:-}"; shift ;;
    --upstream)  UPSTREAM="${2:-}"; shift ;;
    --tag)       IMAGE_PREFIX="${2:-}"; shift ;;
    --no-audit)  AUDIT=0 ;;
    -h|--help)   sed -n '2,20p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    *)           die "未知参数: $1" ;;
  esac
  shift
done

command -v docker >/dev/null 2>&1 || die "未找到 docker 命令"
command -v git    >/dev/null 2>&1 || die "未找到 git 命令"

IMAGE="${IMAGE_PREFIX}:${REF}"
CLEANUP=0

# ---- 准备源码 ----------------------------------------------------------------
if [ -n "$SRC" ]; then
  [ -d "$SRC" ] || die "源码目录不存在: $SRC"
  SRC_DIR="$SRC"
  step "使用已有源码: $SRC_DIR"
else
  SRC_DIR=$(mktemp -d)/xunlei
  CLEANUP=1
  step "克隆上游源码 (ref: $REF)"
  info "来源: $UPSTREAM"
  if ! git clone --depth 1 --branch "$REF" "$UPSTREAM" "$SRC_DIR" 2>/dev/null; then
    info "浅克隆失败（ref 可能是 commit hash），尝试完整克隆..."
    git clone "$UPSTREAM" "$SRC_DIR" || die "克隆失败。若 GitHub 不可达，请在有网环境 clone 后通过 --src 指定目录。"
    ( cd "$SRC_DIR" && git checkout "$REF" ) || die "checkout 失败: $REF"
  fi
fi

cd "$SRC_DIR" || die "无法进入源码目录"

step "核对源码身份"
info "HEAD   : $(git rev-parse HEAD 2>/dev/null || echo 'n/a')"
info "提交时间: $(git log -1 --format='%ci' 2>/dev/null || echo 'n/a')"
info "作者   : $(git log -1 --format='%an <%ae>' 2>/dev/null || echo 'n/a')"
info "描述   : $(git log -1 --format='%s' 2>/dev/null || echo 'n/a')"
if git verify-commit HEAD 2>/dev/null; then
  info "GPG 签名: 有效 ✓"
else
  info "GPG 签名: 无或无法验证（非致命，但请自行评估信任）"
fi

# ---- 构建 ---------------------------------------------------------------------
step "检测构建方式"
if [ -f Dockerfile ]; then
  info "发现上游 Dockerfile，使用上游构建定义"
  BUILD_CMD=(docker build -t "$IMAGE" .)
elif [ -f Makefile ] && grep -qE '^[a-z-]*build:' Makefile 2>/dev/null; then
  info "未发现 Dockerfile，尝试 make build"
  BUILD_CMD=(make build)
else
  warn "上游既无 Dockerfile 也无 build 目标。"
  warn "如果这是 main 分支结构（Go 源码 + artifacts/xlp-\${ARCH}），请用本仓库的 Dockerfile.busybox 兜底："
  info "  cp ${SCRIPT_DIR}/../Dockerfile.busybox ./Dockerfile.local"
  info "  # 先编译 xlp: GOOS=linux GOARCH=amd64 go build -o artifacts/xlp-amd64 ./..."
  info "  docker build -f Dockerfile.local -t $IMAGE ."
  exit 1
fi

step "开始构建镜像: $IMAGE"
info "命令: ${BUILD_CMD[*]}"
info "（首次构建需要下载基础镜像与依赖，国内网络可能较慢）"

if ! "${BUILD_CMD[@]}"; then
  err "构建失败"
  [ "$CLEANUP" -eq 1 ] && info "源码保留在: $SRC_DIR （可排查后重试）"
  exit 1
fi

# ---- 自检 ---------------------------------------------------------------------
if [ "$AUDIT" -eq 1 ] && [ -x "$SCRIPT_DIR/audit-image.sh" ]; then
  step "构建完成，自动审计"
  if "$SCRIPT_DIR/audit-image.sh" "$IMAGE" --deep; then
    printf '    %s审计通过%s\n' "$GRN" "$RST"
  else
    rc=$?
    if [ "$rc" -eq 2 ]; then
      err "审计 FAIL —— 构建产物命中 IOC，请勿使用！保留源码供排查: $SRC_DIR"
      CLEANUP=0
      exit 2
    else
      warn "审计 WARN —— 请人工复核上述告警项"
    fi
  fi
else
  step "构建完成（已跳过审计）"
  info "建议手动执行: $SCRIPT_DIR/audit-image.sh $IMAGE --deep"
fi

# ---- 摘要 ---------------------------------------------------------------------
step "产物信息"
docker image inspect "$IMAGE" --format '    镜像   : {{.RepoTags}}
    ID     : {{.Id}}
    体积   : {{.Size}}
    层数   : {{len .RootFS.Layers}}
    Created: {{.Created}}' 2>/dev/null

cat <<EOF

    ${GRN}后续步骤${RST}
    1) 用 digest 固定引用（不要用 tag，tag 可变）:
         IMG_DIGEST=\$(docker inspect $IMAGE --format '{{index .RepoDigests 0}}')
         echo "\$IMG_DIGEST"

    2) 离线分发:
         docker save $IMAGE | gzip > ${IMAGE_PREFIX}.tar.gz
         # 目标机: docker load < ${IMAGE_PREFIX}.tar.gz

    3) 部署请参考 docker-compose.secure.yml（最小权限，不用 privileged）

    ${YEL}重要${RST}: 源码构建解决"镜像层干净"，不解决"上游源码是否可信"。
    请自行核对上面打印的 commit 与你预期的发布点是否一致。

EOF

if [ "$CLEANUP" -eq 1 ]; then
  rm -rf "$(dirname "$SRC_DIR")"
fi
