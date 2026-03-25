# XiaoAi-Patch 项目说明

## 项目概述

XiaoAi-Patch 是一个小米小爱智能音箱的自定义固件工具集。它的核心功能是：

1. **移除所有小米专有软件**（小爱助手、云服务、遥测数据上报等）
2. **安装开源替代软件**，将音箱改造为 DIY 语音助手和多功能智能音箱
3. **集成 Home Assistant**，实现本地化语音控制和智能家居自动化

最终效果：一个完全由开源软件驱动的、可通过多种协议播放音乐的智能音箱，并可作为 Home Assistant 的语音终端。

---

## 目标型号

本文档针对 **L06A**（小爱音箱，白色，无红外）。L06A 与 LX06（小爱音箱 Pro，黑色，含红外）共用同一套固件（构建时使用 `MODEL=lx06`）。两者的主要区别是 L06A 没有红外发射器，因此红外相关功能不可用。

---

## 刷机后的功能

### 语音助手
- **唤醒词检测**：Porcupine（本地运行，可选 "alexa"、"hey google" 等唤醒词）
- **语音识别（STT）**：通过 Home Assistant 使用 Whisper 进行语音转文字
- **意图处理**：本地意图匹配 + Home Assistant 意图处理
- **语音合成（TTS）**：espeak-ng 本地语音合成

### 音乐播放（多协议）
- **MPD**：Music Player Daemon，核心音乐播放服务
- **AirPlay**：通过 Shairport-Sync 接收 Apple 设备推送
- **UPnP/DLNA**：通过 Upmpdcli 作为媒体渲染器
- **Snapcast**：多房间音频同步
- **Squeezelite**：Logitech Media Server 客户端
- **YouTube**：通过 Home Assistant 的 media_extractor 服务播放

### 蓝牙
- 完整的蓝牙音箱功能
- 物理按键配对（按 3 次播放键）

### 网络与管理
- **Web UI**：Flask HTTP API（端口 80），用于配置和管理
- **SSH**：Dropbear SSH 服务器（默认密码 `root`）
- **Wi-Fi 配置**：Improv-WiFi 通过蓝牙低功耗（BLE）配置 Wi-Fi（按 5 次播放键）
- **OTA 更新**：从 GitHub Releases 自动下载并刷入新版本
- **红外控制**：L06A 不支持（仅 LX06 黑色版有红外发射器）

### 物理按键功能（播放键）
| 操作 | 功能 |
|------|------|
| 按 1 次 | 播放/暂停（优先级：蓝牙 > MPD > Shairport-Sync） |
| 按 2 次 | 触发唤醒词（语音助手） |
| 按 3 次 | 蓝牙配对模式（45 秒） |
| 按 5 次 | Improv-WiFi 配对（3 分钟） |
| 长按 5 秒 | 切换启动分区指示 |
| 长按 8.5 秒 | 切换启动分区并重启 |

---

## 项目结构

