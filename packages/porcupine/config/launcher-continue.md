# launcher 连续对话改造版

本文给出对 packages/porcupine/config/launcher 的完整改造方案，使音箱支持免唤醒的多轮连续对话。

改造目标：
- 首轮仍通过唤醒词进入会话。
- HA 返回 continue_conversation=true 时，不再要求再次唤醒，直接进入下一轮录音。
- 通过 conversation_id 传递上下文，保持多轮语义连续。
- 达到最大轮次或 HA 不再要求继续时，恢复到原有待唤醒状态。

---

## 1) 新增配置项（放在默认参数区）

在 STT/TTS 相关默认变量附近增加：

```sh
CONTINUOUS_DIALOG=1                # 1=开启连续对话，0=关闭
CONTINUOUS_MAX_TURNS=2             # 免唤醒最大追加轮次（不含首轮）
CONTINUOUS_BEEP=0                  # 1=连续轮次也播放提示音，0=静默进入下一轮
```

---

## 2) 新增会话状态变量（放在临时文件变量区）

在 WAV_INPUT/WAV_STT/DATA_STT 下方增加：

```sh
FOLLOWUP_MODE=0                    # 1=当前处于连续对话追加轮次
FOLLOWUP_TURNS=0                   # 已执行的追加轮次数
CONVERSATION_ID=                   # HA 返回的会话 ID
```

---

## 3) 新增工具函数（放在函数定义区）

在 intent_run() 后面增加：

```sh
reset_followup_state(){
  FOLLOWUP_MODE=0
  FOLLOWUP_TURNS=0
  CONVERSATION_ID=
}

# 生成 conversation/process 请求体，带上 conversation_id 以维持上下文
build_conversation_payload(){
  if [ -n "${CONVERSATION_ID}" ]; then
    jq -nc --arg language "${STT_LANGUAGE}" --arg text "${STT_TEXT}" --arg cid "${CONVERSATION_ID}" \
      '{language:$language, text:$text, conversation_id:$cid}'
  else
    jq -nc --arg language "${STT_LANGUAGE}" --arg text "${STT_TEXT}" \
      '{language:$language, text:$text}'
  fi
}
```

---

## 4) 主循环改造（核心）

把原来 while true 主循环中“每轮都先跑 porcupine 唤醒”的逻辑替换为以下结构。

关键点：
- FOLLOWUP_MODE=0 时，行为与原来一致（必须唤醒）。
- FOLLOWUP_MODE=1 时，跳过 porcupine，直接录音上传 STT。
- 会话结束条件触发后 reset_followup_state，回到唤醒态。

可直接替换原 while true; do 到 done 的主体为：

