# launcher.sh 在 L06A 音箱上的部署与运行调用链分析

本文基于以下源码进行分析：
- packages/porcupine/config/launcher
- packages/porcupine/config/porcupine.init
- packages/porcupine/package.mk
- bin/tts_google
- bin/speak

目标：解释该脚本部署到 L06A（小爱音箱）后，从开机到每一次语音交互完成，系统内部发生了哪些调用，以及关键分支如何工作。

---

## 1. 部署阶段：脚本如何进入系统并被系统托管

在构建阶段，`packages/porcupine/package.mk` 做了三件关键事：

1. 安装主程序与脚本
- 编译并安装 Porcupine demo 二进制到：`/usr/bin/porcupine`
- 复制 `launcher` 到：`/usr/bin/porcupine_launcher`

2. 安装模型与关键词
- `libpv_porcupine.so` -> `/usr/lib/libpv_porcupine.so`
- `model.pv` -> `/usr/share/porcupine/model.pv`
- `keywords/*.ppn` -> `/usr/share/porcupine/keywords/`

3. 安装并启用 init 服务
- `porcupine.init` -> `/etc/init.d/listener`
- 创建启动链接：`/etc/rc.d/S98listener -> ../init.d/listener`

这意味着：系统启动时会由 OpenWrt 的 rc 系统按 `START=98` 调起 `listener` 服务，`listener` 再由 `procd` 拉起 `porcupine_launcher`。

---

## 2. 开机拉起链路（系统级）

### 2.1 启动入口
开机后服务入口是：
- `/etc/rc.d/S98listener`

它实际执行的是：
- `/etc/init.d/listener start`

而 `listener` 脚本内部采用 `USE_PROCD=1`，因此会在 `start_service()` 中注册受管进程：
- `procd_set_param command /usr/bin/porcupine_launcher`

### 2.2 启动前置与可见行为
`start_service()` 中的重要行为：

1. 检查配置文件
- 必须存在 `/data/listener`，否则不启动监听进程。

2. LED 与提示音
- 先熄灭静音灯：`/bin/shut_led 7`
- 系统 uptime >= 30 秒且非静默模式时播放 `unmute` 提示音。

3. 进程托管
- 由 procd 托管 `porcupine_launcher`
- respawn 策略：`3600 5 0`（1 小时窗口内最多 5 次，超限后仍持续尝试）

结果：`/usr/bin/porcupine_launcher` 成为语音主循环进程。

---

## 3. launcher 初始化阶段（只执行一次）

`porcupine_launcher` 启动后先完成初始化，再进入无限循环。

### 3.1 参数加载优先级
默认值定义在脚本顶部，随后被覆盖：

1. 默认内置参数（如 `WORD`、`SENSITIVITY`、`HA_STT_PROVIDER`）
2. `/data/listener`（主配置，覆盖默认）
3. `/data/tts.conf`（TTS 语言配置）

因此最终运行参数以 `/data/listener` 为主。

### 3.2 依赖可用性与路径约定
初始化时会决定：
- 本地 API 是否可用：`/etc/init.d/api status`
- 临时文件路径：
  - `/tmp/input.wav`
  - `/tmp/stt.wav`
  - `/tmp/stt.json`

### 3.3 时间校准（TLS 前提）
调用 `check_date()`：
- 用 `micocfg_build_time` 或 `/etc` 最新文件时间作为“基线时间”
- 若当前时间与基线差值 <= 600 秒，执行 `ntpd -q -p pool.ntp.org` 对时
- 最多重试 5 次

目的：保证 HTTPS/TLS 证书校验不因系统时钟错误而失败。

### 3.4 向 HA 获取 STT 能力并校正参数
调用 `get_stt_settings()`：
- 请求 `GET ${HA_URL}/api/stt/${HA_STT_PROVIDER}`
- 读取引擎支持的 `sample_rates/channels/bit_rates/formats/codecs/languages`
- 校正本地 `STT_RATE/STT_CHANNEL/STT_BITRATE`
- 若语言不兼容且长度大于 2（例如 `es-ES`），截断为 `es`

