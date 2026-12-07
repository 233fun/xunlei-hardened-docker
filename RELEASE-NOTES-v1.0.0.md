---
AIGC:
    Label: "1"
    ContentProducer: 001191440300708461136T1XGW3
    ProduceID: dfda5c09b5c8ad94fc446b3f10ddd3c3_fbae526df23f11f1ba5f525400ffa3eb
    ReservedCode1: 35TTnHOxkur+l8YC+oYxNhHzaP9/pTZ5OlNG4Mw8JLmqACZfm98x9rZXD0B/cXfnq259xufyxGk57LlUtBGaOjYufbCJbDX60Jr6esHwKH3gItUzb1vko+OLTcrdejSOdcmeLCRtndq9bV8x51RB2+zk1irm8VPGcDgJQr0kAo84rEbTKVU4lifJvxU=
    ContentPropagator: 001191440300708461136T1XGW3
    PropagateID: dfda5c09b5c8ad94fc446b3f10ddd3c3_fbae526df23f11f1ba5f525400ffa3eb
    ReservedCode2: 35TTnHOxkur+l8YC+oYxNhHzaP9/pTZ5OlNG4Mw8JLmqACZfm98x9rZXD0B/cXfnq259xufyxGk57LlUtBGaOjYufbCJbDX60Jr6esHwKH3gItUzb1vko+OLTcrdejSOdcmeLCRtndq9bV8x51RB2+zk1irm8VPGcDgJQr0kAo84rEbTKVU4lifJvxU=
---

# v1.0.0 发布说明

发布日：2026-12-07

## 这是什么

`cnk3x/xunlei:latest` 镜像供应链投毒事件的完整技术记录、审计工具与可信重建方案。

## 事件一句话

2026-11-16 07:08 至 2026-11-18 09:42（UTC+8）之间，`cnk3x/xunlei:latest` 在镜像仓库被推送了 8 组结构完全一致的恶意层：改写 `ENTRYPOINT` 指向随机命名的 shell 脚本，脚本落地载荷目录并从 GitHub 拉取二级载荷，配置指向境外 C2 的加密 JSON。上游 GitHub 源码干净，污染位于镜像构建产物。

## 本版内容

- `SECURITY-NOTICE.md`：完整事件技术记录与安全公告（含归因边界说明）
- `docs/technical-trace.md`：逐层溯源，恶意层结构、8 个 shim、2 个恶意 ELF、C2 配置与密钥
- `docs/PUBLIC-WRITEUP.md`：面向社区发布的叙事版报告，可直接转载
- `docs/native-app-verification.md`：迅雷官方原生包（fnOS v1.0.3）核验结论与样本哈希
- `iocs/ioc.yaml`：机器可读 IOC 与检测规则建议
- `scripts/audit-image.sh`：镜像审计（浅层 / 深层，带 CI 退出码）
- `scripts/flatten-container.sh`：平坦化重建（物理抹除旧层）
- `scripts/build-from-source.sh`：从上游源码自建（可信根）
- `docker-compose.yml`：开箱即用部署模板（改两个路径即可 `docker compose up -d`）
- `docker-compose.secure.yml`：最小权限部署模板（要求先固定 digest）

## Release 资产

| 文件 | 大小 | SHA256 |
|---|---|---|
| `xunlei-final-3.23.7.tar.gz` | 约 90 MB | `41e86e06d9c09ed615d0fd3bf5df142c3dcb8935a472bac0a72ea7a9e0afbaa7` |

`docker load` 后得到 `xunlei-final:3.23.7`（单层，linux/amd64），由已投毒容器平坦化重建，恶意层已在重建中物理消除。

## 明确不包含的内容

- 任何迅雷官方二进制（`xunlei-pan-cli.*`、`service_manager`、`index.cgi`）——版权归原权利人，仅提供 SHA256 供比对
- 任何含内网地址、设备指纹或账号信息的原始取证截图
- 未脱敏的完整取证包

## 使用边界

本仓库内容用于排查与加固你自己持有的设备与镜像。事件归因结论以证据为限，不做超出证据的断言。不构成法律意见。
*（内容由AI生成，仅供参考）*