```
xiaoai-patch/
├── Makefile                  # 主构建编排（extract → patch → build → release）
├── packages.sh               # ARM 交叉编译构建系统（约 183 个软件包）
├── packages/                 # 软件包定义目录
│   ├── Dockerfile            # Docker 构建环境（Ubuntu 20.04）
│   ├── base/                 # 工具链 + 内核头文件 + glibc
│   ├── gcc/                  # GCC 7.4.0 ARM 交叉编译器
│   ├── mpd/                  # Music Player Daemon
│   ├── porcupine/            # 唤醒词检测引擎
│   ├── snapcast/             # 多房间音频
│   ├── shairport-sync*/      # AirPlay 接收器
│   ├── squeezelite/          # LMS 客户端
│   ├── core_api/             # Flask Web API
│   ├── improv/               # Improv-WiFi（Go 编写）
│   └── ...                   # 共 183 个软件包
├── scripts/                  # 有序补丁脚本（00 → 99）
│   ├── 00_start.sh           # 打印信息
│   ├── 10_apply_patches.sh   # 应用 .patch 文件
│   ├── 20_disable_services.sh # 禁用小米服务
│   ├── 24_remove_property_bin.sh # 移除约 100 个专有二进制文件
│   ├── 92_copy_build_packages.sh # 复制编译好的软件包到 rootfs
│   ├── 94_copy_bin.sh        # 复制工具脚本
│   └── 99_end.sh             # 标记完成
├── patches/                  # 补丁文件
│   ├── 10_ssh.patch          # 启用 SSH
│   ├── 20_bluetooth.patch    # 蓝牙配置
│   ├── 26_timezone.patch     # 时区设置
│   └── lx06/                 # L06A/LX06 专用补丁
├── api/                      # Flask Web API（运行在音箱上，端口 80）
│   ├── main.py               # HTTP 端点定义
│   ├── config.py             # 文件配置管理器
│   ├── const.py              # 常量定义（服务、路径、音量控制）
│   ├── utils.py              # 设备信息工具函数
│   ├── intents.py            # 语音意图匹配
│   ├── intents.yaml          # 意图定义（蓝牙、音量、暂停等）
│   └── static/               # Web UI 前端
├── custom_components/        # Home Assistant 自定义集成
│   └── xiaoai_assist/        # HA 配置流 + Zeroconf 发现
├── bin/                      # 安装到音箱上的 Shell 工具脚本
│   ├── update.sh             # OTA 更新脚本
│   ├── miplay                # 音频播放（mp3, ogg, opus, wav）
│   ├── ytplay                # YouTube 播放
│   ├── speak                 # TTS 语音合成
│   ├── bluetooth_pair        # 蓝牙配对
│   ├── play_button           # 多击按键处理
│   ├── volume                # 音量控制
│   └── wifi_connect          # Wi-Fi 连接配置
├── tools/                    # 开发和研究工具
│   ├── mico_firmware.py      # 固件提取/验证
│   └── mico_download.py      # 固件下载助手
├── research/                 # 各型号硬件研究资料
├── docs/                     # 用户文档
│   ├── faq.md                # 常见问题
│   └── voice-assistant.md    # 语音助手配置指南
└── sound/                    # 替换音频文件（静音/取消静音/唤醒音效）
```

---

## 技术栈

### 构建系统
| 技术 | 用途 |
|------|------|
| Make | 主构建编排 |
| Bash | 软件包构建系统（packages.sh） |
| Docker (Ubuntu 20.04) | 隔离的交叉编译环境 |
| GCC 7.4.0 | ARM 交叉编译器（armv7） |
| squashfs-tools | 文件系统镜像操作 |
| GitHub Actions | CI/CD 自动构建与发布 |

### 音箱端运行时
| 组件 | 说明 |
|------|------|
| Python 3 + Flask | HTTP API 服务器（端口 80） |
| Porcupine v1.9 | 本地唤醒词检测（Picovoice） |
| MPD 0.23.16 | 核心音乐播放服务 |
| Shairport-Sync | AirPlay 接收器 |
| Snapcast 0.25.0 | 多房间音频同步 |
| Squeezelite | Logitech Media Server 客户端 |
| Upmpdcli | UPnP/DLNA 媒体渲染器 |
| espeak-ng | 文字转语音引擎 |
| BlueZ | 蓝牙协议栈 |
| Avahi | mDNS 服务发现 |
| Dropbear | 轻量级 SSH 服务器 |
| Busybox | 核心 Unix 工具集 |
| Triggerhappy | 物理按键热键守护进程 |
| wyoming | Home Assistant 语音管线协议 |

---

## 构建流程

构建分为三个阶段：

### 阶段一：编译 ARM 软件包

在 Docker 容器中交叉编译所有 183 个软件包（耗时 1 小时以上）。

```bash
# 构建 Docker 编译环境
docker build -t xiaoai-patch packages

# 运行编译（将当前目录挂载到容器内）
docker run -it -v $PWD:/xiaoai xiaoai-patch
```

> **警告**：必须在 Docker 中执行编译，因为构建过程会修改系统文件，直接在宿主机运行可能损坏你的 Linux 环境。

编译顺序：
```
update-libs → update-binaries → support → jq → services → music → improv → getevent → core_api + aec-cmdline + screen
```

### 阶段二：补丁 rootfs 镜像

从音箱备份原始 rootfs 镜像后，执行提取和补丁操作。

```bash
# 提取 squashfs 到 squashfs-root/ 目录
sudo make extract FILE=image-mtd4

# 应用所有补丁（按脚本编号顺序执行）
sudo make patch MODEL=lx06
```

补丁脚本执行流程：
1. `00_start.sh` — 打印构建信息
2. `10_apply_patches.sh` — 应用 .patch 文件（SSH、蓝牙、服务禁用、时区等）
3. `11_ssh_keys.sh` — 配置 SSH 密钥
4. `12_root_password_factory.sh` — 设置默认 root 密码
5. `20_disable_services.sh` — 移除约 40 个小米服务符号链接
6. `24_remove_property_bin.sh` — 删除约 100 个专有二进制文件和库
7. `30_update_cacerts.sh` — 更新 CA 证书
8. `40_sounds.sh` — 替换中文语音提示为自定义音效
9. `92_copy_build_packages.sh` — 将编译好的开源软件包复制到 rootfs
10. `93_profile.sh` — 设置 Python site-packages 的 PATH
11. `94_copy_bin.sh` — 复制 bin/ 目录的工具脚本
12. `95_add_shell_bash.sh` — 添加 bash shell
13. `96_compact_libs.sh` — 优化共享库
14. `99_end.sh` — 标记完成

