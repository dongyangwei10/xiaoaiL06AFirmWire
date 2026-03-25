# L06A 小爱音箱刷机实操指南

> 本文档基于 **Windows 11 + WSL2** 开发环境编写。
> 刷机操作在 **Windows 侧**完成（USB 直连），构建固件在 **WSL2 侧**完成（Docker）。

## 概述

L06A（小爱音箱，白色无红外）与 LX06（小爱音箱 Pro，黑色含红外）共用同一套固件（构建时使用 `MODEL=lx06`），是本项目测试最充分、兼容性最好的型号。两者主要区别是 L06A 没有红外发射器。

本文档记录从环境准备、拆机、刷机到初始配置的完整步骤。

---

## 环境说明

```
┌─────────────────────────────────────────────────────┐
│  Windows 11                                         │
│  ├── Amlogic update.exe (USB 刷机)                  │
│  ├── 浏览器 (访问音箱 Web UI)                        │
│  └── PowerShell (ping, ssh)                         │
│                                                     │
│  ┌───────────────────────────────────────────────┐  │
│  │  WSL2 (Ubuntu)                                │  │
│  │  ├── Docker (编译 ARM 软件包)                  │  │
│  │  ├── make, squashfs-tools (构建固件镜像)       │  │
│  │  ├── ssh (连接音箱)                            │  │
│  │  └── 本项目代码仓库                            │  │
│  └───────────────────────────────────────────────┘  │
└─────────────────────────────────────────────────────┘
```

**为什么刷机在 Windows 侧？**

WSL2 运行在 Hyper-V 虚拟机中，无法直接访问宿主机的 USB 设备。虽然可以通过 `usbipd-win` 将 USB 转发到 WSL2，但 Amlogic 刷机工具对 USB 时序要求严格（需在通电 2 秒内握手），USB 转发的额外延迟可能导致失败。**直接在 Windows 侧用 `update.exe` 刷机最稳定。**

---

## 准备工作

### 硬件清单

| 物品 | 必要性 | 说明 |
|------|--------|------|
| Micro USB 数据线 | 必须 | 连接音箱板上 USB 口到电脑 |
| 螺丝刀 | 必须 | 拆音箱底部 6 颗螺丝 |
| Windows 11 电脑 + WSL2 | 必须 | 刷机用 Windows 侧，构建用 WSL2 侧 |
| 焊接工具 + TTL 串口线 | 推荐 | 用于串口调试，万一变砖可通过 Uboot 恢复 |

### 配置 WSL2 环境

#### 1. 启用大小写敏感

本项目的文件系统要求大小写敏感，WSL2 默认的 Windows 挂载路径（`/mnt/c/`）不支持。**必须将项目放在 WSL2 原生文件系统中**（如 `~/` 目录下）。

```bash
# 确认项目在 WSL2 原生路径下（不要放在 /mnt/c/ 下）
pwd
# 应输出类似: /home/你的用户名/xiaoai-patch

# 如果项目在 /mnt/c/ 下，移动到 WSL2 原生路径
cp -r /mnt/c/path/to/xiaoai-patch ~/xiaoai-patch
```

如果确实需要在 Windows 文件系统上操作，需为项目目录启用大小写敏感（在 **PowerShell 管理员** 中执行）：

```powershell
fsutil.exe file setCaseSensitiveInfo "C:\path\to\xiaoai-patch" enable
```

#### 2. 安装 WSL2 侧依赖

```bash
sudo apt update
sudo apt install -y squashfs-tools make rsync
```

#### 3. 确认 Docker 可用

