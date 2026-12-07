#!/usr/bin/env bash
# audit-image.sh — 容器镜像供应链投毒审计工具
#
# 检查镜像是否具备容器镜像投毒（ENTRYPOINT 劫持 + 随机命名载荷）的特征，
# 并扫描已知 IOC。适用于任意镜像，不限于 cnk3x/xunlei。
#
# 用法:
#   ./audit-image.sh <image>                 # 标准检查（快）
#   ./audit-image.sh <image> --deep          # 解包所有层逐层扫描（慢，需要磁盘）
#   ./audit-image.sh --container <name>      # 审计运行中的容器
#   ./audit-image.sh <image> --json          # 机器可读输出
#
# 退出码: 0=OK  1=WARN  2=FAIL

set -uo pipefail

RED=$'\033[31m'; GRN=$'\033[32m'; YEL=$'\033[33m'; DIM=$'\033[2m'; RST=$'\033[0m'
if [ ! -t 1 ]; then RED=""; GRN=""; YEL=""; DIM=""; RST=""; fi

FAILS=0
WARNS=0
JSON_ITEMS=""

# ---- 已知 IOC ----------------------------------------------------------------
KNOWN_SH="/cz0a.sh /dgss.sh /euza.sh /g1oi.sh /htv5.sh /jz3y.sh /rnk1.sh /srlq.sh"
KNOWN_OPT="/opt/c28x /opt/dd29 /opt/fdw9 /opt/fqxt /opt/lv2z /opt/pn6v /opt/wzy5 /opt/yue0"
KNOWN_SHA256=""
KNOWN_KEY="RmTi6O5B1JvaFbC/cTsX5BGiFwK5GLdpT6MJM+gmORE="
KNOWN_DOMAIN="alquimiarquitectura.es"

pass() { printf '  %s[ OK ]%s %s\n' "$GRN" "$RST" "$1"; }
warn() { printf '  %s[WARN]%s %s\n' "$YEL" "$RST" "$1"; WARNS=$((WARNS+1)); JSON_ITEMS="$JSON_ITEMS{\"level\":\"warn\",\"msg\":\"$1\"},"; }
fail() { printf '  %s[FAIL]%s %s\n' "$RED" "$RST" "$1"; FAILS=$((FAILS+1)); JSON_ITEMS="$JSON_ITEMS{\"level\":\"fail\",\"msg\":\"$1\"},"; }
info() { printf '  %s%s%s\n' "$DIM" "$1" "$RST"; }
head2() { printf '\n%s\n' "$1"; }

need_docker() {
  command -v docker >/dev/null 2>&1 || { printf '%s错误%s: 未找到 docker 命令\n' "$RED" "$RST"; exit 2; }
}

# ---- 参数解析 ----------------------------------------------------------------
TARGET=""; MODE="image"; DEEP=0; JSONOUT=0
while [ $# -gt 0 ]; do
  case "$1" in
    --deep)      DEEP=1 ;;
    --json)      JSONOUT=1 ;;
    --container) MODE="container"; TARGET="${2:-}"; shift ;;
    -h|--help)   sed -n '2,18p' "$0" | sed 's/^# \{0,1\}//'; exit 0 ;;
    -*)          printf '未知参数: %s\n' "$1"; exit 2 ;;
    *)           TARGET="$1" ;;
  esac
  shift
done
[ -n "$TARGET" ] || { printf '用法: %s <image> [--deep] [--json]\n' "$0"; exit 2; }
need_docker

if [ "$MODE" = "container" ]; then
  IMG=$(docker inspect "$TARGET" --format '{{.Config.Image}}' 2>/dev/null) || {
    printf '%s错误%s: 容器不存在: %s\n' "$RED" "$RST" "$TARGET"; exit 2; }
  SUBJECT="container:$TARGET (image:$IMG)"
  INSPECT_REF="$TARGET"
else
  IMG="$TARGET"
  docker image inspect "$IMG" >/dev/null 2>&1 || {
    printf '%s错误%s: 镜像不存在于本地: %s\n' "$RED" "$RST" "$IMG"; exit 2; }
  SUBJECT="image:$IMG"
  INSPECT_REF="$IMG"
fi

printf '\n=== 镜像审计: %s ===\n' "$SUBJECT"
printf '%s警告: 本工具只能发现"已知特征"。未命中不代表安全。%s\n' "$DIM" "$RST"

# ---- 1. Entrypoint / Cmd / User ----------------------------------------------
head2 '[1] 启动配置'

EP=$(docker inspect "$INSPECT_REF" --format '{{json .Config.Entrypoint}}' 2>/dev/null)
CMD=$(docker inspect "$INSPECT_REF" --format '{{json .Config.Cmd}}' 2>/dev/null)
USR=$(docker inspect "$INSPECT_REF" --format '{{.Config.User}}' 2>/dev/null)

