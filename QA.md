# 常见问题（Q&A）

## Q: 为什么音箱有两个内核分区（boot0/boot1）和两个系统分区（system0/system1）？

这是嵌入式设备中常见的 **A/B 双分区方案**（A/B Partition Scheme）。

### 分区布局

```
┌─────────────────────────────────────┐
│           Uboot 引导程序             │
│         boot_part = boot0            │  ← 决定从哪边启动
└──────────┬──────────────────┬────────┘
           ▼                  ▼
   ┌──────────────┐   ┌──────────────┐
   │  A 槽 (活动)  │   │  B 槽 (备用)  │
   │  boot0 内核   │   │  boot1 内核   │
   │  system0 系统 │   │  system1 系统 │
   └──────────────┘   └──────────────┘
         当前运行            OTA 写入这里
```

音箱同一时间只从**一个槽**启动，另一个槽空闲。

### 这样设计的三个好处

**1. OTA 更新不会变砖**

更新时，新固件写入非活动槽，当前系统继续正常运行不受影响：

```
当前从 A 槽运行
    ↓
OTA 将新固件写入 B 槽（system1）  ← 此时 A 槽完好
    ↓
切换 boot_part = boot1
    ↓
重启，从 B 槽启动
```

如果 OTA 过程中断电或下载中断，A 槽完全不受影响，音箱照常使用。

**2. 启动失败可自动回退**

Uboot 中内置了失败计数逻辑：

```
boot_failed = if boot_failcnt == 1, switch to boot1;
              if boot_failcnt == 2, switch to boot0
```

如果新固件启动失败，Uboot 会自动切回上一个正常的槽，设备不会变砖。

**3. 手动恢复简单**

万一出问题，通过 TTL 串口进入 Uboot 后手动切换即可：

```
setenv boot_part boot0   # 切回 A 槽
saveenv
reset
```

这也是刷机指南中设置 `bootdelay=15` 的原因——给你 15 秒窗口中断启动进入 Uboot。

### 为什么首次刷机时 A/B 都要刷？

```powershell
.\update.exe partition boot0 boot.img
.\update.exe partition boot1 boot.img
.\update.exe partition system0 root.squashfs
.\update.exe partition system1 root.squashfs
```

首次刷机是全新替换，两个槽都写入自定义固件，确保无论从哪个槽启动都是新系统。之后的 OTA 更新（`/bin/update.sh`）就只需写入非活动槽：

```bash
get_boot               # 检测当前从哪个槽启动
set_target_partitions  # 设置目标为另一个槽
flash_image            # 刷写到非活动槽
switch_boot            # 切换启动标志
reboot                 # 重启进入新系统
```

---

## Q: 如何在 Windows 11 + WSL2 环境下构建自己的固件镜像？

构建分为三个阶段，全部在 **WSL2** 中完成。

### 前置条件

```bash
# 1. 确认项目在 WSL2 原生路径下（不要放在 /mnt/c/ 下，否则大小写不敏感）
cd ~/xiaoai-patch

# 2. 安装构建依赖
sudo apt update
sudo apt install -y squashfs-tools make rsync jq

# 3. 确认 Docker 可用
docker --version
docker run --rm hello-world
```