推荐安装 [Docker Desktop for Windows](https://www.docker.com/products/docker-desktop/) 并启用 WSL2 后端，或直接在 WSL2 内安装 Docker Engine：

```bash
# 验证 Docker 可用
docker --version
docker run --rm hello-world
```

### 安装 Windows 侧刷机工具

在 **Windows** 上操作：

1. 下载 `Amlogic_Flash_Tool_v6.0.0.zip`
   - 来源：https://androidmtk.com/download-amlogic-flash-tool
   - MD5: `74d95ee04931e690a9e39f92bca32b40`
2. 解压到一个方便的目录，例如 `C:\Tools\AmlogicFlash\`
3. 安装 `drivers` 文件夹中的 **WorldCup** 驱动
4. 刷机工具位于 `bin\update.exe`

建议将工具目录加入 PATH（**PowerShell 管理员**）：

```powershell
# 临时添加到当前会话
$env:PATH += ";C:\Tools\AmlogicFlash\bin"

# 或永久添加（无需管理员权限的用户级设置）
[Environment]::SetEnvironmentVariable("PATH", $env:PATH + ";C:\Tools\AmlogicFlash\bin", "User")
```

### 下载固件

从 [GitHub Releases](https://github.com/duhow/xiaoai-patch/releases/latest) 下载文件名以 `lx06.tar` 结尾的文件。L06A 和 LX06 共用此固件。

**建议下载到 Windows 侧**，例如 `C:\Firmware\`，因为刷机在 Windows 侧完成。

解压后得到两个文件：
- `boot.img` — 内核镜像
- `root.squashfs` — 根文件系统镜像

> Windows 下可用 [7-Zip](https://www.7-zip.org/) 解压 `.tar` 文件。

---

## 第 1 步：拆机

1. 翻转音箱，撕开底部的橡胶垫
2. 用螺丝刀拧下底部 6 颗螺丝
3. 取下底盖，从卡扣中拔出 2 根连接线
4. 向上推出内部组件，直到看到电路板
5. 找到板上的 **Micro USB 口**

> **注意**：电源口和 AUX 口仍然固定在外壳上，可以先拧下它们以便操作。拆装时动作轻柔，避免损坏排线。

用 Micro USB 数据线将音箱板上的 USB 口连接到 Windows 电脑。

---

## 第 2 步：进入刷机模式

> 以下步骤在 **Windows PowerShell** 中执行。

**首次连接**：在 USB 连接状态下给音箱通电一次，Windows 会识别设备并安装服务。等待设备管理器识别完成后，断电。

**关键操作**：给音箱通电后约 **2 秒内**，必须运行 `update.exe identify` 命令来中断正常启动流程。

```powershell
# 进入工具目录（如果没加 PATH）
cd C:\Tools\AmlogicFlash\bin

# 用循环不断尝试，直到成功
while ($true) { .\update.exe identify }
```

成功时会看到：

```
AmlUsbIdentifyHost
This firmware version is 0-7-0-16-0-0-0-0
```

看到此消息后按 `Ctrl+C` 停止循环。

> 如果没有成功，断开音箱电源，等待几秒，再重复以上步骤。
> 如果始终无法识别，检查设备管理器中是否有未知 USB 设备，确认 WorldCup 驱动已正确安装。

---

## 第 3 步：设置 Uboot 延迟（保命操作）

> 在 **Windows PowerShell** 中执行。

设置 bootdelay 为 15 秒，这样以后出问题时你有足够的时间通过串口中断启动进入 Uboot 恢复：

```powershell
.\update.exe bulkcmd "setenv bootdelay 15"
.\update.exe bulkcmd "saveenv"
```

每条命令成功后应看到：

```
[AmlUsbRom]Inf:bulkInReply success
```

---

## 第 4 步：备份原始分区

> 在 **Windows PowerShell** 中执行。

**极其重要！** 如果刷机失败需要恢复，这些备份文件是你唯一的救命稻草。

```powershell
# 建议先进入一个备份目录
mkdir C:\Firmware\backup
cd C:\Firmware\backup

.\update.exe mread store bootloader normal 0x200000 mtd0.img
.\update.exe mread store tpl normal 0x800000 mtd1.img
.\update.exe mread store boot0 normal 0x600000 mtd2.img
.\update.exe mread store boot1 normal 0x600000 mtd3.img
.\update.exe mread store system0 normal 0x2820000 mtd4.img
.\update.exe mread store system1 normal 0x2800000 mtd5.img
.\update.exe mread store data normal 0x13e0000 mtd6.img
```

> 注意：如果 `update.exe` 不在 PATH 中，需要用完整路径如 `C:\Tools\AmlogicFlash\bin\update.exe`。

各分区说明：

| 文件 | 分区 | 大小 | 说明 |
|------|------|------|------|
| mtd0.img | bootloader | 2 MB | Uboot 引导程序 |
| mtd1.img | tpl | 8 MB | TPL（可能包含安全启动） |
| mtd2.img | boot0 | 6 MB | 内核启动镜像 A |
| mtd3.img | boot1 | 6 MB | 内核启动镜像 B |
| mtd4.img | system0 | ~41 MB | rootfs 分区 A（squashfs） |
| mtd5.img | system1 | ~41 MB | rootfs 分区 B（squashfs） |
| mtd6.img | data | ~20 MB | 数据分区（ubifs，可用约 13.3 MB） |

验证备份完整性：

```powershell
# 检查所有备份文件大小不为零
Get-ChildItem *.img | Select-Object Name, Length
```

**将 `C:\Firmware\backup\` 整个文件夹复制到安全位置（U 盘、网盘等）！**

---

## 第 5 步：刷入固件

> 在 **Windows PowerShell** 中执行。进入固件文件所在目录。

```powershell
cd C:\Firmware
```

### 5.1 刷写内核（boot0 和 boot1）

将 `boot.img` 写入两个内核分区（A/B 双分区）：

```powershell
.\update.exe partition boot0 boot.img
.\update.exe partition boot1 boot.img
```

成功输出示例：

```
file size is 0x600000
Downloading....
[update]:Cost time 1Sec
[update]:Transfer size 0x600000B(6MB)
[update]:mwrite success
```

### 5.2 刷写系统（system0 和 system1）

将 `root.squashfs` 写入两个系统分区：

```powershell
.\update.exe partition system0 root.squashfs
.\update.exe partition system1 root.squashfs
```

成功输出示例：

```
file size is 0x23bf000
Downloading....
[update]:Cost time 11Sec
[update]:Transfer size 0x23bf000B(35MB)
[update]:mwrite success
```

> 系统分区较大，每个约需 10-15 秒。

---

## 第 6 步：组装并首次启动

1. 断开 USB 数据线
2. 重新连接内部排线
3. 将内部组件推回外壳
4. 拧好 6 颗螺丝，贴回底部橡胶垫
5. 接通电源，等待启动

首次启动可能需要 30-60 秒。启动完成后，音箱的 LED 灯会亮起。

---

## 第 7 步：连接 Wi-Fi

有两种方式：

### 方式一：Improv-WiFi（推荐）

1. 按播放键 **5 次**
2. 音箱进入 BLE 配网模式（持续 3 分钟）
3. 手机打开 [Improv-WiFi](https://www.improv-wifi.com) App
4. 选择发现的音箱设备
5. 输入 Wi-Fi 名称和密码

### 方式二：通过 TTL 串口终端

如果你焊接了 TTL 调试线，可以直接用终端配网：

```bash
/bin/wifi_connect "你的WiFi名称" "你的WiFi密码"
```

> Windows 侧串口终端可使用 [PuTTY](https://www.putty.org/) 或 [MobaXterm](https://mobaxterm.mobatek.net/)，波特率设为 115200。

---

## 第 8 步：初始配置

### 8.1 获取音箱 IP 地址

刷机后的音箱运行了 Avahi（mDNS）服务，主机名格式为 `{型号}-{序列号后4位}`，例如 `L06A-1234`。序列号可在音箱底部标签上找到。

#### 方式一：通过路由器管理页面查看（最简单）

1. 登录你的路由器管理后台（通常是 `192.168.1.1` 或 `192.168.0.1`）
2. 找到「已连接设备」或「DHCP 客户端列表」
3. 查找主机名类似 `L06A-XXXX` 的设备，其对应的 IP 地址即为音箱地址

#### 方式二：Windows 侧 mDNS 发现（推荐）

Windows 11 原生支持 mDNS，可直接使用 `.local` 域名：

```powershell
# 直接 ping .local 域名
ping L06A-XXXX.local

# 成功后会显示解析到的 IP 地址
# 例如: Reply from 192.168.1.40: bytes=32 time=3ms TTL=64
```

> `XXXX` 替换为你音箱序列号的后 4 位。

#### 方式三：WSL2 侧 mDNS 发现

```bash
# 安装 avahi 工具
sudo apt install -y avahi-utils

# 搜索局域网中的 xiaoai 服务
avahi-browse -rpt _xiaoai._tcp

# 或者直接 ping
ping L06A-XXXX.local
```

> WSL2 的网络在镜像模式（mirrored）下可直接访问局域网。如果你使用的是 NAT 模式（默认），mDNS 可能无法发现设备，建议用方式一或方式二。
>
> 检查 WSL2 网络模式：查看 `%USERPROFILE%\.wslconfig` 文件中是否有 `networkingMode=mirrored`。

#### 方式四：PowerShell 扫描网段

```powershell
# 扫描局域网中哪些 IP 开放了 80 端口（Web UI）
1..254 | ForEach-Object -Parallel {
    $ip = "192.168.1.$_"
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $tcp.ConnectAsync($ip, 80).Wait(200) | Out-Null
        if ($tcp.Connected) { Write-Output "$ip :80 open" }
    } catch {} finally { $tcp.Dispose() }
} -ThrottleLimit 50
```

> 将 `192.168.1` 替换为你实际的网段前缀。

#### 方式五：通过 TTL 串口终端查看

如果你焊接了 TTL 调试线并有终端连接，直接在音箱上执行：

```bash
ifconfig wlan0
```

#### 方式六：通过 Home Assistant 自动发现

如果你已安装 `custom_components/xiaoai_assist` 自定义集成，Home Assistant 会通过 Zeroconf 自动发现局域网中的音箱，无需手动输入 IP。

---

获取到 IP 地址后，在 **Windows 浏览器**中打开 Web 管理界面：

```
http://<音箱IP地址>
```

例如：`http://192.168.1.40` 或 `http://L06A-1234.local`

