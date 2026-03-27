# Audio Input-to-Speaker Call Chain

## Architecture Overview

This is a **custom rootfs build system** for the Xiaomi L06A speaker. Audio is built on **ALSA** (kernel drivers from stock Amlogic Linux) plus open-source userspace services.

**代码层次**: 本项目不含 C 级驱动源码（硬件驱动在内核中）。可追踪的代码全部是 **shell 脚本** 和 **Python**，通过调用外部 CLI 工具（amixer, arecord, sox, ffmpeg, curl, mpg123, aplay 等）操作 ALSA。

---

## 1. ALSA 路由配置（音频链路基础）

### 1.1 调用链路

```
patches/24_alsa_change_default.patch  →  修改 /etc/asound.conf
patches/lx06/25_alsa_remove_dts.patch →  修改 /etc/asound.conf (LX06 专用)
```

### 1.2 具体函数/配置

**播放路由** (`/etc/asound.conf` 被 patch 后):
```
pcm.!default            # 入口 PCM 设备
  type asym              # 播放和录音使用不同路径
  playback.pcm "general" # 播放 → general
  capture.pcm "mico_record" # 录音 → mico_record

pcm.general             # 第二层
  type plug
  slave.pcm
    type softvol         # 软件音量控制
    slave.pcm dmixer     # → dmixer (LX06 patch: dtsaudio → dmixer)
    control.name "mysoftvol"  # 音量控制名
    control.card 0

pcm.dmixer              # 第三层 (dmix 混音器)
  type dmix
  slave.pcm "hw:0,0"    # → 硬件声卡 0，子设备 0
```

**录音路由**:
```
pcm.mico_record → hw:0 (硬件麦克风阵列)
pcm.rnnoise     → LADSPA(noise_suppressor_stereo) → mico_record  # 可选降噪
```

### 1.3 定位方法

```sh
# 在设备上查看实际 ALSA 配置
cat /etc/asound.conf

# 列出所有 ALSA PCM 设备
aplay -L
arecord -L

# 列出硬件设备
aplay -l
arecord -l

# 查看所有 mixer 控制
amixer contents
```

---

## 2. 麦克风采集链路（Audio Input）

### 2.1 调用链路

```
[硬件 PDM 麦克风阵列, 8ch]
    │
    ▼
packages/porcupine/config/launcher:182-186  ── 初始化 PDM 时钟和增益
    │  amixer sset 'pdm dclk' 'pdm dclk 3.072m, support 8k/16k/32k/48k'
    │  amixer sset 'HCIC shift gain from coeff' 'shift with -0x4'
    │
    ▼
packages/porcupine/config/launcher:204  ── Porcupine 热词检测 (常驻循环)
    │  /usr/bin/porcupine /usr/lib/libpv_porcupine.so model.pv keyword.ppn $SENSITIVITY $MIC
    │
    │  [检测到唤醒词 → 返回 exit code 0]
    │
    ▼
packages/porcupine/config/launcher:221  ── 发送 ubus 唤醒事件
    │  ubus send wakeword '{"name": "${WORD}"}'
    │
    ▼
packages/porcupine/config/launcher:226-229  ── 降低音量避免回声
    │  current_volume()   → amixer get mysoftvol | awk...  (launcher:47)
    │  set_volume()       → amixer set mysoftvol/bluetooth $VOL  (launcher:48-53)
    │
    ▼
packages/porcupine/config/launcher:233  ── 播放唤醒提示音
    │  miplay sound ${NOTIFY_SOUND}  → bin/miplay (见第 5 节)
    │
    ▼
packages/porcupine/config/launcher:244-251  ── 录音 + 转码 + STT 上传 (单个管道)
    │
    │  第1段: 录音
    │    sox: timeout $TIME rec -q -t alsa $MIC -b 16 -c $CH -r 16000 -e signed-integer -t wav - silence ...
    │    或 arecord: arecord -N -D$MIC -d $TIME -f S16_LE -c $CH -r 16000 -
    │                                                          (launcher:170-174)
    │  第2段: tee 保存原始录音
    │    tee /tmp/input.wav
    │
    │  第3段: 格式转换
    │    ffmpeg -i - -f $STT_FORMAT -ac $STT_CHANNEL -ar $STT_RATE -y -
    │
    │  第4段: tee 保存 STT 音频
    │    tee /tmp/stt.wav
    │
    │  第5段: 上传到 Home Assistant STT
    │    curl -H "X-Speech-Content: format=...; channel=...; ..."
    │         -H "Authorization: Bearer ${HA_TOKEN}"
    │         -XPOST -T - ${HA_URL}/api/stt/${HA_STT_PROVIDER}
```

### 2.2 具体函数定位

| 函数/代码块 | 文件:行号 | 作用 |
|---|---|---|
| PDM 时钟初始化 | `launcher:182-186` | `amixer sset 'pdm dclk'`，LX06 设置 8 通道 |
| `check_date()` | `launcher:55-76` | NTP 时间同步，确保 TLS 证书有效 |
| `get_stt_settings()` | `launcher:97-144` | 从 HA 获取 STT 参数 (采样率/通道/格式) |
| `current_volume()` | `launcher:47` | `amixer get mysoftvol` 获取当前音量 |
| `set_volume()` | `launcher:48-53` | `amixer set mysoftvol/bluetooth $VOL` |
| `RECORD_COMMAND` 选择 | `launcher:169-175` | sox 优先，arecord 备选 |
| 录音+STT 管道 | `launcher:244-251` | `sox \| tee \| ffmpeg \| tee \| curl` |
| STT 结果解析 | `launcher:262` | `jq -r .result /tmp/stt.json` |
| `intent_run()` | `launcher:146-167` | 本地 intent 执行 (蓝牙配对/暂停/音量) |
| TTS 回复 | `launcher:294-308` | `${SPEAK} "${TTS_TEXT}"` → tts_google 或 speak |
| 音量恢复 | `launcher:323` | `set_volume $SAVED_VOL` |

