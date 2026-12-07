#!/usr/bin/env bash
# flatten-container.sh — 容器平坦化重建（应急物理抹除父层残留）
#
# 原理:
#   docker export 只导出容器当前文件系统视图 —— 不含被 whiteout 遮蔽的父层内容，
#   也不含挂载卷。docker import 生成单层新镜像后，旧镜像及全部父层失去引用，
#   由 containerd/dockerd 的 GC 回收，恶意字节随之从磁盘消失。
#
# 用法:
#   ./flatten-container.sh <container> [选项]
#
# 选项:
#   --dry-run              只打印将执行的命令，不做任何改动
#   --new-image <tag>      新镜像标签 (默认: <原名>-flat:<原tag> 或 <container>-flat:latest)
#   --compose <path>       docker-compose.yml 路径（给出则自动改写并 recreate）
#   --keep-old             保留旧镜像 tag（默认删除）
#   --health-url <url>     重建后做 HTTP 健康检查 (如 http://127.0.0.1:2345/)
#   --yes                  跳过交互确认
#
# 说明:
#   * export 不含挂载卷，数据目录 (如 /xunlei/data) 完全不受影响
#   * import 会丢失镜像元数据，本脚本从原容器 inspect 重建 ENV/VOLUME/ENTRYPOINT/
#     CMD/WORKDIR/USER/EXPOSE
#   * 单层镜像体积会略大于原镜像（父层共享被消除）

set -uo pipefail

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; RST=$'\033[0m'
if [ ! -t 1 ]; then RED=""; GRN=""; YEL=""; DIM=""; RST=""; fi

step() { printf '\n%s==>%s %s\n' "$GRN" "$RST" "$1"; }
warn() { printf '%s[WARN]%s %s\n' "$YEL" "$RST" "$1"; }
err()  { printf '%s[FAIL]%s %s\n' "$RED" "$RST" "$1"; }
info() { printf '    %s%s%s\n' "$DIM" "$1" "$RST"; }
die()  { err "$1"; exit 1; }

CONTAINER=""; DRY=0; NEW_IMAGE=""; COMPOSE=""; KEEP_OLD=0; HEALTH_URL=""; ASSUME_YES=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dry-run)    DRY=1 ;;
    --new-image)  NEW_IMAGE="${2:-}"; shift ;;
    --compose)    COMPOSE="${2:-}"; shift ;;
    --keep-old)   KEEP_OLD=1 ;;
    --health-url) HEALTH_URL="${2:-}"; shift ;;
    --yes|-y)     ASSUME_YES=1 ;;
    -h|--help)    sed -n '2,30p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)           die "未知参数: $1" ;;
    *)            CONTAINER="$1" ;;
  esac
  shift
done
[ -n "$CONTAINER" ] || die "用法: $0 <container> [--dry-run] [--new-image TAG] [--compose PATH] [--health-url URL]"
command -v docker >/dev/null 2>&1 || die "未找到 docker 命令"
docker inspect "$CONTAINER" >/dev/null 2>&1 || die "容器不存在: $CONTAINER"

run() {
  if [ "$DRY" -eq 1 ]; then
    printf '    %s[dry-run]%s %s\n' "$DIM" "$RST" "$*"
  else
    printf '    $ %s\n' "$*"
    "$@"
  fi
}

# ---- 读取原容器配置 -----------------------------------------------------------
step "读取原容器配置: $CONTAINER"