### 8.2 SSH 登录

可在 **Windows PowerShell** 或 **WSL2 终端**中 SSH 连接音箱：

```bash
ssh root@<音箱IP地址>
# 默认密码: root
```

也可以使用 `.local` 域名：

```bash
ssh root@L06A-XXXX.local
```

> WSL2 NAT 模式下 SSH 也可以正常工作，因为 WSL2 可以通过 Windows 宿主机的网络访问局域网设备。

首次登录后建议立即：

1. **修改密码**（busybox 的 passwd 不能直接用，需手动操作）：

```bash
# 生成新密码的哈希
openssl passwd -5 "你的新密码"
# 将输出的哈希替换 /etc/shadow 中 root 行的第二个字段
```

2. **配置 SSH 密钥**（推荐，防止被锁在外面）：

```bash
mkdir -p /root/.ssh
# 方法一：从 GitHub 导入公钥
curl https://github.com/你的用户名.keys > /root/.ssh/authorized_keys
# 方法二：手动粘贴公钥
echo "ssh-rsa AAAA..." > /root/.ssh/authorized_keys

chmod 600 /root/.ssh/authorized_keys
```

> 如果从 WSL2 侧推送密钥，也可以：
> ```bash
> # 在 WSL2 中执行
> ssh-copy-id root@<音箱IP地址>
> ```