### 2.3 定位方法

```sh
# 在设备上查看 Porcupine 进程
ps | grep porcupine

# 查看实时 STT 日志
tail -f /tmp/stt.log

# 查看内核日志中的 STT 消息
dmesg | grep stt

# 手动测试录音
arecord -Dmico_record -d 3 -f S16_LE -c 1 -r 16000 /tmp/test.wav
aplay /tmp/test.wav

# 手动触发唤醒词 (通过 API)
curl http://localhost/wake

# 手动触发唤醒词 (通过信号)
kill -SIGINT $(pgrep -x /usr/bin/porcupine)
```

---

## 3. 语音对话链路（STT → Conversation → TTS）

### 3.1 调用链路

```
packages/porcupine/config/launcher:265-314

STT 成功 (launcher:262):
    │  STT_TEXT = jq -r .text /tmp/stt.json | tr -d '.' | awk...  (launcher:267)
    │
    ├─→ 本地 Intent 检查 (launcher:276-284):
    │     curl -fs -XPOST -F "text=${STT_TEXT}" localhost/intent
    │         → api/intents.py: intents Blueprint
    │     如果匹配 → intent_run() (launcher:146-167)
    │       ├── "BluetoothPair"     → /bin/bluetooth_pair &
    │       ├── "BluetoothDisconnect" → bluetoothctl disconnect
    │       ├── "Pause"             → /bin/play_button
    │       ├── "VolumeUp"          → SAVED_VOL += 10
    │       └── "VolumeDown"        → SAVED_VOL -= 15
    │
    └─→ HA Conversation API (launcher:287-291):
          curl -H "Authorization: Bearer ${HA_TOKEN}"
               -d '{"language":"${STT_LANGUAGE}","text":"${STT_TEXT}"}'
               -XPOST ${HA_URL}/api/conversation/process
          │
          ▼
        TTS 回复 (launcher:297):
          TTS_TEXT = echo $RESPONSE | jq -r .response.speech.plain.speech
          │
          ▼
        语音播报 (launcher:308):
          ${SPEAK} "${TTS_TEXT}"
            │
            ├── SPEAK=tts_google → bin/tts_google (见 3.2)
            └── SPEAK=speak      → bin/speak (见 3.3)
```

### 3.2 Google TTS 函数链 (`bin/tts_google`)

```
bin/tts_google "${TTS_TEXT}"
    │
    ├── :7    TEXT 参数处理，空格→"+"
    ├── :10   加载 /data/tts.conf (LANGUAGE 变量)
    ├── :18   HASH = md5sum(TEXT)-LANGUAGE，用于缓存
    ├── :21-22 URL 编码 (sed 替换西文特殊字符)
    ├── :28-37 下载 TTS (如果缓存不存在):
    │     curl -o "/tmp/tts/${HASH}.mp3" -A "Chrome/87.0.4280.88" -sLk
    │       "https://translate.google.com/translate_tts?ie=UTF-8&client=tw-ob&tl=${LANGUAGE}&q=${TEXT}"
    │     错误检查: 文件 < 2000B 且含 "Error 400" → 删除并退出
    │
    └── :42   播放:
          /bin/miplay "/tmp/tts/${HASH}.mp3" -w  (同步等待)
```

### 3.3 espeak 本地 TTS 函数链 (`bin/speak`)

```
bin/speak "${TTS_TEXT}"
    │
    ├── :7   加载 /data/tts.conf (LANGUAGE 变量)
    ├── :13  LED 指示: /bin/show_led 1
    │
    └── :16  管道播放:
          /usr/bin/espeak --stdout ${ESPEAK_OPTS} "$TEXT" | /usr/bin/aplay -Dnotify
                                                            └── ALSA 设备 "notify" → hw:0
```

### 3.4 定位方法

```sh
# 查看 Intent 配置
ls /data/intents/ 或查看 api/intents.py 中加载的 YAML

# 手动测试 TTS
tts_google "hello world"
speak "hello world"

# 查看 TTS 缓存
ls -la /tmp/tts/

# 手动测试 Conversation API
curl -H "Authorization: Bearer $TOKEN" \
     -H "Content-Type: application/json" \
     -d '{"language":"en","text":"turn on the light"}' \
     http://HA_IP:8123/api/conversation/process
```

---

## 4. 音量控制链路

### 4.1 Shell 脚本调用链 (`bin/volume`)

