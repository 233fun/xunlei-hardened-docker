# fnOS 原生迅雷本体安全核验报告

- 核验时间：2026-12-07
- 核验对象：fnOS 虚拟机（VirtualBox，NAT 10.0.2.15）应用中心原生迅雷 `xunlei` v1.0.3（`/vol1/@appcenter/xunlei`）
- 样本来源：通过 SSH（127.0.0.1:2222）自虚拟机复制的本体文件，已落盘至本目录

## 一、结论

**未发现投毒迹象。** 4 个 ELF 二进制结构完整、无加壳、无 shell 落地执行链、无境外 C2 外联，运行态仅与国内迅雷 CDN 通信。该本体与本次已确认被投毒的 Docker Hub `cnk3x/xunlei` 镜像**不同源**（前者为飞牛应用中心原生 `.fpk` 应用，后者为社区 Docker 封装）。

局限：未取得官方发布的哈希基准（应用中心 fpk 需登录账号下载），故本次为**恶意特征 + 行为分析**判定，非逐字节"官方 vs 本地"比对。

## 二、样本清单与哈希

| 文件 | 大小（字节） | SHA256 |
|---|---|---|
| xunlei-pan-cli.3.23.5.amd64 | 62,925,320 | 14c5f3dcc1f2610f8af98fd438157002062bec4b5c2c6b695be08902a751ca06 |
| xunlei-pan-cli-launcher.amd64 | 19,726,336 | e611c42de219b49f9a43fb57167ceac81934502071099a749cabeab1c83b9188 |
| service_manager | 14,766,433 | a726e217dea68ed5a65d5fd47b4e1b04d0fac48711a98e5eb9a22dddf4ea5ae1 |
| ui/index.cgi | 6,512,993 | 244eccfe28d15ffe0d2740d51f05193d7f7d597a64d149b57808030e37240be6 |

`service_manager` 与 `index.cgi` 经字符串比对为飞牛侧封装组件（resty/viper 依赖栈），非迅雷本体；迅雷本体为前两项。

## 三、证据链

### 1. 文件结构层
- 全部为 ELF 64-bit、x86_64（machine=62），无 `UPX!` 标记，未加壳。
- 节表与文件尾边界正常（pan-cli 节表结束 62,923,272，文件 62,925,320，余量为对齐），无尾部追加载荷。

### 2. 字符串特征层（投毒必留痕项，全部为 0 或纯库符号误报）
| 特征 | 命中 | 判定 |
|---|---|---|
| `/bin/sh`、`sh -c`、`nohup` | 0 | 无 shell 落地执行链 |
| `chmod +x`、`base64 -d` | 0 | 无脚本释放+提权套路 |
| `nc -e`、`bash -i` | 0 | 无反连 shell |
| `curl ` | 3（`curlyvee`/`cupbrcap` 等 Unicode 字符名） | 误报 |
| `wget` | 3（`miniwget` 等 curl 库 C++ 符号） | 误报 |
| `.sh` 脚本文件 | 0 个 | 与投毒镜像的 8 个入口劫持脚本形态不符 |
| `LD_PRELOAD`、`authorized_keys` | 0 | 无劫持/留后门特征 |

### 3. 网络目标层（共 250 个 URL 字符串）
- **官方域**：`api-pan.xunlei.com`、`nas.xunlei.com`、`xluser-ssl.xunlei.com`、`control-vip.xunlei.com`、`btinfo.sandai.net`、`2rvk4e3gkdnl7u1kl0k.xbase.cloud`（更新分发）等。
- **其余 164 个域名绝大多数为内嵌库的引用串**：`nmap-service-probes` 服务指纹库（如 `aqua.comptek.ru`、`any.openlookup.net`、`hackingteam.it`、`www.synology.com` 等，含 `match H.323-gatekeeper` 等 probe 语法上下文）、Unicode/HTML 实体表、Go 模块文档链接。
- **NAS 厂商/合作方**：`api.hikstorage.com`（海康存储）、`cloud.ugreengroup.com`（绿联云）、`www.aliyundrive.com`、`download.zspace.cn`、`tw10b0135.onething.net`（网心云，迅雷系）。
- **硬编码公网 IP：** 无。仅 `127.0.0.1:5050/5051/5055` 等本地端口。
- 与已确认投毒的 C2 `alquimiarquitectura.es`（IPv6 `2a02:4780:`，Hostinger）**无任何交集**。

### 4. 运行态行为层（虚拟机实测）
- 监听：`127.0.0.1:11666`（Web UI）、`0.0.0.0:41911`、`0.0.0.0:34667`、`*:21603`——均为自身业务端口。
- 外联：`10.0.2.15:51714 → 180.163.54.235:80`（国内 CDN 段），**无境外连接、无异常高位端口**。
- 进程内通信值为 `127.0.0.1:56198 ↔ 127.0.0.1:11666`（launcher 与主程序互访），符合设计。

### 5. 来源与完整性层
- 该应用由 fnOS 应用中心分发（`manifest`：`appname=xunlei`、`version=1.0.3`、`source=thirdparty`、`arch=x86_64 amd64`、`beta=yes`）。
- `/var/log/trim_app_center/info.log` 记录 `module=security` 安全校验与 license 权限申请成功，未见校验失败。
- 虚拟机内未留存原始 `.fpk`（`find / -iname '*.fpk'` 为空），因此无法对安装包签名单独复核。

## 四、需要知悉的架构风险面（非投毒，但属事实）

1. `xunlei-pan-cli` 内嵌 **yaegi**（Go 解释器，符号命中 2521 处），意味着程序具备运行时解释执行 Go 代码的架构能力。这是官方插件化设计，但也构成潜在攻击面——一旦上游分发通道被控，理论上可下发脚本执行。
2. 同文件内嵌 **nmap-service-probes 服务指纹库**，会做局域网端口/服务探测（P2P NAT 判定与设备识别用途）。
3. 主程序为 C++ 主体 + Go 运行时的混合二进制（`xldownloadlib` 符号与 Go 模块并存），体积 60MB 属正常量级。

## 五、处置建议

1. 该本体可继续使用；如需更高保证，可禁止其外网直连、仅走 NAS 白名单域名。
2. 保留本目录样本与上表哈希，后续若官方发布新版本（>1.0.3），可比对新旧哈希差异再复查。
3. 真正的风险仍在 Docker 侧：确保线上运行的为已清理的 `xunlei-final:3.23.7`，不要回退到 `cnk3x/xunlei:latest`。