### 8.3 连接 Home Assistant

1. 在 Web UI 中点击连接 Home Assistant
2. 输入你的 HA 地址（如 `https://hass.example.net`）
3. 完成 OAuth 认证流程
4. 选择 STT 提供者（如 `stt.faster_whisper`）
5. 选择唤醒词（如 `alexa`、`hey google`）

或者通过 SSH 手动编辑配置文件：

```bash
# 编辑 /data/listener
HA_URL="https://hass.example.net"
HA_TOKEN="你的长期访问令牌"
HA_STT_PROVIDER=stt.faster_whisper
STT_RATE=16000
WORD=alexa
STT_LANGUAGE=en
```

### 8.4 蓝牙配对

按播放键 **3 次**，音箱进入蓝牙配对模式（持续 45 秒）。

在手机或电脑蓝牙设置中搜索并连接。

修改蓝牙显示名称：

```bash
# 编辑蓝牙配置
vi /data/bt/bluez/bluetooth/main.conf
# 修改 Name 字段

# 重启蓝牙服务
/etc/init.d/bluetoothd restart
```

---

## （可选）自行构建固件

如果你想修改补丁内容或自行编译，以下步骤在 **WSL2** 中完成。

### 1. 确认环境

```bash
# 确认项目在 WSL2 原生路径下
cd ~/xiaoai-patch

# 确认依赖已安装
sudo apt install -y squashfs-tools make rsync

# 确认 Docker 可用
docker --version
```

### 2. 编译 ARM 软件包

```bash
# 构建 Docker 编译环境
docker build -t xiaoai-patch packages

# 运行编译（挂载当前目录到容器内）
# 耗时 1 小时以上，建议用 screen 或 tmux 防止 SSH 断连
docker run -it -v $PWD:/xiaoai xiaoai-patch
```

### 3. 构建固件镜像

```bash
# 一步完成：解压 → 补丁 → 构建
sudo make clean all FILE=image-mtd4 MODEL=lx06

# 或分步执行
sudo make extract FILE=image-mtd4
sudo make patch MODEL=lx06
sudo make build MODEL=lx06
sudo make release MODEL=lx06
```

生成的固件位于 `release/lx06/` 目录下。

### 4. 将固件复制到 Windows 侧用于刷机

```bash
# 方法一：直接访问 WSL2 文件
# 在 Windows 资源管理器地址栏输入：
# \\wsl$\Ubuntu\home\你的用户名\xiaoai-patch\release\lx06\

# 方法二：复制到 Windows 目录
cp release/lx06/*.squashfs /mnt/c/Firmware/root.squashfs
```

然后在 Windows 侧按第 2-5 步执行刷机。

---

## 日常使用速查

### 按键功能