### 阶段三：构建并打包最终镜像

```bash
# 构建 squashfs 镜像
sudo make build MODEL=lx06

# 打包为可发布的固件包
sudo make release MODEL=lx06

# 或者一步完成
sudo make clean all FILE=image-mtd4 MODEL=lx06
```

各型号的镜像约束：
| 型号 | 最大镜像大小 | 压缩格式 | 块大小 |
|------|-------------|---------|--------|
| LX06 / L06A | 41,943,040 字节 | xz | 131072 |

---

## 获取原始固件

你需要从音箱中导出当前的 rootfs 文件系统：

```bash
# 在电脑上监听
nc -vlp 8888 > $HOME/backup-image

# 在音箱上执行
dd if=/dev/mtd4 of=/tmp/image
nc $IP_ADDR 8888 < /tmp/image
```

也可使用 `tools/mico_firmware.py` 和 `tools/mico_download.py` 来下载和提取官方固件。

---

## 音箱端配置

### Web UI

刷机后，浏览器访问音箱 IP 地址（端口 80）即可使用管理界面：

```
http://<音箱IP地址>
```

### 核心配置文件

| 文件路径 | 说明 |
|---------|------|
| `/data/listener` | 主配置文件（HA 地址、Token、STT 提供者、语言、唤醒词）|
| `/data/tts.conf` | TTS 语言设置 |
| `/data/ota.conf` | OTA 更新配置 |
| `/data/bt/bluez/bluetooth/main.conf` | 蓝牙名称和设置 |
| `/usr/share/mico/version` | 设备版本信息（UCI 格式） |

### listener 配置示例

```bash
# /data/listener
HA_URL="https://hass.example.net"
HA_TOKEN="ey...."
HA_STT_PROVIDER=stt.faster_whisper
STT_RATE=16000
WORD=alexa
STT_LANGUAGE=en
```

### TTS 配置示例

```bash
# /data/tts.conf
LANGUAGE=en
```

---

## 语音助手工作流程

```
音箱 → Porcupine(唤醒词检测) → 录音 → Home Assistant → STT(Whisper 语音转文字) → 转录文本 → 音箱 → 意图处理 → Home Assistant
```

### 配置步骤

1. 浏览器访问 `http://<音箱IP>`
2. 连接到你本地的 Home Assistant 实例（OAuth 认证流程）
3. 配置 STT 提供者（如 `stt.faster_whisper`）
4. 选择语言和唤醒词

### 支持的意图

音箱可以在本地匹配以下语音指令（支持英语、西班牙语、加泰罗尼亚语）：

- **蓝牙配对** — "pair bluetooth"、"connect bluetooth"
- **蓝牙断开** — "disconnect bluetooth"
- **暂停** — "pause"、"stop"
- **下一曲** — "next"
- **音量增大** — "volume up"
- **音量减小** — "volume down"

---

## Web API 端点

Flask API 运行在音箱端口 80，提供以下端点：

| 方法 | 路径 | 说明 |
|------|------|------|
| GET | `/` | Web 管理界面 |
| GET | `/config` | 获取 listener 和 TTS 配置 |
| POST | `/config` | 更新配置并重载 listener 服务 |
| GET | `/discover` | 通过 mDNS 发现 Home Assistant 实例 |
| GET | `/device/info` | 设备信息（型号、IP、MAC、音量、运行时间、内存） |
| POST | `/auth` | 启动 Home Assistant OAuth 认证流程 |
| GET | `/auth_callback` | OAuth 回调，存储访问令牌和刷新令牌 |
| GET | `/volume` | 获取当前音量 |
| POST | `/volume` | 设置音量（参数：mixer, volume） |
| GET | `/mute` | 静音（停止 listener） |
| GET | `/unmute` | 取消静音（启动 listener） |
| GET | `/wake` | 模拟唤醒词触发 |
| POST | `/intent` | 语音意图匹配 |
| GET | `/services` | 列出可管理的系统服务 |
| GET | `/services/<service>/<action>` | 启动/停止/重启指定服务 |
| GET | `/ir` | 发送红外信号（L06A 不支持，仅 LX06 黑色版） |
| GET | `/config/stt` | 获取 Home Assistant 中可用的 STT 提供者 |
| GET | `/config/wakewords` | 获取 Porcupine 可用唤醒词列表 |