```sh
while true; do

# ---------------------------------------------------------------------------
# 步骤 1: 唤醒词检测（仅首轮需要）
# ---------------------------------------------------------------------------
if [ "${FOLLOWUP_MODE}" != "1" ]; then
  /usr/bin/porcupine /usr/lib/libpv_porcupine.so "$PORCUPINE_FOLDER/model.pv" "$PORCUPINE_FOLDER/keywords/${WORD}_raspberry-pi.ppn" $SENSITIVITY $MIC

  if [ "$?" -gt 0 ]; then
    sleep 2
    ERROR_LISTENER=$((ERROR_LISTENER + 1))
    if [ "$ERROR_LISTENER" -ge 5 ]; then
      log "too many errors in porcupine, stopping listener"
      miplay sound notify -w
      SILENT=1 MUTE_LED=1 /etc/init.d/listener stop
      exit 1
    fi
    continue
  fi

  log "activated"
  ubus send wakeword '{"name": "'${WORD}'"}'

  ERROR_LISTENER=0
  INTENT=
  INTENT_SUCCESS=
  SAVED_VOL=`current_volume`

  if [ "$SAVED_VOL" -gt ${VOLUME_THRESHOLD} ]; then
    set_volume ${VOLUME_DURING_STT}
  fi

  /bin/show_led 1
  miplay sound ${NOTIFY_SOUND}
  sleep 0.15
else
  log "follow-up mode: skip wakeword"
  INTENT=
  INTENT_SUCCESS=
  if [ "${CONTINUOUS_BEEP}" = "1" ]; then
    miplay sound ${NOTIFY_SOUND}
    sleep 0.1
  fi
fi

# ---------------------------------------------------------------------------
# 步骤 2: 录音 -> 转码 -> STT
# ---------------------------------------------------------------------------
[ -f "${DATA_STT}" ] && rm -f ${DATA_STT}

${RECORD_COMMAND} | tee ${WAV_INPUT} | \
ffmpeg -hide_banner -loglevel error -i - -f ${STT_FORMAT} -ac ${STT_CHANNEL} -ar ${STT_RATE} -y - | tee ${WAV_STT} | \
curl -H "X-Speech-Content: format=${STT_FORMAT}; channel=${STT_CHANNEL}; codec=${STT_CODEC}; sample_rate=${STT_RATE}; bit_rate=${STT_BITRATE}; language=${STT_LANGUAGE}" \
     -H "Authorization: Bearer ${HA_TOKEN}" \
     -H "Tranfer-Encoding: chunked" \
     -o ${DATA_STT} -D ${DATA_STT}.hdr \
     --max-time ${STT_MAX_TIME} \
     -XPOST -T - ${HA_URL}/api/stt/${HA_STT_PROVIDER}

/bin/show_led 2
cat ${DATA_STT}.hdr
cat ${DATA_STT}

[ "$(jq -r .result ${DATA_STT})" = "success" ] && STT_SUCCESS=1 || STT_SUCCESS=0

# ---------------------------------------------------------------------------
# 步骤 3: 处理 STT
# ---------------------------------------------------------------------------
if [ "${STT_SUCCESS}" = 1 ]; then
  STT_TEXT=$(jq -r .text ${DATA_STT} | tr -d '.' | awk '{$1=$1;print}')
  log "$STT_TEXT"
  echo ""
  echo "> ${STT_TEXT}"

  if [ -z "${STT_TEXT}" ]; then
    log "empty text"
    miplay sound notice
    reset_followup_state
  else
    # 追加轮次不走本地 intent，避免打断多轮对话上下文
    if [ "${API_AVAILABLE}" = "1" ] && [ "${FOLLOWUP_MODE}" != "1" ]; then
      INTENT=$(curl -fs -XPOST -F "text=${STT_TEXT}" localhost/intent)
      INTENT_SUCCESS=$?
      if [ "$INTENT_SUCCESS" -eq 0 ] && [ -n "$INTENT" ]; then
        echo "intent found: $INTENT"
        log "intent: ${INTENT}"
        intent_run $INTENT
        reset_followup_state
      fi
    fi

    if [ "${INTENT_SUCCESS}" != 0 ]; then
      CONVERSATION_PAYLOAD=$(build_conversation_payload)
      CONVERSATION_RESPONSE=$(curl \
        -H "Authorization: Bearer ${HA_TOKEN}" \
        -H "Content-Type: application/json" \
        -d "${CONVERSATION_PAYLOAD}" \
        -XPOST ${HA_URL}/api/conversation/process)

      if [ "$STT_REPEAT_MESSAGE" = 1 ]; then
        ${SPEAK} "${STT_TEXT}"
        sleep 0.5
      fi

      TTS_TEXT=$(echo "${CONVERSATION_RESPONSE}" | jq -r .response.speech.plain.speech)

      if [ "$TTS_NO_MATCH" != 1 ] ; then
        RESPONSE_CODE=$(echo "${CONVERSATION_RESPONSE}" | jq -r .response.data.code)
        if [ "$RESPONSE_CODE" = "no_intent_match" ] || [ "$RESPONSE_CODE" = "no_valid_targets" ]; then
          TTS_TEXT=""
          miplay sound notice
        fi
      fi

      ${SPEAK} "${TTS_TEXT}"

      # 连续对话控制：由 HA 返回 continue_conversation 和 conversation_id 决定
      if [ "${CONTINUOUS_DIALOG}" = "1" ]; then
        CONTINUE_CONVERSATION=$(echo "${CONVERSATION_RESPONSE}" | jq -r '.response.continue_conversation // false')
        NEXT_CONVERSATION_ID=$(echo "${CONVERSATION_RESPONSE}" | jq -r '.conversation_id // empty')

        if [ -n "${NEXT_CONVERSATION_ID}" ]; then
          CONVERSATION_ID="${NEXT_CONVERSATION_ID}"
        fi

        if [ "${CONTINUE_CONVERSATION}" = "true" ] && [ "${FOLLOWUP_TURNS}" -lt "${CONTINUOUS_MAX_TURNS}" ]; then
          FOLLOWUP_MODE=1
          FOLLOWUP_TURNS=$((FOLLOWUP_TURNS + 1))
          log "follow-up enabled: turn ${FOLLOWUP_TURNS}/${CONTINUOUS_MAX_TURNS}"
        else
          reset_followup_state
        fi
      else
        reset_followup_state
      fi
    fi
  fi
else
  log "error"
  ${SPEAK} error
  reset_followup_state
fi

# ---------------------------------------------------------------------------
# 步骤 4: 收尾
# ---------------------------------------------------------------------------
# 仅在退出连续对话时执行完整收尾；否则快速进入下一轮录音
if [ "${FOLLOWUP_MODE}" = "1" ]; then
  /bin/show_led 1
  sleep 0.15
  continue
fi

/bin/show_led 11
for NUM in 1 2 3; do
  /bin/shut_led ${NUM}
done

set_volume $SAVED_VOL

done
```

---

## 5) 行为变化说明

改造后行为如下：

1. 首轮仍需唤醒词。
2. 如果 HA 返回 continue_conversation=true：
- 跳过下一轮唤醒词，直接进入录音识别。
- 把 conversation_id 带入下一次 conversation/process 请求。
3. 发生以下任意条件时，退出连续模式并回到待唤醒：
- HA 返回 continue_conversation=false
- 达到 CONTINUOUS_MAX_TURNS
- STT 失败或空文本
- 命中本地 intent

---

## 6) 注意事项

1. 当前脚本中请求头为 Tranfer-Encoding（原脚本拼写），本改造保持原行为未改。如果需要，可修为 Transfer-Encoding。
2. 构造 JSON 请求体改为 jq -nc，避免文本中包含双引号时破坏 JSON。
3. FOLLOWUP_MODE 下默认不播提示音（CONTINUOUS_BEEP=0），可按体验需求改为 1。

---

## 7) 建议默认值（L06A）

建议在 /data/listener 覆盖：

```sh
CONTINUOUS_DIALOG=1
CONTINUOUS_MAX_TURNS=2
CONTINUOUS_BEEP=0
```

这通常能在响应速度和误触发风险之间取得较好平衡。