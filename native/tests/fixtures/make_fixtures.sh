#!/bin/bash
# Generate the transcription test WAVs (16 kHz mono 16-bit PCM, the format
# Recorder.swift writes) with macOS text-to-speech. The WAVs are not committed:
# they are synthesized from Apple voices, so each checkout makes its own.
# Usage: bash native/tests/fixtures/make_fixtures.sh <output dir>
set -euo pipefail
OUT="${1:?output dir}"
mkdir -p "$OUT"
make() {  # name voice text
    local aiff="$OUT/$1.aiff"
    say -v "$2" -o "$aiff" "$3"
    afconvert -f WAVE -d LEI16@16000 -c 1 "$aiff" "$OUT/$1.wav"
    /usr/bin/trash "${aiff:?}"
}
make zh_meeting  Tingting "今天下午三点我们在会议室讨论一下新产品的发布计划。"
make zh_report   Tingting "请帮我把这份报告发给张经理，顺便提醒他明天上午十点开会。"
make en_fox      Samantha "The quick brown fox jumps over the lazy dog. Please send the report by Friday."
make mixed_api   Tingting "我们下周用 Python 写一个 API 接口，然后部署到 GitHub 上。"
make sv_hej      Alva     "Hej, kan du skicka mötesanteckningarna till mig i morgon?"
make en_long     Samantha "Long dictation works by splitting speech at pauses. Each piece is transcribed on its own and pasted at the cursor as you go. When you press return, the session ends, and the last piece is pasted. Sessions stop automatically after thirty minutes."
make vocab_brand Samantha "Open the Kubrik dashboard and check the Zorblax metrics."
# One second of silence: the model must not invent text for it.
python3 - "$OUT/silence_1s.wav" <<'PY'
import sys, wave
with wave.open(sys.argv[1], "wb") as w:
    w.setnchannels(1); w.setsampwidth(2); w.setframerate(16000)
    w.writeframes(b"\x00\x00" * 16000)
PY
ls -l "$OUT"