info "Entrypoint = ${EP:-null}"
info "Cmd        = ${CMD:-null}"
info "User       = ${USR:-<empty/root>}"

EP_CLEAN=$(printf '%s' "$EP" | tr -d '[]" ')
if [ -n "$EP_CLEAN" ] && [ "$EP_CLEAN" != "null" ]; then
  case "$EP_CLEAN" in
    *.sh|*/sh|/bin/sh|/bin/bash)
      fail "ENTRYPOINT 指向 shell 脚本 ($EP_CLEAN) —— 本次投毒事件的直接特征" ;;
    *sh)
      warn "ENTRYPOINT 以 sh 结尾 ($EP_CLEAN)，请人工确认" ;;
    *)
      pass "ENTRYPOINT 非 shell 脚本" ;;
  esac
  # ENTRYPOINT 被劫持但 CMD 保留原值 = 典型伪装
  CMD_CLEAN=$(printf '%s' "$CMD" | tr -d '[]" ')
  if [ "$CMD_CLEAN" != "null" ] && [ -n "$CMD_CLEAN" ]; then
    if printf '%s' "$EP_CLEAN" | grep -qi '^/.*\.sh$'; then
      fail "ENTRYPOINT($EP_CLEAN) 与 CMD($CMD_CLEAN) 分离 —— 劫持后伪装正常启动的典型手法"
    fi
  fi
else
  pass "未设置 ENTRYPOINT"
fi

if [ "$MODE" = "container" ]; then
  PRIV=$(docker inspect "$TARGET" --format '{{.HostConfig.Privileged}}' 2>/dev/null)
  NETM=$(docker inspect "$TARGET" --format '{{.HostConfig.NetworkMode}}' 2>/dev/null)
  info "Privileged = ${PRIV:-false}   NetworkMode = ${NETM:-default}"
  [ "$PRIV" = "true" ] && warn "容器以 privileged 模式运行 —— 一旦载荷落地等同宿主机 root"
  [ "$NETM" = "host" ] && warn "容器使用 host 网络 —— 无 egress 隔离，容器可直连任意目的地"
fi

# ---- 2. 层历史结构 ------------------------------------------------------------
head2 '[2] 层结构 (docker history)'

HIST_FILE=$(mktemp)
docker history --no-trunc --format '{{.CreatedBy}}' "$INSPECT_REF" > "$HIST_FILE" 2>/dev/null
LAYER_COUNT=$(wc -l < "$HIST_FILE" | tr -d ' ')
info "层数 = $LAYER_COUNT"

INJECT_PAT=$(grep -icE 'COPY [^ ]*(/opt/|/[a-z0-9]{4}\.sh)|chmod \+x /[a-z0-9]{4}\.sh|ENTRYPOINT \["/[a-z0-9]{4}\.sh"\]' "$HIST_FILE" || true)
if [ "${INJECT_PAT:-0}" -gt 0 ]; then
  fail "层历史命中 $INJECT_PAT 条注入特征 (COPY 随机目录 → chmod → 改 ENTRYPOINT)"
  info "--- 命中行 ---"
  grep -inE 'COPY [^ ]*(/opt/|/[a-z0-9]{4}\.sh)|chmod \+x /[a-z0-9]{4}\.sh|ENTRYPOINT \["/[a-z0-9]{4}\.sh"\]' "$HIST_FILE" | head -20 | sed 's/^/    /'
else
  pass "层历史未命中注入特征"
fi

# 同构层检测：连续多层的 CreatedBy 结构高度雷同
DUP=$(grep -cE '^COPY [^ ]+ /opt/' "$HIST_FILE" 2>/dev/null || echo 0)
[ "${DUP:-0}" -ge 3 ] && warn "检测到 $DUP 层向 /opt 拷入内容 —— 数量异常，请人工核对"

rm -f "$HIST_FILE"

# ---- 3. 容器内 IOC 浅查 ------------------------------------------------------
head2 '[3] IOC 文件检查 (容器内视图)'

if [ "$MODE" = "container" ]; then
  RUNREF="$TARGET"
else
  RUNREF=""
fi

# 用 --entrypoint 覆盖启动脚本，避免执行被劫持的入口
FOUND=$(
  if [ "$MODE" = "container" ]; then
    docker exec "$TARGET" sh -c "ls -d $KNOWN_SH 2>/dev/null; ls -d $KNOWN_OPT 2>/dev/null; find / -maxdepth 4 \\( -name snk -o -name ffi \\) -type f 2>/dev/null" 2>/dev/null
  else
    docker run --rm --entrypoint /bin/sh --network none "$IMG" -c \
      "ls -d $KNOWN_SH 2>/dev/null; ls -d $KNOWN_OPT 2>/dev/null; find / -maxdepth 4 \\( -name snk -o -name ffi \\) -type f 2>/dev/null" 2>/dev/null
  fi
)