| 操作 | 功能 |
|------|------|
| 按 1 次播放键 | 播放/暂停（优先级：蓝牙 > MPD > Shairport-Sync） |
| 按 2 次播放键 | 触发语音助手（唤醒词） |
| 按 3 次播放键 | 蓝牙配对模式（45 秒） |
| 按 5 次播放键 | Wi-Fi 配网模式（3 分钟） |
| 长按 5 秒 | 切换启动分区指示 |
| 长按 8.5 秒 | 切换启动分区并重启 |

### 管理服务

通过 Web API 管理音箱上运行的服务（在 Windows 浏览器或 WSL2 终端中均可）：

```bash
# 查看所有可管理的服务
curl http://<音箱IP>/services

# 启动/停止/重启服务
curl http://<音箱IP>/services/mpd/start
curl http://<音箱IP>/services/mpd/stop
curl http://<音箱IP>/services/mpd/restart
```

可管理的服务包括：adbd、alarm、avahi-daemon、bluetooth、wireless、dhcpc、dropbear、listener、mpd、upmpdcli、shairport-sync、snapclient、snapserver、triggerhappy。

### OTA 更新

刷机完成后，以后的版本更新无需再拆机，直接在音箱上执行：

```bash
# SSH 进入音箱后执行
/bin/update.sh

# 或指定本地固件文件
/bin/update.sh /tmp/mico_firmware_xxx.tar
```

更新流程：下载固件 → 校验哈希 → 刷写到非活动分区 → 切换启动分区 → 自动重启。

### 音乐播放

```bash
# 播放本地音频文件
miplay /path/to/music.mp3

# 通过 TTS 朗读文字
speak "hello world"

# 调节音量（0-100）
volume 50
```

AirPlay 投送：在 iPhone/Mac 上选择 AirPlay 设备，应能发现音箱。Windows 11 连接蓝牙后也可直接作为蓝牙音箱使用。

---

## 故障排查

### 语音助手不工作

1. 检查 Home Assistant 中 STT 服务是否正常运行
2. 检查 `/data/listener` 配置是否正确
3. 检查 `STT_LANGUAGE` 值是否匹配 STT 提供者（如 `en`、`es-ES`、`ca-ES`）
4. 查看日志：`cat /tmp/stt.log` 和 `cat /tmp/stt.json`
5. 确认系统时间正确：`ntpd -q -p pool.ntp.org`

### 无法连接 Wi-Fi

1. 确认 Wi-Fi 为 2.4GHz 频段（L06A 不支持 5GHz）
2. 通过串口终端手动连接：`/bin/wifi_connect "SSID" "PASSWORD"`
3. 检查 wireless 服务状态：`/etc/init.d/wireless status`

### WSL2 无法 SSH 到音箱

1. 确认音箱与 Windows 宿主机在同一局域网
2. 在 **Windows PowerShell** 中先测试连通性：`ping <音箱IP>`
3. 如果 Windows 能 ping 通但 WSL2 不行，检查 WSL2 网络模式：
   ```powershell
   # 查看 WSL2 网络模式
   cat $env:USERPROFILE\.wslconfig
   ```
4. 推荐切换到镜像网络模式（在 `%USERPROFILE%\.wslconfig` 中）：
   ```ini
   [wsl2]
   networkingMode=mirrored
   ```
   保存后执行 `wsl --shutdown` 重启 WSL2。

### Windows 侧 update.exe 无法识别音箱

1. 检查设备管理器中是否有未知 USB 设备或感叹号
2. 确认 WorldCup 驱动已安装
3. 换一根 Micro USB 数据线（排除仅充电线）
4. 尝试电脑上不同的 USB 口（优先 USB 2.0 口）
5. 通电后立即反复执行 `update.exe identify`，时机很关键

### 音箱变砖（无法启动）

如果你设置了 `bootdelay=15` 并焊接了 TTL 串口线：

1. 用 PuTTY 或 MobaXterm 连接串口（波特率 115200）
2. 通电后在 15 秒内按任意键中断 Uboot
3. 在 Uboot 中切换到另一个启动分区：

```
setenv boot_part boot1
saveenv
reset
```

如果两个分区都损坏，需要通过 USB 刷入备份的 mtd 镜像恢复。

### 如何恢复原始固件

使用第 4 步备份的文件，重新进入刷机模式后（Windows PowerShell）：

```powershell
.\update.exe partition boot0 mtd2.img
.\update.exe partition boot1 mtd3.img
.\update.exe partition system0 mtd4.img
.\update.exe partition system1 mtd5.img
```