OLD_IMAGE=$(docker inspect "$CONTAINER" --format '{{.Config.Image}}')
OLD_ID=$(docker inspect "$CONTAINER" --format '{{.Id}}' | cut -c1-12)
EP=$(docker inspect "$CONTAINER" --format '{{json .Config.Entrypoint}}')
CMD=$(docker inspect "$CONTAINER" --format '{{json .Config.Cmd}}')
WD=$(docker inspect "$CONTAINER" --format '{{.Config.WorkingDir}}')
USER_=$(docker inspect "$CONTAINER" --format '{{.Config.User}}')
EXPOSE=$(docker inspect "$CONTAINER" --format '{{json .Config.ExposedPorts}}')
VOLS=$(docker inspect "$CONTAINER" --format '{{range $k,$v := .Config.Volumes}}{{$k}}
{{end}}' | sed '/^$/d')
MOUNT_DESTS=$(docker inspect "$CONTAINER" --format '{{range .Mounts}}{{.Destination}}
{{end}}' | sed '/^$/d')
ENVS=$(docker inspect "$CONTAINER" --format '{{range .Config.Env}}{{println .}}{{end}}' | sed '/^$/d')

info "原镜像    : $OLD_IMAGE ($OLD_ID)"
info "Entrypoint: ${EP:-null}"
info "Cmd       : ${CMD:-null}"
info "Env 条目  : $(printf '%s\n' "$ENVS" | wc -l | tr -d ' ')"
info "挂载点    : $(printf '%s\n' "$MOUNT_DESTS" | tr '\n' ' ')"

# 默认新镜像名
if [ -z "$NEW_IMAGE" ]; then
  BASE=${OLD_IMAGE%%:*}
  TAG=${OLD_IMAGE##*:}
  [ "$TAG" = "$OLD_IMAGE" ] && TAG="latest"
  NEW_IMAGE="${BASE%/*}-flat:${TAG}"
  case "$NEW_IMAGE" in */*) ;; *) NEW_IMAGE="local/$NEW_IMAGE" ;; esac
fi
info "新镜像    : $NEW_IMAGE"

# ---- 构造 --change 参数 -------------------------------------------------------
step "构造 import 元数据 (--change)"

CHANGES=()
JSON_NULL='null'

if [ -n "$EP" ] && [ "$EP" != "$JSON_NULL" ] && [ "$EP" != "[]" ]; then
  CHANGES+=(--change "ENTRYPOINT $EP")
  info "ENTRYPOINT $EP"
fi
if [ -n "$CMD" ] && [ "$CMD" != "$JSON_NULL" ] && [ "$CMD" != "[]" ]; then
  CHANGES+=(--change "CMD $CMD")
  info "CMD $CMD"
fi
if [ -n "$WD" ]; then
  CHANGES+=(--change "WORKDIR $WD")
  info "WORKDIR $WD"
fi
if [ -n "$USER_" ]; then
  CHANGES+=(--change "USER $USER_")
  info "USER $USER_"
fi
if [ -n "$EXPOSE" ] && [ "$EXPOSE" != "$JSON_NULL" ] && [ "$EXPOSE" != "{}" ]; then
  PORTS=$(printf '%s' "$EXPOSE" | tr -d '{}"' | tr ',' '\n' | sed 's|/tcp||;s|/udp||' )
  for p in $PORTS; do
    [ -n "$p" ] && { CHANGES+=(--change "EXPOSE $p/tcp"); info "EXPOSE $p/tcp"; }
  done
fi

# VOLUME: 优先用镜像声明的 Volume，缺失则用实际挂载点
VOL_LIST="$VOLS"
[ -z "$VOL_LIST" ] && VOL_LIST="$MOUNT_DESTS"
if [ -n "$VOL_LIST" ]; then
  VJSON="["
  first=1
  while IFS= read -r v; do
    [ -z "$v" ] && continue
    [ $first -eq 1 ] && first=0 || VJSON="$VJSON,"
    VJSON="$VJSON\"$v\""
  done <<EOF
$VOL_LIST
EOF
  VJSON="$VJSON]"
  CHANGES+=(--change "VOLUME $VJSON")
  info "VOLUME $VJSON"
fi

# ENV: 全量复制（单层镜像没有基础镜像提供的默认环境，必须显式写入）
while IFS= read -r e; do
  [ -z "$e" ] && continue
  CHANGES+=(--change "ENV $e")
done <<EOF
$ENVS
EOF
info "ENV x $(printf '%s\n' "$ENVS" | wc -l | tr -d ' ') 条已加入"

# ---- 确认 ---------------------------------------------------------------------
if [ "$DRY" -eq 0 ] && [ "$ASSUME_YES" -eq 0 ]; then
  printf '\n%s即将执行平坦化重建。容器将被停止约 1 分钟。%s\n' "$YEL" "$RST"
  printf '  容器: %s\n  旧镜像: %s\n  新镜像: %s\n' "$CONTAINER" "$OLD_IMAGE" "$NEW_IMAGE"
  [ -n "$COMPOSE" ] && printf '  compose: %s (会先备份)\n' "$COMPOSE"
  printf '继续? [y/N] '
  read -r ans
  case "$ans" in y|Y|yes|YES) ;; *) printf '已取消\n'; exit 0 ;; esac
fi

# ---- 备份 compose -------------------------------------------------------------
if [ -n "$COMPOSE" ]; then
  [ -f "$COMPOSE" ] || die "compose 文件不存在: $COMPOSE"
  TS=$(date +%Y%m%d%H%M%S)
  BAK="${COMPOSE}.bak-preflatten-${TS}"
  step "备份 compose"
  run cp "$COMPOSE" "$BAK"
  info "备份: $BAK"
fi

# ---- 停容器 / 导出 / 导入 -----------------------------------------------------
EXPORT_TAR="${TMPDIR:-/tmp}/${CONTAINER}-flat-$(date +%s).tar"

step "停止容器"
run docker stop "$CONTAINER"

step "导出容器文件系统 (不含挂载卷)"
run docker export "$CONTAINER" -o "$EXPORT_TAR"

step "导入为单层镜像"
if [ "$DRY" -eq 1 ]; then
  printf '    %s[dry-run]%s docker import %s %s %s\n' "$DIM" "$RST" "${CHANGES[*]}" "$EXPORT_TAR" "$NEW_IMAGE"
else
  if ! docker import "${CHANGES[@]}" "$EXPORT_TAR" "$NEW_IMAGE"; then
    err "import 失败。原容器仍处于停止状态，可用以下命令回滚:"
    printf '    docker compose up -d   # 或 docker start %s\n' "$CONTAINER"
    printf '    tar 保留在: %s\n' "$EXPORT_TAR"
    exit 1
  fi
fi

# ---- 校验新镜像 ---------------------------------------------------------------
step "校验新镜像配置"
if [ "$DRY" -eq 0 ]; then
  N_EP=$(docker inspect "$NEW_IMAGE" --format '{{json .Config.Entrypoint}}')
  N_CMD=$(docker inspect "$NEW_IMAGE" --format '{{json .Config.Cmd}}')
  N_SIZE=$(docker inspect "$NEW_IMAGE" --format '{{.Size}}' | awk '{printf "%.1fMB", $1/1024/1024}')
  info "新 Entrypoint: $N_EP"
  info "新 Cmd       : $N_CMD"
  info "新镜像体积   : $N_SIZE"
  if [ -n "$EP" ] && [ "$EP" != "$JSON_NULL" ] && [ "$N_EP" != "$EP" ]; then
    warn "Entrypoint 与原容器不一致，请人工核对！"
  else
    info "Entrypoint 与原容器一致 ✓"
  fi
fi

# ---- 切换并重建 ---------------------------------------------------------------
if [ -n "$COMPOSE" ] && [ "$DRY" -eq 0 ]; then
  step "改写 compose 中的 image"
  sed -i.tmpbak "s|^\\([[:space:]]*image:[[:space:]]*\\).*|\\1${NEW_IMAGE}|" "$COMPOSE" && rm -f "${COMPOSE}.tmpbak"
  grep -n 'image:' "$COMPOSE" | sed 's/^/    /'
  COMPOSE_DIR=$(dirname "$COMPOSE")
  step "重建容器"
  ( cd "$COMPOSE_DIR" && docker compose up -d --force-recreate ) || \
    ( cd "$COMPOSE_DIR" && docker-compose up -d --force-recreate ) || \
    die "compose 重建失败，请手动执行: cd $COMPOSE_DIR && docker compose up -d --force-recreate"
else
  step "启动新容器（手动模式）"
  info "请手动用原参数启动，例如:"
  info "  docker run -d --name ${CONTAINER}-new --entrypoint ${EP} ... $NEW_IMAGE"
fi

# ---- 健康检查 -----------------------------------------------------------------
if [ -n "$HEALTH_URL" ] && [ "$DRY" -eq 0 ]; then
  step "健康检查: $HEALTH_URL"
  ok=0
  for i in 1 2 3 4 5 6 7 8 9 10; do
    code=$(curl -s -o /dev/null -w '%{http_code}' --max-time 3 "$HEALTH_URL" 2>/dev/null || echo "000")
    if [ "$code" = "200" ] || [ "$code" = "302" ] || [ "$code" = "401" ]; then
      info "第 $i 次探测: HTTP $code ✓"; ok=1; break
    fi
    info "第 $i 次探测: HTTP $code，等待 3s..."
    sleep 3
  done
  [ "$ok" -eq 1 ] && printf '    %s健康检查通过%s\n' "$GRN" "$RST" || warn "健康检查未通过，请查看 docker logs ${CONTAINER}"
fi

# ---- 清理旧镜像 ---------------------------------------------------------------
if [ "$KEEP_OLD" -eq 0 ] && [ "$DRY" -eq 0 ]; then
  step "清理旧镜像引用"
  if docker image inspect "$OLD_IMAGE" >/dev/null 2>&1; then
    if docker rmi "$OLD_IMAGE" 2>/dev/null; then
      info "已删除旧镜像 tag: $OLD_IMAGE"
    else
      warn "旧镜像仍被其他容器引用，未删除: $OLD_IMAGE"
      info "检查: docker ps -a --filter ancestor=$OLD_IMAGE"
    fi
  fi
  step "GC 建议"
  info "旧层将在无引用后由 containerd/dockerd 回收。可观察:"
  info "  docker system df"
  info "  du -sh /var/lib/docker   # 或 containerd snapshotter 的 data-root"
  info "💡 本脚本不能强制 GC；如果磁盘未释放，说明仍有引用链存在，用 audit-image.sh --deep 复核"
fi

# ---- 收尾 ---------------------------------------------------------------------
if [ "$DRY" -eq 0 ] && [ -f "$EXPORT_TAR" ]; then
  step "清理临时归档"
  run rm -f "$EXPORT_TAR"
fi

printf '\n%s平坦化完成%s\n' "$GRN" "$RST"
printf '%s提醒: 平坦化只解决"磁盘上的恶意字节"，不解决"镜像是否还不可信"。%s\n' "$DIM" "$RST"
printf '%s      彻底方案请用 scripts/build-from-source.sh 从源码自建。%s\n' "$DIM" "$RST"
printf '%s      另外请不要忘记轮换容器内所有凭据（账号、token）。%s\n\n' "$DIM" "$RST"
