# xunlei-hardened-docker

> 仓库名 `xunlei-hardened-docker`；构建脚本产出的本地镜像名为 `xunlei-hardened`，两者不同，命令请按镜像名执行。

针对 **cnk3x/xunlei 镜像供应链投毒事件** 的可信重建方案、审计工具与安全公告。

> **TL;DR** — 2026-11-16 至 11-18 期间，`cnk3x/xunlei:latest` 在 Docker Hub 上被叠加了 8 组同构恶意层，
> 把 `ENTRYPOINT` 改成一个随机命名的 shell 脚本，开机即从 GitHub 拉取二级载荷。
> 上游 **GitHub 源码是干净的**，只有镜像仓库被污染。本仓库给你：审计工具、干净构建方案、清除脚本、IOC 清单。

- 完整事件报告：[SECURITY-NOTICE.md](SECURITY-NOTICE.md)
- 投毒溯源全记录：[docs/technical-trace.md](docs/technical-trace.md)
- 迅雷本体核验：[docs/native-app-verification.md](docs/native-app-verification.md)
- 机器可读 IOC：[iocs/ioc.yaml](iocs/ioc.yaml)
- 预构建干净镜像（Release）：见 [§6](#6-预构建镜像release-资产) 与 `SHA256SUMS.txt`

---

## 你要做哪件事

| 你的情况 | 走哪一节 | 耗时 |
|---|---|---|
| 手里已有干净镜像，只想三条命令跑起来 | [§0 快速开始（Docker）](#0-快速开始docker三条命令) | 3 分钟 |
| 不确定自己的镜像有没有中招 | [§1 审计](#1-审计先做这个) | 1 分钟 |
| 已确认中招，容器还开着，要止血 | [§3 平坦化重建](#3-方案-a平坦化重建物理抹除) | 5 分钟 |
| 想要一个从源码来的、可追溯的干净版本 | [§2 源码自建](#2-方案-b源码自建可信根) | 20–40 分钟 |
| 不想自己建，要一个现成可 `docker load` 的镜像 | [§6 预构建镜像](#6-预构建镜像release-资产) | 2 分钟 |
| 只是想把手上的部署收紧 | [§4 最小权限部署](#4-最小权限部署模板) | 5 分钟 |
| 用的是别的第三方镜像，想查一遍 | [§1 审计](#1-审计先做这个) | 1 分钟 |

**不确定自己有没有中招就做 §1。** 后面所有方案都建立在"你确认自己中了"或"你决定换掉"之上。

---

## 0. 快速开始（Docker，三条命令）

仓库根目录的 `docker-compose.yml` 是开箱即用的默认模板，面向"已经拿到干净镜像、只想尽快跑起来"。

```bash
# 1) 校验并加载干净镜像（来源见 §6）
sha256sum -c SHA256SUMS.txt --ignore-missing && docker load < xunlei-hardened-4.0.0-jammy.tar.gz

# 2) 改 docker-compose.yml 里标了 <-- 修改 的两个宿主机路径
vi docker-compose.yml

# 3) 起服务并看日志
docker compose up -d && docker compose logs -f --tail=50
```

访问 `http://127.0.0.1:2345/`。

模板里已经写死关键几项：`cap_add: [SYS_ADMIN]`（不用 `privileged`）、端口只绑回环、`no-new-privileges`、`XL_PREVENT_UPDATE=true`、`/tmp` 以 `noexec` 挂载、日志轮转、HTTP 健康检查。

两个 compose 怎么选：

| 文件 | 面向 | 特点 |
|---|---|---|
| `docker-compose.yml` | 默认 | 指向 Release 镜像 tag，改两个路径即可 `up -d` |
| `docker-compose.secure.yml` | 收紧 | `image` 留 `@sha256:...` 占位，先固定 digest 再启动 |

要上生产建议多做一步：把 `docker-compose.yml` 里的 tag 换成 `@sha256:<digest>`，取法见 [§4](#4-最小权限部署模板)。

---

## 1. 审计（先做这个）

```bash
chmod +x scripts/*.sh

# 基础检查（快，几秒）
./scripts/audit-image.sh cnk3x/xunlei:latest

# 深度检查（慢，需要磁盘空间）—— 强烈建议加
# 容器里 rm 掉的文件只是被 whiteout 遮住，父层字节仍在磁盘上
./scripts/audit-image.sh cnk3x/xunlei:latest --deep

# 审计运行中的容器（附带检查 privileged / host 网络）
./scripts/audit-image.sh --container xunlei
```

退出码：`0`=OK ｜ `1`=WARN ｜ `2`=FAIL，可直接接进 CI。

判定含义：

| 判定 | 含义 | 该做什么 |
|---|---|---|
| `OK` | 未命中已知 IOC | 别当免死金牌，定期 `--deep` 复核 |
| `WARN` | 入口/权限/层结构可疑 | 人工看告警项 |
| `FAIL` | 命中 IOC | 按 §3 处置，不要只删 tag |

检查项：

- `Config.Entrypoint` 是否指向 `.sh` 脚本 —— **本次事件的直接特征**
- `Entrypoint` 被改但 `Cmd` 保留原值 —— 伪装成正常启动的典型组合
- `docker history` 里是否有 `COPY /opt/*` → `chmod +x /*.sh` → 改 `ENTRYPOINT` 的层序列
- 8 个已知 shim、8 个 `/opt/<随机>` 目录、2 个 6.7MB ELF
- `--deep` 解包所有层，抓被 whiteout 遮蔽的残留 + C2 密钥/域名

---

## 2. 方案 B：源码自建（可信根）

可信根是**上游 GitHub 源码**，不经过任何第三方构建产物。

```bash
./scripts/build-from-source.sh                    # 默认 ref
./scripts/build-from-source.sh --ref v3.20.2      # 指定 tag
./scripts/build-from-source.sh --ref main
./scripts/build-from-source.sh --src /path/clone  # 用已 clone 的源码（离线场景）
```

脚本做的事：

1. `git clone` 并 checkout 指定 ref，打印 commit hash / 提交时间 / 作者
2. **使用上游仓库自带的 Dockerfile 构建**（源码干净 → 产物干净）
3. 自动跑 `audit-image.sh --deep` 自检，FAIL 就拒绝交付
4. 打印 digest，提醒你用 digest 而不是 tag 分发

产物：`xunlei-hardened:<ref>`

**网络受限时**：GitHub 不可达就先在有网环境 `git clone`，打包拷过来用 `--src`。
构建需要 `goproxy.cn` 之类的 Go 代理，运行时需要能访问 `down.sandai.net`（SPK，约 6MB）。

**离线分发**：

```bash
docker save xunlei-hardened:v3.20.2 | gzip > xunlei-hardened.tar.gz
# 目标机
docker load < xunlei-hardened.tar.gz
```

> ⚠️ 源码自建只解决"镜像层干净"，不解决"上游源码是否可信"。
> 脚本会把 commit hash 打出来，请自己核对是不是你预期的那个提交。

---

## 3. 方案 A：平坦化重建（物理抹除）

**原理**：`docker export` 只导出容器当前的文件系统视图 —— 被 `rm` 掉的东西在视图里已经不存在了，
也**不含挂载卷**。`docker import` 生成单层新镜像后，旧镜像与全部父层失去引用，
由 containerd/dockerd 的 GC 回收，恶意字节随之从磁盘消失。

```bash
# 先看它要干什么，不做任何改动
./scripts/flatten-container.sh xunlei --dry-run

# 真正执行
./scripts/flatten-container.sh xunlei \
  --compose /data/appdata/xunlei/docker-compose.yml \
  --health-url http://127.0.0.1:2345/ \
  --new-image xunlei-hardened:4.0.0-jammy
```

脚本做的事：

1. 从原容器 `inspect` 抓回 `ENV` / `VOLUME` / `ENTRYPOINT` / `CMD` / `WORKDIR` / `USER` / `EXPOSE`
2. 备份 compose
3. `stop` → `export` → `import --change ...`
4. 校验新镜像的 Entrypoint 与原容器一致
5. 改写 compose 的 `image:`，`up -d --force-recreate`
6. HTTP 健康检查 + 删旧 tag

要注意的：

- ✅ `/xunlei/data` 等挂载卷**完全不受影响**（export 不含卷）
- ⏱ 服务中断约 1 分钟
- 📦 单层镜像体积会略大于原镜像（父层共享被消除）
- 🚫 **删掉 tag 不等于清除**。删 tag 只是去掉引用，层数据还在磁盘上，直到没有任何镜像引用它

---

## 4. 最小权限部署模板

社区常见配置是 `privileged: true` + `network_mode: host` + `--chroot /xunlei` 三件套。
这三样叠在一起，容器内进程等同宿主机 root —— **载荷一旦落地，等于直接交出宿主机**。

```bash
# 想同时保留开箱即用模板，就把收紧版另存一份，别覆盖 docker-compose.yml
cp docker-compose.secure.yml docker-compose.strict.yml
# 填好 digest、改路径后启动
docker compose -f docker-compose.strict.yml up -d
```

已经在用根目录 `docker-compose.yml` 的，不用换文件，直接把它的 `image:` 改成 digest 即可：

```bash
docker inspect xunlei-hardened:4.0.0-jammy --format '{{index .RepoDigests 0}}'  # 需先把镜像推到你自己的 registry
```

| 项 | 常见配法 | 本模板 | 为什么 |
|---|---|---|---|
| 权限 | `privileged: true` | `cap_add: [SYS_ADMIN]` | chroot 只需要 SYS_ADMIN |
| 网络 | `network_mode: host` | `ports: 127.0.0.1:2345` | 不暴露到 LAN，保留 egress 可见性 |
| 镜像 | `:latest` | `@sha256:...` | 浮动 tag 被覆盖即沦陷 |
| 更新 | 默认跟随 | `XL_PREVENT_UPDATE=true` | 阻断运行时远程拉取 |

`XL_PREVENT_UPDATE` 上游默认值就是 `true`，但这里显式写出来 —— 防止上游改默认值。

---

## 5. 为什么这套方案仍然不完美

- 污染发生在上游镜像仓库本体（本地 digest 与 Docker Hub `latest` 一致），**源码未改**
- `:latest` 是浮动标签，tag 被覆盖后所有新装/重装用户都会拿到投毒版本
- 同作者的 `ghcr.io/cnk3x/xunlei`、`registry.cn-shenzhen.aliyuncs.com/cnk3x/xunlei` 是平行源，凭据泄露则同样不可信
- 归因目前只能推到"推送凭据被窃取"，要定论需要 Docker Hub 的 push 审计日志（源 IP / 客户端 UA）
- 如果作者轮换了凭据、审计了历史 tag、重建了镜像并发布公告，可信度可以重新评估 —— 但在那之前，**不要 pull 这个仓库的任何 tag**

---

## 6. 预构建镜像（Release 资产）

不想自己构建，只想尽快跑上一个可核验的镜像？直接用本仓库 Release 里的 `xunlei-hardened-4.0.0-jammy.tar.gz`（当前版本 v4.0.0）。

```bash
sha256sum -c SHA256SUMS.txt --ignore-missing   # 先校验，再加载
docker load < xunlei-hardened-4.0.0-jammy.tar.gz
docker image inspect xunlei-hardened:4.0.0-jammy --format '{{.Id}} {{.Os}}/{{.Architecture}}'
```

| 项 | 值 |
|---|---|
| 镜像包 | `xunlei-hardened-4.0.0-jammy.tar.gz`（6,362,225 B，压缩约 6.1 MB，展开约 21.1 MB） |
| 构建档案 | `xunlei-hardened-4.0.0-jammy-buildfiles.tar.gz`（3,156,548 B，含 `Dockerfile.jammy` 与构建上下文） |
| SHA256 | `3373d0e2306f1c35c94eb3be2dbffb60084a58c4f40e56fc1835fc0c5b06fa2f` |
| 镜像 | `xunlei-hardened:4.0.0-jammy`，`linux/amd64` |
| 镜像 ID | `sha256:aec538ede66f7600e6d9ab6af7ea454f1724f4240f230b3114d096bdc9c04dca` |
| 组成 | xlp daemon 4.0.0（编译版）＋ `ubuntu:jammy` rootfs |
| 生成时间 | 2026-12-08 12:23 |

相对 v1.0.0 分发内容的变化：

- daemon 由 xlp 3.23.x 升到 **xlp 4.0.0**（上游 `cnk3x/xunlei` HEAD `9dbd5bb`，`const Version="4.0.0"`）
- rootfs 由 busybox 换为 **`ubuntu:jammy`**，自带 glibc、CA 证书与时区
- **不再内嵌 SPK**，改为启动时从迅雷官方源拉取最新包；实测稳定在 pan-cli 3.23.5，重启不回退（v1.0.0 反复回退 3.21.0 的根因正是内嵌旧 SPK 覆盖）
- 压缩体积由约 90 MB 降到约 6.1 MB

必须说清的三点：

1. **它是自建产物，不是"官方版"**。镜像层内容对应 `-buildfiles` 包里的 `Dockerfile.jammy` 构建结果，但镜像内的迅雷程序本体是官方源下发的第三方二进制，版权归原权利人。本仓库提供它仅用于安全研究与应急恢复，请支持正版。
2. **可追溯性来自构建档案**。v1.0.0 是对可疑容器 `docker export` 平坦化重建；v4.0.0 改为从自有 Dockerfile 构建，上游 commit 记在 RELEASE-NOTES，可用 `-buildfiles` 包复现并比对镜像 ID。
3. **加载后再自检一次**。用 [§1](#1-审计先做这个) 对 `xunlei-hardened:4.0.0-jammy` 跑 `--deep`，确认无残留再投入生产。

**关于运行时版本**：容器首次启动会从官方 SPK 拉取 pan-cli，落到持久目录 `/xunlei/data/.drive/bin/`，版本由上游包决定，本镜像不固定。

**关于迅雷官方原生包**：本仓库**不包含、不再分发**任何迅雷官方二进制（`xunlei-pan-cli.*`、`service_manager`、`index.cgi` 等）。需要比对官方本体是否干净，请自行从飞牛应用中心获取，再用 [docs/native-app-verification.md](docs/native-app-verification.md) 里的 SHA256 与证据链逐项核对。

---

## 目录结构

```
.
├── README.md                        本文件（快速分流与操作指引）
├── SECURITY-NOTICE.md               完整事件技术记录与安全公告
├── LICENSE                          MIT
├── .gitignore                       排除构建产物、编辑器目录与本地样本/截图
├── Dockerfile.busybox               备用构建定义（派生自上游，保留 MIT 声明）
├── docker-compose.yml               开箱即用部署模板（§0，默认）
├── docker-compose.secure.yml        最小权限部署模板（§4，要求固定 digest）
├── SHA256SUMS.txt                   Release 资产与官方样本的哈希清单
├── RELEASE-NOTES-v1.0.0.md          v1.0.0 发布说明
├── RELEASE-NOTES-v4.0.0.md          v4.0.0 发布说明（当前版本）
├── docs/
│   ├── PUBLIC-WRITEUP.md            面向社区发布的公开报告（可直接转载）
│   ├── technical-trace.md           投毒溯源全记录：恶意层结构、shim、ELF、C2 配置
│   └── native-app-verification.md   迅雷本体（飞牛 .fpk）核验结论与样本哈希
├── iocs/
│   └── ioc.yaml                     机器可读 IOC + 检测规则建议
└── scripts/
    ├── audit-image.sh               镜像审计（浅层/深层，含 CI 退出码）
    ├── flatten-container.sh         平坦化重建（方案 A，物理抹除旧层）
    └── build-from-source.sh         源码自建（方案 B，可信根）
```

---

## 免责与边界

- 脚本仅用于排查/加固你自己持有的设备与镜像。
- SECURITY-NOTICE.md 的归因部分已标注推理边界，不做超出证据的断言。
- 本仓库不包含、不再分发任何迅雷程序、二进制或 SPK 包；相关版权归原权利人。
- 不构成法律意见。

## 链接

- 上游源码：<https://github.com/cnk3x/xunlei>（MIT，源码本身未被污染）
- 如果你也扫到了同类 IOC，欢迎提 Issue 补充。