```
bin/volume [up|down|get|color|+N|-N|N]
    │
    ├── :4   current_volume()
    │          amixer get mysoftvol | awk '$0~/%/{print $4}' | tr -d '[]%' | head -n1
    │
    ├── :7-8   "up"   → VOL="3%+"
    ├── :9-10  "down" → VOL="4%-"
    ├── :14-16 "get"  → echo current_volume() 并返回
    ├── :17-22 "+N/-N" → 当前音量 ± N，转换为 0-255
    ├── :23-25 "N"    → 直接设置为 N% (0-100 → 0-255)
    │
    ├── :31-35 设置所有 mixer:
    │     for SRC in bluetooth mysoftvol notifyvol 'headphone volume'; do
    │       amixer set "$SRC" $VOL &>/dev/null &
    │     done
    │
    ├── :37   播放音量提示音:
    │     miplay sound volume &  → bin/miplay /usr/share/sound/volume.mp3
    │
    └── :41-88 LED 环显示:
          CURVOL = current_volume()
          LEDSYS = /sys/devices/i2c-0/0-003a/led_rgb  (或 0-0023 for ET6037)
          LEDMAX = 17  (18 颗 LED, ID 0-17)
          AMOUNT = 1 + CURVOL * 17 / 100
          for LED in 10..17 0..9:   # 从播放按钮位置开始
            echo ${LED} ${COLOR} > ${LEDSYS}
          5 秒后自动熄灭 LED (后台 sleep)
```

### 4.2 Python API 调用链 (`api/main.py` + `api/utils.py`)

```
HTTP GET /volume  →  main.py:173 get_volume_level()
    │   for mixer in const.volume_controls:  # {mysoftvol, headphone volume, notifyvol, bluetooth}
    │     utils.get_volume(mixer)
    │       → subprocess.run(['amixer', 'get', mixer])  (utils.py:57)
    │       → re.search(r'\[([0-9]+)%\]', stdout)       (utils.py:59)
    │
HTTP POST /volume  →  main.py:183 set_volume_level()
    │   mixer = request.form.get('mixer', 'mysoftvol')
    │   volume = int(request.form.get('volume', 0))  # 0-100
    │   utils.set_volume(mixer, volume)
    │     → volume = volume * 255 / 100               (utils.py:69)
    │     → subprocess.run(['amixer', 'set', mixer, f'{volume}'])  (utils.py:76)
```

### 4.3 定位方法

```sh
# 查看所有 mixer 当前值
amixer
amixer get mysoftvol
amixer get 'headphone volume'

# 手动设置音量
amixer set mysoftvol 128    # 约 50%

# 查看 LED 驱动
ls /sys/devices/i2c-0/0-003a/
echo "0 0x00FF00" > /sys/devices/i2c-0/0-003a/led_rgb  # LED 0 设为绿色

# 通过 API 控制音量
curl http://localhost/volume
curl -XPOST -d "volume=50&mixer=mysoftvol" http://localhost/volume
```

---

## 5. 音频播放工具链路 (`bin/miplay`)

### 5.1 调用链路

```
bin/miplay <FILE> [-w] [OUTPUT]
    │
    ├── :10-23 命令兼容层:
    │     miplayer -f FILE  → FILE=$2
    │     mphelper tone FILE → FILE=$2
    │     miplay sound NAME → 搜索 /usr/share/sound/NAME.{opus,ogg,mp3,flac,wav,wave}
    │
    ├── :30-31 输出设备:
    │     默认 OUTPUT="notify"
    │     可通过第3参数指定其他 ALSA 设备
    │
    ├── :39   获取文件扩展名: EXTENSION = basename | cut -d'.' -f2
    │
    ├── :41-53 根据格式选择播放器:
    │     mp3      → "mpg123 -q -a ${OUTPUT} ${FILE}"
    │     ogg/opus/flac → "ogg123 -q -d alsa -o dev:${OUTPUT} ${FILE}"
    │     wav/wave → "aplay -D${OUTPUT} ${FILE}"
    │
    └── :57-61 执行:
          -w 参数 → 前台同步播放 ($COMMAND)
          默认    → 后台异步播放 ($COMMAND &)
```

### 5.2 ALSA 设备映射

```
ALSA "notify" 设备 → asound.conf 中定义的 notifyvol 播放链
    → softvol(notifyvol) → dmixer → hw:0 → 扬声器

ALSA "default" 设备 → general → softvol(mysoftvol) → dmixer → hw:0 → 扬声器
```

### 5.3 定位方法

```sh
# 测试播放各种格式
miplay /usr/share/sound/wakeup2.mp3
miplay /usr/share/sound/mute.opus

# 列出可用提示音
ls /usr/share/sound/

# 指定输出设备
miplay /tmp/test.wav -w default

# 追踪进程
strace -f -e trace=open,ioctl miplay /usr/share/sound/volume.mp3
```

---

## 6. 降噪与回声消除

### 6.1 RNNoise 调用链

```
packages/rnnoise/config/alsa.conf → 安装到 /etc/alsa/conf.d/70-rnnoise.conf

pcm.rnnoise
    type plug
    slave.pcm
      type ladspa                          # ALSA LADSPA 插件
      slave.pcm mico_record                # 底层: 硬件麦克风
      path "/usr/lib/ladspa"               # 插件路径
      plugins:
        label noise_suppressor_stereo      # RNNoise LADSPA 插件
        input.controls [95]                # 降噪强度 95%
```

使用方式：将 `MIC="rnnoise"` 写入 `/data/listener` 配置文件，替代默认的 `mico_record`

### 6.2 AEC 调用链

```
packages/aec-cmdline/package.mk → 编译 aec_cmdline 工具
  链接: libasound + libspeexdsp
  功能: speex_echo_cancellation() 从麦克风信号中消除扬声器回声
```

### 6.3 定位方法

```sh
# 检查 LADSPA 插件
ls /usr/lib/ladspa/
analyseplugin /usr/lib/ladspa/librnnoise_ladspa.so

# 测试 RNNoise 录音
arecord -Drnnoise -d 3 -f S16_LE -c 2 -r 48000 /tmp/rnnoise_test.wav

# 检查 AEC 工具
which aec_cmdline
aec_cmdline --help
```