异常分支：
- 若 401 且存在 `HA_REFRESH_TOKEN`，调用 `ha_refresh_token()` 更新 Token，并 `listener reload`
- 否则播放错误提示音并停止 listener

### 3.5 录音命令装配
- 若存在 `arecord`：先设置 `RECORD_COMMAND=arecord ...`
- 若存在 `sox`：覆盖为 `timeout rec ... silence ...`（优先，支持静音终止）
- 若无 `ffmpeg`：把 `RECORDING_RATE` 降到 8000

### 3.6 机型分支：L06A 的实际路径
脚本读取：
- `MODEL=$(uci -c /usr/share/mico get version.version.HARDWARE)`

仅当 `MODEL= LX06` 才会：
- 配置 PDM dclk
- 设置 HCIC 增益
- 强制 `RECORDING_CHANNEL=8`

**L06A 不满足该分支**，因此在 L06A 上：
- 不执行 LX06 的 PDM 专用 amixer 调整
- `RECORDING_CHANNEL` 保持默认（通常 1）

### 3.7 就绪信号
初始化末尾：
- 输出 `ready`（给 procd/日志判断启动完成）
- 清理临时文件
- 熄灭相关 LED（7/1/2/3）

---

## 4. 主循环调用链（每次唤醒执行一轮）

以下流程在 `while true` 中重复。

## 4.1 步骤 A：唤醒词阻塞监听
核心调用：

`/usr/bin/porcupine /usr/lib/libpv_porcupine.so model.pv keyword.ppn sensitivity mic`

输入参数来源：
- 唤醒模型：`/usr/share/porcupine/model.pv`
- 关键词模型：`/usr/share/porcupine/keywords/${WORD}_raspberry-pi.ppn`
- 灵敏度：`SENSITIVITY`
- 麦克风设备：`MIC`（默认 `mico_record`）

返回值语义：
- `0`：检测到唤醒词（或被信号中断）
- `>0`：错误

错误处理：
- 失败后 sleep 2 秒重试
- 连续 5 次失败 -> 播放 notify -> `listener stop` -> 退出

## 4.2 步骤 B：唤醒成功后的会话准备
1. `ubus send wakeword` 广播唤醒事件
2. 保存当前音量 `SAVED_VOL=$(current_volume)`
3. 若当前音量高于阈值，临时降到 `VOLUME_DURING_STT`
4. 点亮监听灯 `show_led 1`
5. 播放唤醒提示音 `miplay sound ${NOTIFY_SOUND}`

## 4.3 步骤 C：录音、转码、流式上传 STT（关键性能路径）
使用一条管道串起：

1. `${RECORD_COMMAND}` 录音到 stdout
2. `tee /tmp/input.wav` 保留原始录音
3. `ffmpeg` 转成 STT 要求格式
4. `tee /tmp/stt.wav` 保留转码录音
5. `curl -T -` 以 chunked 方式流式上传到 `${HA_URL}/api/stt/${HA_STT_PROVIDER}`

特点：边录边传，减少端到端延迟。

注意：请求头里写的是 `Tranfer-Encoding: chunked`（拼写少了一个 `s`）。实际能否生效取决于 curl/服务端容错。

## 4.4 步骤 D：解析 STT 结果
- 切换加载灯：`show_led 2`
- 读取 `/tmp/stt.json`，判断 `.result == success`

若失败：
- 记录日志
- `${SPEAK} error` 语音报错

若成功：
- 提取 `.text`
- 删除句号并规范空白

## 4.5 步骤 E：意图处理分流

### 分流 1：本地 Intent（低延迟）
前提：`API_AVAILABLE=1`
- `curl -fs -XPOST -F "text=${STT_TEXT}" localhost/intent`
- 若返回意图（如 BluetoothPair）且 exit code 为 0：
  - 执行 `intent_run`
  - 不再请求 HA conversation