if [ -n "$FOUND" ]; then
  fail "容器内命中已知 IOC:"
  printf '%s\n' "$FOUND" | sed 's/^/    /'
else
  pass "容器内未发现已知 IOC（注意：这仅代表当前视图，不代表父层干净）"
fi

# ---- 4. 深度层扫描 ------------------------------------------------------------
if [ "$DEEP" -eq 1 ]; then
  head2 '[4] 深度层扫描 (docker save 解包)'
  if [ "$MODE" = "container" ]; then
    fail "--deep 仅支持镜像模式，当前为容器模式，已跳过"
  else
    WORK=$(mktemp -d)
    TARF="$WORK/image.tar"
    info "导出镜像到 $TARF (可能需要一些时间)..."
    if docker save "$IMG" -o "$TARF" 2>/dev/null; then
      info "解包中..."
      mkdir -p "$WORK/x" && tar -xf "$TARF" -C "$WORK/x" 2>/dev/null
      # 兼容 docker legacy 与 OCI 两种布局
      DEEP_HITS=$(find "$WORK/x" \( \
          -path '*/opt/c28x*' -o -path '*/opt/dd29*' -o -path '*/opt/fdw9*' -o -path '*/opt/fqxt*' \
          -o -path '*/opt/lv2z*' -o -path '*/opt/pn6v*' -o -path '*/opt/wzy5*' -o -path '*/opt/yue0*' \
          -o -name 'cz0a.sh' -o -name 'dgss.sh' -o -name 'euza.sh' -o -name 'g1oi.sh' \
          -o -name 'htv5.sh' -o -name 'jz3y.sh' -o -name 'rnk1.sh' -o -name 'srlq.sh' \
          -o -name 'g4u.json' -o -name 'zmv.json' -o -name 'am3.json' -o -name 'hik.json' \
          -o -name 'ji3.json' -o -name 'f7l.json' -o -name 'g33.json' -o -name 'hnj.json' \
        \) -type f 2>/dev/null | head -50)

      if [ -n "$DEEP_HITS" ]; then
        fail "层归档中发现 IOC 文件（可能已被 whiteout 遮蔽，容器内看不见）:"
        printf '%s\n' "$DEEP_HITS" | sed 's/^/    /' | head -40
        info "→ 这些文件必须通过重建镜像 (export/import 或源码自建) 才能物理清除"
      else
        pass "层归档中未发现 IOC 文件"
      fi

      # 密钥字符串扫描
      KEYHIT=$(grep -rl --binary-files=text -F "$KNOWN_KEY" "$WORK/x" 2>/dev/null | head -5)
      if [ -n "$KEYHIT" ]; then
        fail "层内容命中已知 C2 加密密钥"
        printf '%s\n' "$KEYHIT" | sed 's/^/    /'
      fi
      # C2 域名
      DOMHIT=$(grep -rl --binary-files=text -F "$KNOWN_DOMAIN" "$WORK/x" 2>/dev/null | head -5)
      if [ -n "$DOMHIT" ]; then
        fail "层内容命中已知 C2 域名 ($KNOWN_DOMAIN)"
        printf '%s\n' "$DOMHIT" | sed 's/^/    /'
      fi
    else
      fail "docker save 失败，无法执行深度扫描"
    fi
    rm -rf "$WORK"
  fi
else
  head2 '[4] 深度层扫描'
  info "已跳过。强烈建议加 --deep —— 容器内 rm 只是 whiteout，父层字节仍在磁盘。"
fi

# ---- 5. 结论 ------------------------------------------------------------------
head2 '=== 结论 ==='
if [ "$FAILS" -gt 0 ]; then
  printf '%s判定: FAIL%s (命中 %d 项，告警 %d 项)\n' "$RED" "$RST" "$FAILS" "$WARNS"
  printf '处置: 1) 断网停容器  2) 用 scripts/flatten-container.sh 平坦化或源码重建  3) 轮换容器内所有凭据\n'
  RC=2
elif [ "$WARNS" -gt 0 ]; then
  printf '%s判定: WARN%s (告警 %d 项)\n' "$YEL" "$RST" "$WARNS"
  printf '处置: 人工确认上述告警项，必要时用 --deep 做层扫描\n'
  RC=1
else
  printf '%s判定: OK%s\n' "$GRN" "$RST"
  printf '%s注意: 未命中已知特征不代表镜像绝对干净，建议定期加 --deep 复核。%s\n' "$DIM" "$RST"
  RC=0
fi
printf '\n'

if [ "$JSONOUT" -eq 1 ]; then
  printf '{"subject":"%s","fails":%d,"warns":%d,"items":[%s]}\n' \
    "$SUBJECT" "$FAILS" "$WARNS" "${JSON_ITEMS%,}"
fi

exit "$RC"