---

## 7. 硬件按键链路

### 7.1 Triggerhappy 事件映射

```
/dev/input/event* → triggerhappy 守护进程 → 配置文件匹配:

packages/triggerhappy/config/volume.conf:
  KEY_VOLUMEUP    1  /bin/volume down      # 注意: 硬件按键映射是反的
  KEY_MENU        1  /bin/volume up
  KEY_VOLUMEDOWN  1  /bin/play_button

packages/porcupine/config/triggerhappy.conf:
  KEY_HOME        1  /etc/init.d/listener toggle

packages/mpc/config/triggerhappy.conf:
  SW_HEADPHONE_INSERT  1  mpc clear; mpc add "alsa://hw:0,1"; mpc play
  SW_LINEIN_INSERT     1  mpc clear; mpc add "alsa://hw:0,1"; mpc play
  SW_HEADPHONE_INSERT  0  mpc stop; mpc clear
  SW_LINEIN_INSERT     0  mpc stop; mpc clear
```

### 7.2 Play Button 函数链 (`bin/play_button`)

```
bin/play_button
    │
    ├── :11-29 多击计数:
    │     STATFILE=/tmp/play_button
    │     每次按下 → echo >> STATFILE
    │     每 0.3s 检查 → CLICK_COUNT == wc -l STATFILE
    │     稳定后读取总按次数
    │
    ├── :31-36 is_button_pressed():
    │     getevent -p /dev/input/event0 | grep '0072*'
    │     key 0x0072 = KEY_VOLUMEDOWN (被映射为 play)
    │
    ├── :66-83 长按检测 (每 100ms 循环):
    │     HOLD_COUNT == 85 (8.5s) → 切换分区并重启
    │       fw_env -s boot_part $bootpart → reboot
    │     HOLD_COUNT == 50 (5s) → LED 指示
    │     HOLD_COUNT 15-50 → 蓝牙断连
    │       bluetoothctl disconnect
    │
    ├── :101 1 次点击 → toggle_play_songs() (:38-62):
    │     1. bluetoothctl player.show → playing? → player.pause / player.play
    │     2. mpc status → playing/paused? → mpc toggle
    │     3. dbus-send org.gnome.ShairportSync.RemoteControl.PlayPause
    │
    ├── :102-107 2 次点击 → 触发唤醒词:
    │     kill -SIGINT $(pgrep -x /usr/bin/porcupine)
    │
    ├── :108-115 3 次点击 → 蓝牙配对:
    │     say "bluetooth pairing" &
    │     /bin/bluetooth_pair
    │
    └── :116-122 5 次点击 → WiFi 配对:
          /usr/bin/improv-wifi --timeout 3m -w /bin/wifi_connect &
```

### 7.3 定位方法

```sh
# 查看输入设备
cat /proc/bus/input/devices
getevent -p /dev/input/event0

# 实时监听按键事件
getevent /dev/input/event0

# 查看 triggerhappy 配置
ls /etc/triggerhappy/triggers.d/

# 手动触发播放切换
/bin/play_button
```

---

## 8. Listener 服务管理

### 8.1 Init 脚本调用链 (`packages/porcupine/config/porcupine.init`)

```
/etc/init.d/listener [start|stop|toggle|reload|status]
    │
    ├── start_service() (:11-28):
    │     检查 /data/listener 配置
    │     /bin/shut_led 7 &          # 关闭 mute LED
    │     miplay sound unmute         # 播放取消静音提示
    │     procd_open_instance
    │       command /usr/bin/porcupine_launcher   # → launcher 脚本
    │       respawn 3600 5 0                       # 崩溃后重启
    │     procd_close_instance
    │
    ├── stop_service() (:31-43):
    │     /bin/show_led 7 &          # 显示 mute LED
    │     killall -q /usr/bin/porcupine  # 杀掉热词进程
    │     miplay sound mute           # 播放静音提示
    │
    ├── reload_service() (:49-53):
    │     SILENT=1 stop → sleep 1 → start
    │
    ├── toggle() (:56-61):
    │     检查 PID → 运行中则 stop，否则 start
    │
    └── status() (:64-72):
          检查 /var/run/listener.pid → 返回 0/1
```

### 8.2 Web API 调用链 (`api/main.py`)

```
HTTP GET /mute  →  main.py:209 manage_listener()
    │  action = "stop"
    │  os.system('/etc/init.d/listener stop')
    │    → porcupine.init:stop_service() → killall porcupine
    │
HTTP GET /unmute  →  main.py:209 manage_listener()
    │  action = "start"
    │  os.system('/etc/init.d/listener start')
    │    → porcupine.init:start_service() → procd launch porcupine_launcher
    │
HTTP GET /wake  →  main.py:218 trigger_wake()
    │  subprocess.run(['pgrep', '-x', '/usr/bin/porcupine'])
    │  os.kill(pid, signal.SIGINT)  → Porcupine 收到 SIGINT 视为唤醒触发
```

### 8.3 定位方法

```sh
# 服务状态
/etc/init.d/listener status

# 查看进程树
ps | grep -E 'porcupine|launcher'

# 查看 procd 服务
ubus call service list '{"name":"listener"}'

# 手动切换
/etc/init.d/listener toggle
```

---

## 9. MPD 播放源链路

### 9.1 MPD 音频输出配置 (`packages/mpd/config/mpd.conf`)

