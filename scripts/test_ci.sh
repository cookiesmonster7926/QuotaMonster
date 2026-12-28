#!/bin/bash
# CI 用：跑 scripts/test.sh；測試本體跑太久就印出每條執行緒停在哪，然後判失敗。
# 編譯的時間不算，只從測試本體出現開始算。
set -uo pipefail
cd "$(dirname "$0")/.."
LIMIT="${QM_TEST_LIMIT:-480}"
OUT="$(mktemp -d)"

bash scripts/test.sh "$@" &
RUN=$!

AGE=0
while kill -0 "$RUN" 2>/dev/null; do
  sleep 1
  # 測試本體的參數裡有 .xctest；編譯器與 swift test 自己沒有。
  PIDS="$(pgrep -f -- "$PWD/.build/.*\.xctest" || true)"
  if [[ -z "$PIDS" ]]; then AGE=0; continue; fi
  AGE=$((AGE + 1))
  if (( AGE < LIMIT )); then continue; fi

  echo
  echo "::error::測試本體跑了 ${LIMIT} 秒還沒結束，以下是它停在哪"
  for PID in $PIDS; do
    ps -o pid=,etime=,state=,command= -p "$PID" | cut -c1-200
    sample "$PID" 3 -file "$OUT/$PID.txt" >/dev/null 2>&1 \
      || sudo -n sample "$PID" 3 -file "$OUT/$PID.txt" >/dev/null 2>&1 || true
    if [[ -s "$OUT/$PID.txt" ]]; then
      # 縮排換成層數，不然深的那幾層會超出行寬。
      sed -n '1,/^Binary Images/p' "$OUT/$PID.txt" \
        | awk '{ match($0, /^[ +!:|]*/); d = RLENGTH; print d " " substr($0, d + 1, 220) }'
    else
      echo "取樣失敗：$PID"
    fi
  done
  for PID in $PIDS; do kill -9 "$PID" 2>/dev/null || true; done
  wait "$RUN"
  exit 124
done
wait "$RUN"