> Docker 推荐方案：安装 [Docker Desktop for Windows](https://www.docker.com/products/docker-desktop/) 并启用 WSL2 后端集成，或直接在 WSL2 内安装 Docker Engine。

### 阶段一：编译 ARM 软件包（约 1-2 小时）

在 Docker 容器中交叉编译全部约 183 个 ARM 软件包：

```bash
# 构建 Docker 编译环境（基于 Ubuntu 20.04，首次约 5-10 分钟）
docker build -t xiaoai-patch packages

# 启动编译（将当前目录挂载到容器内的 /xiaoai）
docker run -it -v $PWD:/xiaoai xiaoai-patch
```

> **警告**：必须在 Docker 中执行。`packages.sh` 会修改系统文件，直接在 WSL2 宿主机运行可能破坏你的环境。

编译完成后，生成的软件包位于：

```
build-packages/s2t/armv7/    # 编译产物（二进制、库、配置文件）
build-packages/targets/       # 打包后的 tar.gz
```

#### 编译顺序

```
update-libs → update-binaries → support → jq → services → music → improv → getevent → core_api → aec-cmdline → screen
```

#### 自定义软件包

编辑 `packages.sh` 末尾的 `PACKAGES_TO_BUILD` 变量可以增减要编译的软件包：

```bash
# packages.sh 第 705 行
PACKAGES_TO_BUILD="update-libs update-binaries support jq services music improv getevent core_api aec-cmdline screen"
```

每个软件包的定义在 `packages/` 目录下对应的子目录中，核心文件是 `package.mk`。

### 阶段二：获取原始 rootfs 并打补丁

有两种方式获取原始 rootfs：

#### 方式 A：从 Docker 镜像拉取（推荐，无需实体音箱备份）

```bash
# 从 GitHub Container Registry 拉取基础 rootfs 镜像
sudo make pull MODEL=lx06
```

这会从 `ghcr.io/duhow/xiaoai-patch/lx06:base` 拉取预打包的原始 rootfs，解压到 `squashfs-root/` 目录。

#### 方式 B：从音箱备份的 mtd 镜像提取

```bash
# 用你备份的 system0 分区镜像
sudo make extract FILE=/path/to/mtd4.img
```

#### 执行补丁

```bash
sudo make patch MODEL=lx06
```

补丁脚本按编号顺序执行（`scripts/00_start.sh` → `scripts/99_end.sh`），一共 18 个步骤：

| 脚本 | 说明 |
|------|------|
| `00_start.sh` | 打印构建信息 |
| `10_apply_patches.sh` | 应用 patches/ 目录下的 .patch 文件 |
| `11_ssh_keys.sh` | 配置 SSH 密钥 |
| `12_root_password_factory.sh` | 设置默认 root 密码 |
| `20_disable_services.sh` | 移除约 40 个小米服务符号链接 |
| `24_remove_property_bin.sh` | 删除约 100 个专有二进制文件和库 |
| `27_patch_hostname.sh` | 修改主机名格式 |
| `30_update_cacerts.sh` | 更新 CA 证书 |
| `40_sounds.sh` | 替换中文语音提示音 |
| `92_copy_build_packages.sh` | 将阶段一编译的软件包复制到 rootfs |
| `93_include.sh` | 处理共享库包含 |
| `93_profile.sh` | 设置 PATH 环境变量 |
| `94_copy_bin.sh` | 复制 bin/ 目录的工具脚本 |
| `95_add_shell_bash.sh` | 添加 bash shell |
| `96_compact_libs.sh` | 优化共享库（去重、符号链接） |
| `98_buildinfo.sh` | 写入构建信息 |
| `99_end.sh` | 标记完成 |

#### 自定义补丁

- **通用补丁**：放在 `patches/` 根目录，所有型号都会应用
- **型号专用补丁**：放在 `patches/lx06/` 目录，仅 LX06/L06A 应用
- 补丁按文件名数字前缀排序执行

### 阶段三：构建 squashfs 镜像

```bash
# 构建镜像
sudo make build MODEL=lx06

# 打包为可发布的固件包（含 metadata、update.sh）
sudo make release MODEL=lx06
```

或者一步到位：

```bash
sudo make clean all FILE=mtd4.img MODEL=lx06
# 等价于：clean → extract → patch → build → release
```

构建完成后，生成的文件位于 `release/lx06/` 目录下：

```
release/lx06/
├── image-YYMMDD-HHMM           # squashfs 镜像（即 root.squashfs）
├── latest -> image-YYMMDD-HHMM # 符号链接指向最新构建
└── mico_firmware_XXXXXXX_YYMMDD_lx06.tar  # 完整固件包（含 OTA 更新所需的全部文件）
```

镜像约束（超过会构建失败）：

L06A 使用 `MODEL=lx06` 构建，最大镜像大小 **40 MB**，压缩格式 **xz**。

### 阶段四：将固件传到 Windows 侧刷机

```bash
# 方式一：复制到 Windows 目录
cp release/lx06/latest /mnt/c/Firmware/root.squashfs

# 方式二：在 Windows 资源管理器中直接访问 WSL2 文件
# 地址栏输入: \\wsl$\Ubuntu\home\你的用户名\xiaoai-patch\release\lx06\
```

然后在 Windows PowerShell 中按刷机指南的第 2-5 步操作。

### 完整操作示例（从零开始）

```bash
# === 在 WSL2 中 ===

cd ~/xiaoai-patch

# 1. 编译软件包（Docker 内，约 1-2 小时）
docker build -t xiaoai-patch packages
docker run -it -v $PWD:/xiaoai xiaoai-patch

# 2. 拉取原始 rootfs + 打补丁 + 构建镜像
sudo make clean
sudo make pull MODEL=lx06
sudo make patch MODEL=lx06
sudo make build MODEL=lx06
sudo make release MODEL=lx06

# 3. 复制到 Windows 侧
cp release/lx06/latest /mnt/c/Firmware/root.squashfs
```

```powershell
# === 在 Windows PowerShell 中 ===

cd C:\Firmware
.\update.exe partition system0 root.squashfs
.\update.exe partition system1 root.squashfs
```