```
audio_output {
    type "alsa"
    name "Speaker"
    device "default"              # → pcm.default → general → softvol → dmixer → hw:0
    mixer_device "default"
    mixer_control "mysoftvol"     # 音量通过 mysoftvol ALSA mixer 控制
}

audio_output {
    type "fifo"
    name "Snapcast"
    path "/tmp/snapfifo"          # → snapserver 读取此 FIFO
    format "48000:16:2"
    mixer_type "software"
}
```

### 9.2 MPD 控制调用

```
# 播放/暂停 (play_button 或 triggerhappy)
mpc toggle                        # toggle_play_songs() in play_button:53

# Line-In 播放 (triggerhappy)
mpc clear; mpc add "alsa://hw:0,1"; mpc play  # mpc/config/triggerhappy.conf:1

# YouTube 播放 (bin/ytplay)
bin/ytplay URL
    curl -XPOST HA_URL/api/services/media_extractor/play_media  # 提取音频 URL
    mpc add ${AUDIO_URL}; mpc play
```

### 9.3 定位方法

```sh
# MPD 状态
mpc status
mpc outputs

# 切换 Snapcast 模式
mpc disable "Speaker"; mpc enable "Snapcast"

# 查看 MPD 日志
logread | grep mpd

# MPD 数据库和播放列表
ls /data/mpd/
```

---

## 10. 完整端到端调用链总结

### 语音交互完整路径 (从唤醒到回答)

```
Step  代码位置                         调用
────  ──────                         ────
 1.   launcher:204                   /usr/bin/porcupine ... $MIC
      ↓ Porcupine 持续从 ALSA "mico_record" 读取 PCM 数据
      ↓ 检测到唤醒词 → exit 0

 2.   launcher:221                   ubus send wakeword '{"name":"alexa"}'

 3.   launcher:226-229               current_volume() → SAVED_VOL
                                     set_volume(VOLUME_DURING_STT) → amixer set 降低音量

 4.   launcher:232-234               /bin/show_led 1       (LED 蓝色呼吸)
                                     miplay sound wakeup2  (播放 "叮" 提示音)

 5.   launcher:244-251               录音管道:
                                       sox/arecord → tee input.wav
                                       → ffmpeg 转码 → tee stt.wav
                                       → curl POST HA/api/stt/faster_whisper

 6.   launcher:262                   jq -r .result stt.json → "success"?

 7.   launcher:267                   STT_TEXT = jq -r .text stt.json

 8a.  launcher:278                   curl -XPOST localhost/intent (本地 Intent)
      → api/intents.py               匹配 YAML 中的 intent → 返回动作名

 8b.  launcher:287-291               curl -XPOST HA/api/conversation/process
                                       (发送文本到 Home Assistant)

 9.   launcher:297                   TTS_TEXT = jq .response.speech.plain.speech

10.   launcher:308                   ${SPEAK} "${TTS_TEXT}"
      → bin/tts_google:29              curl Google TTS → /tmp/tts/HASH.mp3
      → bin/tts_google:42              /bin/miplay FILE -w
      → bin/miplay:44                    mpg123 -q -a notify FILE
                                         → ALSA "notify" → hw:0 → 扬声器

11.   launcher:323                   set_volume(SAVED_VOL) → amixer set 恢复音量
```

### 定位任意节点的通用方法

| 目标 | 命令 |
|------|------|
| 查看运行中的音频进程 | `ps \| grep -E 'mpd\|mpg123\|aplay\|ogg123\|porcupine\|shairport\|squeezelite\|snapclient\|bluealsa'` |
| 追踪系统调用 | `strace -fp PID -e trace=open,read,write,ioctl` |
| 追踪 ALSA 调用 | `strace -fp PID -e trace=ioctl 2>&1 \| grep -i snd` |
| 查看 ALSA 打开的 PCM | `ls /proc/asound/card0/pcm*/sub*/status` |
| 查看 PCM 流状态 | `cat /proc/asound/card0/pcm0p/sub0/status` |
| 查看 mixer 事件 | `amixer events` |
| 网络层 (STT/TTS) | `tcpdump -i wlan0 -A port 8123 \| grep -E 'stt\|conversation'` |
| 查看 ubus 事件 | `ubus listen` |
| 查看 triggerhappy 处理 | `thd --dump /dev/input/event0` |
| 整体日志 | `logread -f` |

---

## 附录：文档中涉及的语言、语法与术语详解

本文档涉及 **7 种技术语言/语法** 和大量领域术语，以下逐一解释。

---

### A. 涉及的编程/配置语言

#### A.1 Shell 脚本 (POSIX sh / Bash)

本项目的核心控制逻辑全部由 Shell 脚本实现（非 C/C++）。

```sh
#!/bin/sh                          # shebang 行，指定用 /bin/sh 解释器执行
VARIABLE="value"                   # 变量赋值（等号两边不能有空格）
command_exists(){ command -v $1 >/dev/null; }  # 函数定义：检查某命令是否存在
$(cmd)                             # 命令替换：执行 cmd 并将其输出作为字符串
$((expr))                          # 算术运算：如 $((HOLD_COUNT + 1))
cmd1 | cmd2 | cmd3                 # 管道：cmd1 的标准输出作为 cmd2 的标准输入
cmd &                              # 后台执行：不等待命令完成
cmd &>/dev/null                    # 将标准输出和标准错误都重定向到 /dev/null（丢弃）
[ "$A" = "B" ]                     # 条件测试：字符串比较
-f "$FILE"                         # 测试文件是否存在
-n "$VAR"                          # 测试变量是否非空
-z "$VAR"                          # 测试变量是否为空
for X in a b c; do ... done        # 循环
. /data/tts.conf                   # source 命令：在当前 shell 中执行该文件（加载变量）
exit                               # 退出脚本
```

