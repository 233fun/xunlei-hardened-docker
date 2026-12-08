# v4.0.0 发布说明

发布日：2026-12-08

## 这是什么
`xunlei-hardened:4.0.0-jammy` 的预构建镜像归档，可直接 `docker load` 使用。
基于 xlp daemon **4.0.0**（上游 `cnk3x/xunlei` HEAD `9dbd5bb`）自建，用于替换存在供应链投毒历史的 `cnk3x/xunlei:latest`。

## 本版相对 v1.0.0 的分发内容变化
v1.0.0 分发的是 `xunlei-final:3.23.7`。本版改为 **xlp 4.0.0 + Ubuntu Jammy rootfs**：

| 项 | v1.0.0 分发的 3.23.7 | 本版 4.0.0-jammy |
|---|---|---|
| daemon | xlp 3.23.x | xlp 4.0.0（编译版，`const Version = "4.0.0"`） |
| 启动行为 | 内嵌 3.21.0 SPK，每次启动重铺 target/bin，版本被回退到 3.21.0 | 不内嵌 SPK，启动时从官方 `nasxunlei-DSM7-x86_64.spk` 拉最新包，实测稳定在 3.23.5 且重启不回退 |
| rootfs | busybox | ubuntu:jammy（自带 glibc 2.41、CA 证书、时区） |
| 兼容 | — | 额外 `ln -sf /xlp /bin/xlp`，兼容既有 compose 的 entrypoint 写法 |
| 镜像体积 | 约 90 MB（压缩后） | 21.1 MB（压缩后约 6.1 MB） |

**根因说明**：旧方案面板/驱动版本反复回到 3.21.0，是内嵌旧 SPK 覆盖导致，不是镜像被篡改。4.0.0 改由启动时拉取官方包，该问题消失。`XL_PREVENT_UPDATE=true` 只拦面板内自更新，不拦启动拉包。

## 资产

| 文件 | 大小 | 说明 |
|---|---|---|
| `xunlei-hardened-4.0.0-jammy.tar.gz` | 6,362,225 bytes | 镜像归档，`docker load` 后得到 `xunlei-hardened:4.0.0-jammy` |
| `xunlei-hardened-4.0.0-jammy-buildfiles.tar.gz` | 3,156,548 bytes | `Dockerfile.jammy`、`BUILD.md`、`artifacts/xlp-amd64`（stripped ELF x86-64，go 1.25.4） |
| `SHA256SUMS-v4.0.0.txt` | — | 上面两个包的校验和 |

镜像 ID：`sha256:aec538ede66f7600e6d9ab6af7ea454f1724f4240f230b3114d096bdc9c04dca`
构建时间：2026-12-08T12:23:24+08:00

## 使用

```bash
sha256sum -c SHA256SUMS-v4.0.0.txt
docker load < xunlei-hardened-4.0.0-jammy.tar.gz
docker image inspect xunlei-hardened:4.0.0-jammy --format '{{.Id}} {{.Os}}/{{.Architecture}}'
```

compose 要点（完整模板见仓库 `docker-compose.secure.yml`）：

```yaml
services:
  xunlei:
    image: xunlei-hardened:4.0.0-jammy
    network_mode: host
    cap_add: [SYS_ADMIN]
    security_opt: ["seccomp=unconfined", "apparmor=unconfined"]
    volumes:
      - /你的数据目录:/xunlei/data
      - /你的下载目录:/xunlei/downloads
```

## 校验与构建档案
- 运行时真实版本：xunlei-pan-cli 3.23.5（version_code 3023005），取自持久目录 `/xunlei/data/.drive/bin/`
- 构建复现：`docker build -f Dockerfile.jammy -t xunlei-hardened:4.0.0-jammy .`（详见包内 `BUILD.md`）
- 生产验证：现网容器已切换至本镜像运行，面板端口正常，user_id 保留，重启一次无版本回退

## 诚实声明
- 本镜像只保证**镜像层内容与上述构建档案一致**，不构成对上游 xlp 源码行为的担保；请自行核对 BUILD.md 中的上游 commit。
- 未推送到任何 registry，仅以 tar.gz 分发，因此 compose 中请使用本地 tag，不要写 digest。