---

## OTA 空中更新

音箱支持通过 `bin/update.sh` 从 GitHub Releases 自动更新：

1. 从 GitHub API 获取最新版本信息
2. 下载固件包（含 MD5 哈希校验）
3. 验证 metadata 和 root.squashfs / boot.img 的哈希值
4. 刷写到**非活动**的 rootfs 分区（A/B 分区方案）
5. 切换启动分区并重启

```bash
# 在音箱上执行自动更新
/bin/update.sh

# 或指定本地固件文件
/bin/update.sh /tmp/mico_firmware_xxx.tar
```

---

## Home Assistant 集成

### 认证方式
- **OAuth2**：通过 Web UI 点击连接后自动完成授权码流程
- **长期令牌**：在 HA 个人资料页面生成，手动填入 `/data/listener`

### 自定义组件

项目包含一个 Home Assistant 自定义集成（`custom_components/xiaoai_assist/`），支持：
- Zeroconf 自动发现音箱
- 兼容 L06A 和 LX06

### 外部集成一览

| 服务 | 集成方式 |
|------|---------|
| Home Assistant | 语音管线、STT、设备控制 |
| Porcupine (Picovoice) | 本地唤醒词检测 |
| YouTube | 通过 HA media_extractor 播放 |
| AirPlay | Shairport-Sync 接收器 |
| UPnP/DLNA | Upmpdcli 渲染器 |
| Snapcast | 多房间音频同步 |
| LMS | Squeezelite 客户端 |
| GitHub Releases | OTA 固件分发 |

---

## CI/CD 流水线

通过 GitHub Actions 自动化构建和发布：

- **build-packages.yaml**：在 Docker 中编译 ARM 软件包
- **build-release.yaml**：版本标签触发，构建 L06A/LX06 固件
  1. 从 ghcr.io 拉取编译环境和基础 rootfs
  2. 执行补丁、构建、打包
  3. 上传到 GitHub Releases（草稿），附带构建来源证明
- **check_version.yaml**：每周检查上游软件包版本更新

---

## 常见问题

### 刷机后还能用米家 App 吗？
不能。默认补丁会移除所有小米软件。通过 SSH 或 Web UI 管理音箱，并通过 Home Assistant 实现语音助手功能。

### 如何连接 Wi-Fi？
按播放键 **5 次**，然后用手机的 [Improv-WiFi](https://www.improv-wifi.com) 应用配置网络。或通过终端执行 `/bin/wifi_connect SSID PASSWORD`。

### 如何配对蓝牙？
按播放键 **3 次**，音箱将进入蓝牙配对模式（持续 45 秒）。也可执行 `/bin/bluetooth_pair`。

### 如何修改蓝牙名称？
编辑 `/data/bt/bluez/bluetooth/main.conf` 中的 `Name` 字段，然后执行 `/etc/init.d/bluetoothd restart`。

### 如何修改 root 密码？
由于使用 Busybox，`passwd` 无法直接使用。需手动生成哈希密码并更新 `/etc/shadow`：

```bash
openssl passwd -5 "your_password"
```

建议同时配置 SSH 密钥以确保访问：

```bash
curl https://github.com/your-user.keys > /root/.ssh/authorized_keys
chmod 600 /root/.ssh/authorized_keys
```

### 语音助手报错怎么办？
1. 检查 Home Assistant 中的 STT 服务是否可用
2. 检查 `/data/listener` 中的 `STT_LANGUAGE` 是否正确（如 `en`、`es-ES`）
3. 检查系统时间是否正确（`ntpd -q -p pool.ntp.org`）
4. 查看日志：`/tmp/stt.log` 和 `/tmp/stt.json`

---

## 刷机前注意事项

1. **务必焊接 TTL 调试线**，以便在设备变砖时通过 Uboot 恢复
2. **确认 Uboot 可中断**：检查环境分区中 `bootdelay=3`（而非 `bootdelay=0`）
3. **始终刷写到非活动分区**，保留可回退的启动方案
4. 构建所需工具：`squashfs-tools`、`make`、`rsync`、`shasum`、`Docker`

---

## 免责声明

你需要为使用本软件可能造成的任何使用后果或损坏承担全部责任。本仓库及其内容仅供教育目的使用，风险自负。