**文档中涉及的脚本文件**：
- `bin/volume` — 音量控制
- `bin/miplay` — 音频文件播放
- `bin/play_button` — 多击按键处理
- `bin/speak` — 本地 TTS 播放
- `bin/tts_google` — Google TTS 下载并播放
- `packages/porcupine/config/launcher` — 语音助手主循环（最核心的脚本）

#### A.2 ALSA 配置语法 (asound.conf)

ALSA (Advanced Linux Sound Architecture) 的用户空间配置文件，定义虚拟声卡设备和音频路由。

```
pcm.NAME {              # 定义一个名为 NAME 的 PCM（音频流）设备
    type TYPE            # 设备类型，决定这个设备的行为
    slave.pcm "TARGET"   # 下游设备：音频数据发到哪里去
    ...
}
```

**本文档用到的 ALSA 设备类型**：

| type | 含义 | 文档中的用法 |
|------|------|-------------|
| `asym` | 非对称设备：播放和录音使用不同的子设备 | `pcm.!default` 将播放路由到 `general`，录音路由到 `mico_record` |
| `plug` | 格式转换插件：自动做采样率/通道数/位深的转换 | `pcm.general` 和 `pcm.rnnoise` 使用 |
| `softvol` | 软件音量控制：在 PCM 数据上做乘法来调节音量 | `mysoftvol`（主音量）、`notifyvol`（通知音量）、`bluetooth`（蓝牙音量） |
| `dmix` | 混音器：允许多个程序同时向同一声卡输出（混合叠加） | `pcm.dmixer` 将多路音频混合后送往 `hw:0,0` |
| `ladspa` | LADSPA 音频插件宿主：加载 .so 动态库来处理音频 | `pcm.rnnoise` 加载 RNNoise 降噪插件 |
| `hw` | 直接硬件访问：绕过所有软件层，直接操作声卡 | `hw:0,0` = 第 0 张声卡的第 0 个子设备 |

**`pcm.!default`** 中的 `!` 表示覆盖默认定义（ALSA 有内置 default，加 `!` 强制替换）。

#### A.3 Python (Flask Web API)

设备端的 HTTP API 服务器用 Python 3 + Flask 框架编写。

```python
from flask import Flask, request, jsonify  # 导入 Flask 框架
app = Flask(__name__)                       # 创建 Flask 应用实例

@app.route('/volume', methods=['GET'])      # HTTP 路由装饰器：GET /volume
def get_volume_level():                     # 路由处理函数
    result = subprocess.run(                # 调用外部命令 (amixer)
        ['amixer', 'get', 'mysoftvol'],
        capture_output=True, text=True
    )
    return jsonify({"volume": vol})         # 返回 JSON 响应
```

**文档涉及的 Python 文件**：
- `api/main.py` — Flask 路由定义（`/volume`, `/mute`, `/wake` 等）
- `api/utils.py` — 工具函数（`get_volume()`, `set_volume()` 通过 `subprocess.run` 调用 `amixer`）
- `api/const.py` — 常量定义（如 `volume_controls` 字典）
- `api/intents.py` — 语音意图匹配（从 YAML 文件加载）

#### A.4 Triggerhappy 配置语法

Triggerhappy 是一个轻量级的 Linux 输入事件守护进程，监听 `/dev/input/event*` 并根据按键执行命令。

```
KEY_NAME  VALUE  COMMAND
```

| 字段 | 含义 |
|------|------|
| `KEY_NAME` | Linux 输入事件名，如 `KEY_VOLUMEUP`、`SW_LINEIN_INSERT` |
| `VALUE` | 事件值：`1` = 按下/插入，`0` = 释放/拔出 |
| `COMMAND` | 触发时执行的 Shell 命令 |

```
KEY_VOLUMEUP    1  /bin/volume down       # 当 VOLUMEUP 键按下(1)时，执行 /bin/volume down
SW_LINEIN_INSERT 1  mpc clear; mpc add "alsa://hw:0,1"; mpc play
                                           # 当 Line-In 插入(1)时，清空播放列表并播放 Line-In 输入
SW_LINEIN_INSERT 0  mpc stop; mpc clear    # 当 Line-In 拔出(0)时，停止播放
```

#### A.5 MPD 配置语法 (mpd.conf)

MPD (Music Player Daemon) 的配置文件，定义音频输出目的地。

```
audio_output {
    type "alsa"                 # 输出类型：alsa/fifo/pulse/httpd 等
    name "Speaker"              # 输出名称（mpc outputs 中显示的名字）
    device "default"            # ALSA PCM 设备名（对应 asound.conf 中的定义）
    mixer_control "mysoftvol"   # 用哪个 ALSA mixer 控制音量
}
```

`type "fifo"` 表示将 PCM 数据写入一个命名管道文件（FIFO），Snapcast 服务器会从这个管道读取数据实现多房间同步。

#### A.6 OpenWrt procd Init 脚本

本项目基于 OpenWrt 的 procd 进程管理系统（而非 systemd）。init 脚本格式如下：