`intent_run` 支持：
- `BluetoothPair` -> `/bin/bluetooth_pair`
- `BluetoothDisconnect` -> `bluetoothctl disconnect`
- `Pause` -> `/bin/play_button`
- `VolumeUp/VolumeDown` -> 修改 `SAVED_VOL`

### 分流 2：HA Conversation
当本地 intent 未命中时：
- `POST ${HA_URL}/api/conversation/process`
- body: `{language, text}`
- 从响应提取 `response.speech.plain.speech`

附加行为：
- `STT_REPEAT_MESSAGE=1` 时先复读识别文本
- `TTS_NO_MATCH!=1` 时，若 code 是 `no_intent_match/no_valid_targets`，则不朗读，仅播放 notice

## 4.6 步骤 F：TTS 播报与会话收尾
1. 通过 `${SPEAK}` 播放回复
- 默认 `tts_google`：下载 Google TTS MP3 到 `/tmp/tts/`，再 `miplay -w` 同步播放
- 可切换 `speak`：`espeak --stdout | aplay`

2. LED 与音量恢复
- `show_led 11`（淡出）
- 熄灭 1/2/3 号灯
- `set_volume $SAVED_VOL` 恢复音量

随后进入下一轮唤醒监听。

---

## 5. 异常与自愈路径

### 5.1 Token 过期
- STT 配置请求返回 401 且有 refresh token
- `ha_refresh_token()` -> 更新 `/data/listener` 的 `HA_TOKEN`
- 调用 `/etc/init.d/listener reload`

### 5.2 唤醒引擎异常
- `porcupine` 连续 5 次非 0 退出
- 播放提示音，停止 listener，防止无限异常重试

### 5.3 STT/网络异常
- STT 上传失败时走 error 分支，语音提示 `error`
- get_stt_settings 阶段失败会直接停止服务（启动失败）

### 5.4 服务托管与恢复
- `listener` 由 procd 管理，具备 respawn
- 配置文件变化触发 `reload_service()` 自动重载

---

## 6. L06A 机型下的一次完整调用时序（简化）

1. 开机：`/etc/rc.d/S98listener` -> `/etc/init.d/listener start`
2. procd 拉起：`/usr/bin/porcupine_launcher`
3. 初始化：对时 -> 获取 STT 能力 -> 组装录音命令 -> ready
4. 阻塞监听：`/usr/bin/porcupine ...`
5. 触发唤醒：发 ubus 事件、降音量、提示音、亮灯
6. 录音管道：录音 -> ffmpeg 转码 -> chunked 上传 STT
7. 识别结果：
- 成功：本地 intent 命中则本地执行；否则走 HA conversation
- 失败：TTS 报错
8. 播报回复：`tts_google` 或 `speak`
9. 收尾：灯光淡出、恢复音量
10. 回到第 4 步，等待下一次唤醒

---

## 7. 关键外部依赖清单（运行时）

- 进程与服务：`procd`、`/etc/init.d/listener`、`/etc/init.d/api`
- 音频链路：`arecord`/`sox`、`ffmpeg`、`amixer`、`aplay`、`miplay`
- 语音链路：`/usr/bin/porcupine`、`curl`、`jq`、HA `/api/stt/*`、HA `/api/conversation/process`
- 系统接口：`ubus`、`uci`、`ntpd`
- 本地能力：`localhost/intent`、`/bin/bluetooth_pair`、`/bin/play_button`

---

## 8. 结论（L06A 视角）

部署到 L06A 后，这个脚本承担了语音主状态机角色：
- 上游由 init/procd 保活托管；
- 中游以 Porcupine 做唤醒、流式 STT 做识别；
- 下游按“本地 intent 优先、HA conversation 兜底”的策略完成动作与回复；
- 最后通过 LED/音量恢复将设备带回待唤醒状态。

对于 L06A，流程上与 LX06 最大差异在麦克风硬件初始化分支：L06A 不走 LX06 的 8 通道 PDM 配置，整体链路仍然完整可运行。