```sh
#!/bin/sh /etc/rc.common           # OpenWrt init 脚本框架
START=93                            # 启动顺序号（0-99，越小越早启动）
USE_PROCD=1                         # 使用 procd 进程管理

start_service() {                   # procd 启动服务的回调函数
    procd_open_instance             # 开始定义一个服务实例
    procd_set_param command /path/to/binary  # 要运行的程序
    procd_set_param respawn 3600 5 0         # 崩溃重启策略：
                                             #   3600 = 监控窗口秒数
                                             #   5 = 窗口内允许崩溃次数
                                             #   0 = 超过后的延迟秒数
    procd_close_instance            # 结束实例定义并启动
}

stop_service() {                    # procd 停止服务的回调函数
    killall -q my_binary
}
```

**`/etc/init.d/listener`** 就是 Porcupine 唤醒词服务的 procd init 脚本。

#### A.7 JSON 处理 (jq)

`jq` 是命令行 JSON 处理器，文档中频繁出现用于解析 HTTP API 响应。

```sh
jq -r .result /tmp/stt.json
#  -r            输出原始字符串（不带引号）
#  .result       提取 JSON 对象中 "result" 字段的值
#  /tmp/stt.json 输入文件

jq -r .response.speech.plain.speech
#  嵌套访问：response → speech → plain → speech
```

---

### B. 核心术语解释

#### B.1 音频基础术语

| 术语 | 英文全称 | 含义 |
|------|---------|------|
| PCM | Pulse-Code Modulation | 脉冲编码调制，数字音频的原始格式。声波被采样、量化为数字信号 |
| S16_LE | Signed 16-bit Little Endian | 采样格式：每个采样点用 16 位有符号整数表示，小端字节序 |
| 采样率 (Sample Rate) | — | 每秒采集的样本数。16000 = 16kHz（语音常用），48000 = 48kHz（音乐常用） |
| 通道 (Channel) | — | 音频轨道数。1 = 单声道(mono)，2 = 立体声(stereo)，8 = 8 通道麦克风阵列 |
| PDM | Pulse-Density Modulation | 脉冲密度调制，MEMS 数字麦克风常用的输出格式。用 1-bit 高频信号表示模拟量 |
| I2S | Inter-IC Sound | 芯片间音频总线标准，连接 CPU 与音频 Codec 芯片 |
| LADSPA | Linux Audio Dev. Simple Plugin API | Linux 音频插件接口标准。`.so` 动态库可做均衡器、降噪、混响等效果 |
| AEC | Acoustic Echo Cancellation | 声学回声消除。当扬声器播放声音时，从麦克风信号中减去扬声器的声音 |
| STT | Speech-to-Text | 语音转文字（语音识别） |
| TTS | Text-to-Speech | 文字转语音（语音合成） |

#### B.2 ALSA 架构术语

| 术语 | 含义 |
|------|------|
| `hw:X,Y` | 硬件设备地址。X = 声卡编号，Y = 子设备编号。`hw:0,0` = 第一张声卡的第一个子设备 |
| `mixer` | 混音器控制。每个 mixer 有名称（如 `mysoftvol`）和值（如 0-255 或百分比） |
| `amixer` | ALSA Mixer 命令行工具。`amixer get NAME` 读取，`amixer set NAME VALUE` 设置 |
| `aplay` | ALSA 播放工具。`-D DEVICE` 指定输出设备，如 `aplay -Ddefault file.wav` |
| `arecord` | ALSA 录音工具。`-D DEVICE` 指定录音设备，`-f FORMAT` 指定格式，`-r RATE` 指定采样率 |
| `dmix` | 软件混音插件。ALSA 硬件设备默认只能被一个进程独占，`dmix` 允许多进程共享 |
| `softvol` | 软件音量插件。在 PCM 数据上做数学运算（乘以系数）来调节音量，不依赖硬件 |
| `asound.conf` | ALSA 用户空间配置文件，定义虚拟设备和音频路由拓扑 |

#### B.3 服务与协议术语

| 术语 | 含义 |
|------|------|
| MPD | Music Player Daemon，Linux 上的音乐播放服务器。`mpc` 是其命令行客户端 |
| Porcupine | Picovoice 公司的本地唤醒词引擎。不联网，CPU 运行神经网络检测唤醒词 |
| Shairport-Sync | 开源 AirPlay 接收器。让非 Apple 设备能接收 iPhone/Mac 推送的音频 |
| Snapcast | 多房间音频同步系统。Server 分发音频，Client 播放，保持各房间同步 |
| Squeezelite | Logitech Media Server (LMS) 的软件客户端。可播放 LMS 服务器上的音乐 |
| BlueALSA | 蓝牙音频 ALSA 后端。将蓝牙 A2DP 音频桥接为 ALSA PCM 设备 |
| upmpdcli | UPnP/DLNA 媒体渲染器。让音箱能接收其他设备推送的 DLNA 音频流 |
| Home Assistant (HA) | 开源智能家居平台。本项目用它做 STT（语音识别）和意图处理 |
| Whisper | OpenAI 的开源语音识别模型。在 HA 中作为 STT 提供者运行 |
| RNNoise | 基于 RNN 的实时降噪库。用神经网络从语音中去除背景噪声 |
| SpeexDSP | Speex 项目的 DSP 库，提供回声消除 (AEC)、自动增益控制 (AGC) 等功能 |
| Triggerhappy | 轻量级按键守护进程。监听 Linux 输入子系统事件并触发预定义命令 |
| procd | OpenWrt 的进程管理器（类似 systemd）。管理服务的启动、停止、崩溃重启 |
| ubus | OpenWrt 的进程间通信总线（类似 D-Bus）。用于进程间发送事件和调用方法 |
| Avahi | mDNS/DNS-SD 服务发现守护进程。让设备在局域网中通过 `.local` 域名被发现 |

#### B.4 命令行工具术语

| 工具 | 含义 |
|------|------|
| `sox` / `rec` | Sound eXchange，瑞士军刀级音频处理工具。`rec` 是其录音别名 |
| `ffmpeg` | 通用音视频转码工具。文档中用于将麦克风 WAV 转为 STT 所需格式 |
| `curl` | HTTP 客户端工具。`-XPOST` = POST 方法，`-T -` = 从标准输入上传(chunked transfer)，`-H` = 添加请求头 |
| `mpg123` | 轻量级 MP3 播放器。`-q` = 静默模式，`-a DEVICE` = 指定 ALSA 输出设备 |
| `ogg123` | Vorbis/Opus/FLAC 播放器。`-d alsa` = 使用 ALSA 输出，`-o dev:DEVICE` = 指定设备 |
| `espeak` | 开源语音合成器。`--stdout` = 输出 WAV 到标准输出（不直接播放），通过管道给 `aplay` |
| `tee` | 管道分流工具。将标准输入同时写入文件和标准输出。`cmd1 \| tee file \| cmd2` |
| `jq` | 命令行 JSON 处理器。`.field` 提取字段，`-r` 输出原始字符串 |
| `getevent` | Android/Linux 输入事件调试工具。`-p` 打印设备能力，可检测按键状态 |
| `mpc` | MPD 命令行客户端。`toggle` 暂停/恢复，`add URL` 添加到播放列表，`play` 开始播放 |
| `bluetoothctl` | BlueZ 蓝牙控制工具。`player.show` 查看播放状态，`player.pause/play` 控制播放 |
| `dbus-send` | D-Bus 消息发送工具。文档中用于控制 Shairport-Sync 的播放/暂停 |
| `strace` | 系统调用追踪工具。`-fp PID` 追踪进程及子进程，`-e trace=ioctl` 只看 ioctl 调用 |
| `fw_env` | U-Boot 环境变量工具。`-g boot_part` 读取当前启动分区，`-s boot_part boot1` 切换分区 |

#### B.5 文件路径与目录术语

| 路径 | 含义 |
|------|------|
| `/dev/input/event*` | Linux 输入子系统设备文件。每个物理输入设备（按键、触摸屏）对应一个 event 文件 |
| `/proc/asound/` | ALSA 在 procfs 中的虚拟文件系统。可查看声卡、PCM 流、mixer 状态 |
| `/sys/devices/i2c-0/0-003a/led_rgb` | LED 控制器的 sysfs 接口。通过 I2C 总线连接，地址 0x3A，写入可控制 LED 颜色 |
| `/tmp/snapfifo` | UNIX 命名管道 (FIFO)。MPD 将音频数据写入此处，Snapcast Server 从此处读取 |
| `/data/listener` | 持久化配置文件（/data 分区在重启后保留）。存储 HA 地址、Token、唤醒词等设置 |
| `/data/status/asound.state` | ALSA 所有 mixer 值的持久化快照。开机时 `alsactl restore` 从这里恢复音量 |
| `/usr/share/sound/` | 系统提示音目录。`wakeup2.mp3`（唤醒提示）、`volume.mp3`（音量调节提示）、`mute.opus`（静音提示） |
| `hw:0,0` / `hw:0,1` | ALSA 硬件子设备。`hw:0,0` = 扬声器输出，`hw:0,1` = Line-In 输入 |

#### B.6 管道操作符含义

文档中 STT 管道 `sox | tee | ffmpeg | tee | curl` 的详细解释：

```
录音程序 (sox/arecord)
    │ 标准输出: 原始 PCM/WAV 音频流
    ▼
tee /tmp/input.wav        ← 复制一份到文件（调试用），同时传给下一级
    │ 标准输出: 同样的音频流
    ▼
ffmpeg -i - -f wav -ac 1 -ar 16000 -y -
    │ 读取标准输入(-)，转码后输出到标准输出(-)
    │ -f wav: 输出格式    -ac 1: 单声道    -ar 16000: 16kHz
    ▼
tee /tmp/stt.wav          ← 复制一份转码后的文件（调试用），同时传给下一级
    │ 标准输出: 转码后的音频流
    ▼
curl -XPOST -T - URL      ← -T - 表示从标准输入读取数据作为 HTTP 请求体上传
                             使用 chunked transfer encoding（边录边传）
```

这是典型的 **Unix 流式处理管道**：数据不需要全部录完再处理，而是边录边转码边上传，实现低延迟的实时语音识别。

---

### C. 文档自身使用的标注约定

| 标注格式 | 含义 |
|---------|------|
| `launcher:182-186` | `packages/porcupine/config/launcher` 文件的第 182-186 行 |
| `main.py:173` | `api/main.py` 文件的第 173 行 |
| `utils.py:57` | `api/utils.py` 文件的第 57 行 |
| `:7` / `:10-23` | 当前讨论的文件中的第 7 行 / 第 10-23 行 |
| `→` | 数据流或调用方向：A → B 表示 A 调用 B 或数据从 A 流向 B |
| `├──` / `└──` | 树状分支：表示并列的多个分支路径 |
| `▼` | 顺序执行：上一步完成后进入下一步 |
| `[Optional]` | 可选步骤：根据配置可能存在也可能不存在 |
| `(见第 X 节)` | 交叉引用：详细说明在文档的第 X 节 |
