#!/usr/bin/env bash
# 為什麼需要這支腳本：
# 安裝腳本會改使用者的 ~/.claude/settings.json。那個檔裡面有 hooks、plugin 設定、
# 主題…，改壞了不是「功能沒生效」，是使用者的環境壞掉。
# 所以安裝腳本的每一條保證都要被測到，而且測試絕不可以碰真的 ~/.claude ——
# 全部跑在 QM_CLAUDE_DIR 指向的暫時目錄上。
#
# 被釘住的保證：
#   1. 只有 statusLine.command 這一個字串會變，其餘 byte 完全不動
#   2. 動之前一定留下備份，且備份與原檔逐 byte 相同
#   3. 改出來的命令真的能跑，且輸出與原本的狀態列腳本逐 byte 相同
#   4. 可重複執行（第二次不會再包一層）
#   5. --uninstall 還原成原本的 byte
#   6. 不帶 --apply 時什麼都不改
#   7. 看不懂的設定一律拒絕動手，而不是猜
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
INSTALLER="$ROOT/scripts/install_statusline_tee.sh"

if [[ ! -x "$INSTALLER" ]]; then
  echo "✗ 找不到可執行的安裝腳本：$INSTALLER" >&2
  exit 1
fi

WORK="$(mktemp -d "${TMPDIR:-/tmp}/qm-install-test.XXXXXX")"
REACHED_END=0
cleanup() {
  local rc=$?
  rm -rf "$WORK"
  if (( REACHED_END == 0 )); then
    echo "✗ 測試腳本在跑完之前就中斷了（rc=${rc}）" >&2
    exit 1
  fi
  exit "$rc"
}
trap cleanup EXIT

PASS=0
FAIL=0
assert() {
  if eval "$2"; then
    PASS=$((PASS + 1)); printf '  ✓ %s\n' "$1"
  else
    FAIL=$((FAIL + 1)); printf '  ✗ %s\n' "$1"
  fi
}

# ── 假的 ~/.claude ───────────────────────────────────────────────
# 刻意做得跟使用者真正的設定一樣雜：前面有 hooks、後面有 plugin 設定，
# 這樣「只動一個字串」才是有意義的斷言。
make_claude_dir() {
  local dir="$1" command_value="$2"
  rm -rf "$dir"; mkdir -p "$dir"
  cat > "$dir/settings.json" <<EOF
{
  "model": "opus[1m]",
  "hooks": {
    "PreToolUse": [
      {
        "matcher": "Bash",
        "hooks": [
          {
            "type": "command",
            "command": "python3 ${dir}/hooks/block_no_verify.py"
          }
        ]
      }
    ]
  },
  "statusLine": {
    "type": "command",
    "command": "${command_value}"
  },
  "effortLevel": "xhigh",
  "theme": "dark"
}
EOF
  cat > "$dir/statusline.sh" <<'INNER'
#!/usr/bin/env bash
set -euo pipefail
input=$(cat)
printf '\033[36m%s bytes\033[0m\n\033[90mline two\033[0m' "${#input}"
INNER
  chmod +x "$dir/statusline.sh"
}

PAYLOAD="$WORK/payload.json"
printf '%s' '{"session_id":"11111111-1111-4111-8111-111111111111","cwd":"/tmp","version":"2.1.276"}' \
  > "$PAYLOAD"

# ── 1. 預設不套用 ────────────────────────────────────────────────
echo "▸ 不帶 --apply 時只印 diff，不動任何東西"
# ⚠️ 這一則刻意餵 `$HOME/...` 形式的命令（安裝腳本會把家目錄底下的路徑寫成
#    "$HOME/..."，所以它必須看得懂這個形式）。
#    **但不可以指向開發者真正的 ~/.claude/statusline.sh** ——
#    〔實測 2026-09-21，GitHub Actions 第一次跑〕runner 上沒有那個檔，
#    安裝腳本判定「命令不是可執行檔」而拒絕，這一則就紅了。
#    開發機上永遠看不到，因為開發機**剛好有**那個檔。
#    所以自己造一個假的 HOME，`$HOME` 展開的語意照測，環境依賴拿掉。
D="$WORK/dry"; make_claude_dir "$D" '$HOME/.claude/statusline.sh'
FAKEHOME="$WORK/fakehome"; mkdir -p "$FAKEHOME/.claude"
cp "$D/statusline.sh" "$FAKEHOME/.claude/statusline.sh"
chmod +x "$FAKEHOME/.claude/statusline.sh"
cp "$D/settings.json" "$WORK/dry.before"
set +e
HOME="$FAKEHOME" QM_CLAUDE_DIR="$D" "$INSTALLER" > "$WORK/dry.out" 2>&1
DRY_RC=$?
set -e
assert "離開碼 0" "[[ ${DRY_RC} -eq 0 ]]"
assert "settings.json 一個 byte 都沒變" "cmp -s '$WORK/dry.before' '$D/settings.json'"
assert "沒有安裝 wrapper" "[[ ! -e '$D/quotamonster-tee.sh' ]]"
assert "沒有留下備份" "[[ -z \$(find '$D' -name 'settings.json.bak-*' -print -quit) ]]"
assert "有把 diff 印出來" "grep -q 'statusLine' '$WORK/dry.out'"

# ── 2. 實際安裝 ──────────────────────────────────────────────────
echo "▸ --apply 安裝"
A="$WORK/apply"; make_claude_dir "$A" "$WORK/apply/statusline.sh"
cp "$A/settings.json" "$WORK/apply.before"
set +e
QM_CLAUDE_DIR="$A" "$INSTALLER" --apply > "$WORK/apply.out" 2>&1
APPLY_RC=$?
set -e
assert "離開碼 0" "[[ ${APPLY_RC} -eq 0 ]]"
assert "wrapper 已安裝且可執行" "[[ -x '$A/quotamonster-tee.sh' ]]"
assert "wrapper 與 repo 裡的那份逐 byte 相同" \
  "cmp -s '$ROOT/scripts/quotamonster-tee.sh' '$A/quotamonster-tee.sh'"

BACKUP="$(find "$A" -name 'settings.json.bak-*' | head -1)"
assert "留下了備份" "[[ -n '$BACKUP' ]]"
assert "備份與動手前的原檔逐 byte 相同" "cmp -s '$WORK/apply.before' '$BACKUP'"

# 只有 command 那個字串變了 —— 把新值換回舊值，必須得到原本的 byte
python3 - "$WORK/apply.before" "$A/settings.json" > "$WORK/onlycmd.txt" <<'PY'
import json, sys
before_raw = open(sys.argv[1]).read()
after_raw  = open(sys.argv[2]).read()
before = json.loads(before_raw)
after  = json.loads(after_raw)
old_cmd = before["statusLine"]["command"]
new_cmd = after["statusLine"]["command"]
restored = after_raw.replace(json.dumps(new_cmd), json.dumps(old_cmd))
b2 = dict(before); a2 = dict(after)
b2["statusLine"] = dict(b2["statusLine"]); a2["statusLine"] = dict(a2["statusLine"])
b2["statusLine"].pop("command"); a2["statusLine"].pop("command")
print("BYTES_RESTORE_OK" if restored == before_raw else "BYTES_RESTORE_FAIL")
print("REST_OF_TREE_OK" if b2 == a2 else "REST_OF_TREE_FAIL")
print("COMMAND_CHANGED_OK" if old_cmd != new_cmd else "COMMAND_CHANGED_FAIL")
PY
assert "把 command 換回舊值就得到原本的 byte（其餘完全沒動）" \
  "grep -q BYTES_RESTORE_OK '$WORK/onlycmd.txt'"
assert "除了 command 之外整棵設定樹相同" "grep -q REST_OF_TREE_OK '$WORK/onlycmd.txt'"
assert "command 確實被改掉了" "grep -q COMMAND_CHANGED_OK '$WORK/onlycmd.txt'"

# ── 3. 改出來的命令真的能跑，而且輸出不變 ────────────────────────
echo "▸ 安裝後的命令跑起來與原本逐 byte 相同"
NEW_CMD="$(python3 -c "import json,sys;print(json.load(open(sys.argv[1]))['statusLine']['command'])" "$A/settings.json")"
"$A/statusline.sh" < "$PAYLOAD" > "$WORK/expect.out" 2> "$WORK/expect.err"; EXP_RC=$?
set +e
( cd /tmp && QM_STATUSLINE_CACHE_DIR="$A/cache" /bin/sh -c "$NEW_CMD" < "$PAYLOAD" \
    > "$WORK/got.out" 2> "$WORK/got.err" )
GOT_RC=$?
set -e
assert "stdout 相同" "cmp -s '$WORK/expect.out' '$WORK/got.out'"
assert "stderr 相同" "cmp -s '$WORK/expect.err' '$WORK/got.err'"
assert "離開碼相同" "[[ ${EXP_RC} -eq ${GOT_RC} ]]"
assert "payload 真的被快取起來了" \
  "cmp -s '$PAYLOAD' '$A/cache/11111111-1111-4111-8111-111111111111.json'"

# ── 4. 可重複執行 ────────────────────────────────────────────────
echo "▸ 再跑一次不會包第二層"
cp "$A/settings.json" "$WORK/apply.once"
set +e
QM_CLAUDE_DIR="$A" "$INSTALLER" --apply > "$WORK/apply2.out" 2>&1
RC2=$?
set -e
assert "離開碼 0" "[[ ${RC2} -eq 0 ]]"
assert "settings.json 沒有再變" "cmp -s '$WORK/apply.once' '$A/settings.json'"

# ── 5. 解除安裝 ──────────────────────────────────────────────────
echo "▸ --uninstall 還原"
set +e
QM_CLAUDE_DIR="$A" "$INSTALLER" --uninstall --apply > "$WORK/un.out" 2>&1
UN_RC=$?
set -e
assert "離開碼 0" "[[ ${UN_RC} -eq 0 ]]"
assert "settings.json 還原成原本的 byte" "cmp -s '$WORK/apply.before' '$A/settings.json'"
assert "wrapper 已移除" "[[ ! -e '$A/quotamonster-tee.sh' ]]"

# ── 6. 看不懂的設定要拒絕 ────────────────────────────────────────
echo "▸ 拒絕動手的情況"

R1="$WORK/no-statusline"; make_claude_dir "$R1" 'x'
python3 - "$R1/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
del d["statusLine"]
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
cp "$R1/settings.json" "$WORK/r1.before"
set +e; QM_CLAUDE_DIR="$R1" "$INSTALLER" --apply > "$WORK/r1.out" 2>&1; R1RC=$?; set -e
# ⚠️ 這裡的行為在 2026-09-21 改了，而且是**刻意**改的。
#    原本：沒有 statusLine 就拒絕（「不猜」）。
#    現在：沒有 statusLine 就**幫忙建一個**（wrapper 自己會印一行最小狀態列）。
#    為什麼不算違反「不猜」：沒有東西可以保留，就沒有東西會被猜壞。
#    那條規矩擋的是「看不懂既有的設定卻硬要包」，不是「從零建立」。
#    為什麼非改不可：〔實測〕~/.claude.json 的額度欄位不會自己更新，沒有 tee 的話
#    只剩 app 定時問的額度報表（可以關）—— 而多數新使用者沒有自訂 statusLine，
#    原本的拒絕等於讓他們裝不了 tee。
assert "沒有 statusLine 設定時改成幫忙建一個（離開碼 0）" "[[ ${R1RC} -eq 0 ]]"
assert "建出來的 command 走 tee" "grep -q 'quotamonster-tee.sh' '$R1/settings.json'"
assert "建出來的 command type 是 command" \
  "python3 -c \"import json;d=json.load(open('$R1/settings.json'));import sys;sys.exit(0 if d['statusLine']['type']=='command' else 1)\""
assert "建出來的那條命令真的跑得出非空輸出" \
  "[[ -n \$(printf '%s' '{\"session_id\":\"11111111-1111-4111-8111-111111111111\",\"model\":{\"display_name\":\"X\"}}' | QM_STATUSLINE_CACHE_DIR='$R1/cache' bash '$R1/quotamonster-tee.sh') ]]"
assert "從零建立時也留下備份" "[[ -n \$(find '$R1' -name 'settings.json.bak-*' -print -quit) ]]"
# ⚠️ 只有「從零建立」放行。**看不懂既有的設定仍然要拒絕** —— 下面幾則守著。
assert "從零建立之後，settings.json 其餘部分沒有被動到" \
  "python3 -c \"import json;a=json.load(open('$WORK/r1.before'));b=json.load(open('$R1/settings.json'));b.pop('statusLine');import sys;sys.exit(0 if a==b else 1)\""

# ⚠️ 從零建立之後的 --uninstall 必須把**整個 statusLine 拿掉**，
#    不是把 command 還原成空字串 —— 那會留下一個 command 是 "" 的 statusLine，
#    Claude Code 會拿空命令去跑，狀態列整條變空白。
QM_CLAUDE_DIR="$R1" "$INSTALLER" --uninstall --apply > "$WORK/r1.un.out" 2>&1
assert "從零建立之後 --uninstall 把整個 statusLine 拿掉" \
  "python3 -c \"import json;d=json.load(open('$R1/settings.json'));import sys;sys.exit(0 if 'statusLine' not in d else 1)\""
assert "從零建立之後 --uninstall 還原成原本的 byte" "cmp -s '$WORK/r1.before' '$R1/settings.json'"
assert "從零建立之後 --uninstall 也移除 wrapper" "[[ ! -e '$R1/quotamonster-tee.sh' ]]"

R2="$WORK/not-a-file"; make_claude_dir "$R2" 'npx ccstatusline@latest --fancy'
cp "$R2/settings.json" "$WORK/r2.before"
set +e; QM_CLAUDE_DIR="$R2" "$INSTALLER" --apply > "$WORK/r2.out" 2>&1; R2RC=$?; set -e
assert "原本的命令不是可執行檔時拒絕（不猜）" "[[ ${R2RC} -ne 0 ]]"
assert "拒絕時不動 settings.json" "cmp -s '$WORK/r2.before' '$R2/settings.json'"
assert "拒絕時說得出原因" "grep -q 'ccstatusline' '$WORK/r2.out'"

R3="$WORK/bad-json"; make_claude_dir "$R3" 'x'
printf '{ this is not json' > "$R3/settings.json"
cp "$R3/settings.json" "$WORK/r3.before"
set +e; QM_CLAUDE_DIR="$R3" "$INSTALLER" --apply > "$WORK/r3.out" 2>&1; R3RC=$?; set -e
assert "settings.json 不是合法 JSON 時拒絕" "[[ ${R3RC} -ne 0 ]]"
assert "壞 JSON 不會被改寫" "cmp -s '$WORK/r3.before' '$R3/settings.json'"

# ── 第一次使用者：沒有 settings.json、或它是空物件 ────────────────
# ⚠️ 「settings.json 不存在時拒絕」原本釘在這裡，2026-12-26 刻意改掉。
#    〔實測 2026-12-26，乾淨環境走一次第一次使用者的路徑〕沒有這個檔時只印
#    「找不到」就結束，沒有下一步；內容是 `{}` 時插出尾端逗號，使用者看到
#    Python traceback。兩種都把新使用者擋在門外，理由與上面「從零建立」相同：
#    沒有東西可以保留，就沒有東西會被猜壞。
#    仍然拒絕的：連 ~/.claude 這個資料夾都沒有（那是 Claude Code 沒跑過，
#    幫忙建資料夾才是猜）。
echo "▸ 第一次使用者"

is_tee_json() {   # $1 = settings.json：合法 JSON，而且 statusLine 走 tee
  python3 -c "
import json, sys
d = json.load(open(sys.argv[1]))
sl = d['statusLine']
sys.exit(0 if sl['type'] == 'command' and 'quotamonster-tee.sh' in sl['command'] else 1)
" "$1" 2>/dev/null
}

R4="$WORK/no-settings"; rm -rf "$R4"; mkdir -p "$R4"
set +e; QM_CLAUDE_DIR="$R4" "$INSTALLER" > "$WORK/r4.dry.out" 2>&1; R4DRY=$?; set -e
assert "沒有 settings.json：預覽離開碼 0" "[[ ${R4DRY} -eq 0 ]]"
assert "沒有 settings.json：預覽不建立任何檔案" "[[ -z \$(ls -A '$R4') ]]"
assert "沒有 settings.json：預覽說得出會新建這個檔" "grep -q '新建' '$WORK/r4.dry.out'"
set +e; QM_CLAUDE_DIR="$R4" "$INSTALLER" --apply > "$WORK/r4.out" 2>&1; R4RC=$?; set -e
assert "沒有 settings.json：--apply 離開碼 0" "[[ ${R4RC} -eq 0 ]]"
assert "沒有 settings.json：建出來的檔是合法 JSON 且走 tee" "is_tee_json '$R4/settings.json'"
assert "沒有 settings.json：wrapper 裝上了" "[[ -x '$R4/quotamonster-tee.sh' ]]"
assert "沒有 settings.json：不留下假的備份（沒有東西可以備份）" \
  "[[ -z \$(find '$R4' -name 'settings.json.bak-*' -print -quit) ]]"
set +e; QM_CLAUDE_DIR="$R4" "$INSTALLER" --apply > "$WORK/r4.again.out" 2>&1; R4AGAIN=$?; set -e
assert "沒有 settings.json：再裝一次不會再包一層" \
  "[[ ${R4AGAIN} -eq 0 && \$(grep -c 'quotamonster-tee.sh' '$R4/settings.json') -eq 1 ]]"
set +e; QM_CLAUDE_DIR="$R4" "$INSTALLER" --uninstall --apply > "$WORK/r4.un.out" 2>&1; R4UN=$?; set -e
assert "沒有 settings.json：--uninstall 離開碼 0" "[[ ${R4UN} -eq 0 ]]"
assert "沒有 settings.json：--uninstall 把自己建的檔拿掉（回到「沒有這個檔」，不是留一個空的）" \
  "[[ ! -e '$R4/settings.json' ]]"
assert "沒有 settings.json：--uninstall 之後只剩那份解除前的備份" \
  "[[ -z \$(ls -A '$R4' | grep -v '^settings.json.bak-') ]]"

# 自己建的檔，使用者之後又加了別的設定 → 解除安裝只拿掉 statusLine，檔要留著。
R4B="$WORK/no-settings-then-edited"; rm -rf "$R4B"; mkdir -p "$R4B"
QM_CLAUDE_DIR="$R4B" "$INSTALLER" --apply > "$WORK/r4b.out" 2>&1
python3 - "$R4B/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["model"] = "sonnet"
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
set +e; QM_CLAUDE_DIR="$R4B" "$INSTALLER" --uninstall --apply > "$WORK/r4b.un.out" 2>&1; R4BUN=$?; set -e
assert "自己建的檔被加了別的設定：--uninstall 離開碼 0" "[[ ${R4BUN} -eq 0 ]]"
assert "自己建的檔被加了別的設定：檔留著、別的設定還在、statusLine 拿掉" \
  "python3 -c \"import json,sys;d=json.load(open('$R4B/settings.json'));sys.exit(0 if d=={'model':'sonnet'} else 1)\""

R4C="$WORK/no-claude-dir"; rm -rf "$R4C"
set +e; QM_CLAUDE_DIR="$R4C" "$INSTALLER" --apply > "$WORK/r4c.out" 2>&1; R4CRC=$?; set -e
assert "連 ~/.claude 資料夾都沒有時拒絕" "[[ ${R4CRC} -ne 0 ]]"
assert "連資料夾都沒有時不幫忙建" "[[ ! -e '$R4C' ]]"
assert "連資料夾都沒有時不噴 traceback" "! grep -q 'Traceback' '$WORK/r4c.out'"
# 這時要說得出下一步（先開一次 Claude Code），不是只說某條路徑不存在。
assert "連資料夾都沒有時說得出下一步" "grep -q '先開一次 Claude Code' '$WORK/r4c.out'"

# 沒裝過（根本沒有 statusLine）就跑 --uninstall：〔實測 2026-12-26〕原本拿 None 做
# `in` 判斷，丟 TypeError。要的是一句「沒有東西要還原」。
R4D="$WORK/uninstall-without-statusline"; rm -rf "$R4D"; mkdir -p "$R4D"
printf '{\n  "model": "sonnet"\n}\n' > "$R4D/settings.json"
cp "$R4D/settings.json" "$WORK/r4d.before"
set +e; QM_CLAUDE_DIR="$R4D" "$INSTALLER" --uninstall --apply > "$WORK/r4d.out" 2>&1; R4DRC=$?; set -e
assert "沒有 statusLine 時 --uninstall 離開碼 0、不噴 traceback" \
  "[[ ${R4DRC} -eq 0 ]] && ! grep -q 'Traceback' '$WORK/r4d.out'"
assert "沒有 statusLine 時 --uninstall 不動 settings.json、不留備份" \
  "cmp -s '$WORK/r4d.before' '$R4D/settings.json' && [[ -z \$(find '$R4D' -name 'settings.json.bak-*' -print -quit) ]]"

# 過期的「新建」記號：上一次是新建的，之後使用者自己把 statusLine 拿掉、留下一個 {}。
# 這次安裝面對的是**使用者的** {}，解除安裝要還原成它，不可以因為舊記號把檔刪掉。
R4E="$WORK/stale-created-marker"; rm -rf "$R4E"; mkdir -p "$R4E"
printf '{}\n' > "$R4E/settings.json"; : > "$R4E/quotamonster-tee.created-settings"
cp "$R4E/settings.json" "$WORK/r4e.before"
QM_CLAUDE_DIR="$R4E" "$INSTALLER" --apply > "$WORK/r4e.out" 2>&1
set +e; QM_CLAUDE_DIR="$R4E" "$INSTALLER" --uninstall --apply > "$WORK/r4e.un.out" 2>&1; R4EUN=$?; set -e
assert "過期的新建記號：--uninstall 還原成使用者原本的 {}，不刪檔" \
  "[[ ${R4EUN} -eq 0 ]] && cmp -s '$WORK/r4e.before' '$R4E/settings.json'"

# ── 獨立審查（2026-12-26）抓到的：新建與刪檔那條路的邊界 ────────────
echo "▸ 新建與刪檔的邊界"

# settings.json 的位置上有東西、但不是一個讀得到的檔 → 不是「沒有這個檔」，要拒絕。
# 第一版把 `not isfile` 當成「沒有」，結果寫到一半才失敗，留下半套安裝。
V1="$WORK/dangling-no-parent"; rm -rf "$V1"; mkdir -p "$V1"
ln -s "$WORK/no-such-dir/s.json" "$V1/settings.json"
set +e; QM_CLAUDE_DIR="$V1" "$INSTALLER" --apply > "$WORK/v1.out" 2>&1; V1RC=$?; set -e
assert "懸空 symlink、目標的資料夾也不在：拒絕、不噴 traceback" \
  "[[ ${V1RC} -ne 0 ]] && ! grep -q 'Traceback' '$WORK/v1.out'"
assert "懸空 symlink、目標的資料夾也不在：什麼都沒寫（只剩那個連結）" \
  "[[ \"\$(ls -A '$V1')\" == 'settings.json' && -L '$V1/settings.json' ]]"

V2="$WORK/settings-is-dir"; rm -rf "$V2"; mkdir -p "$V2/settings.json"
set +e; QM_CLAUDE_DIR="$V2" "$INSTALLER" --apply > "$WORK/v2.out" 2>&1; V2RC=$?; set -e
assert "settings.json 是資料夾：拒絕、不噴 traceback" \
  "[[ ${V2RC} -ne 0 ]] && ! grep -q 'Traceback' '$WORK/v2.out'"
assert "settings.json 是資料夾：什麼都沒寫" "[[ \"\$(ls -A '$V2')\" == 'settings.json' ]]"

# 懸空 symlink 但目標的資料夾在（dotfiles 還沒放那個檔）：新建寫到目標，
# 解除刪的是**目標**，連結要留著 —— 回到原本的樣子。
V3="$WORK/dangling-with-parent"; rm -rf "$V3" "$WORK/dotfiles"; mkdir -p "$V3" "$WORK/dotfiles"
ln -s "$WORK/dotfiles/s.json" "$V3/settings.json"
QM_CLAUDE_DIR="$V3" "$INSTALLER" --apply > "$WORK/v3.out" 2>&1
assert "懸空 symlink、資料夾在：新建寫到連結的目標，連結還是連結" \
  "[[ -L '$V3/settings.json' ]] && is_tee_json '$WORK/dotfiles/s.json'"
QM_CLAUDE_DIR="$V3" "$INSTALLER" --uninstall --apply > "$WORK/v3.un.out" 2>&1
assert "懸空 symlink、資料夾在：解除刪的是目標，連結留著" \
  "[[ -L '$V3/settings.json' && ! -e '$WORK/dotfiles/s.json' ]]"

# 解除安裝的預覽：這條路會刪檔，不帶 --apply 一個 byte 都不可以動。
V4="$WORK/uninstall-preview"; rm -rf "$V4"; mkdir -p "$V4"
QM_CLAUDE_DIR="$V4" "$INSTALLER" --apply > "$WORK/v4.out" 2>&1
cp "$V4/settings.json" "$WORK/v4.before"; ls -A "$V4" > "$WORK/v4.ls.before"
set +e; QM_CLAUDE_DIR="$V4" "$INSTALLER" --uninstall > "$WORK/v4.un.out" 2>&1; V4RC=$?; set -e
ls -A "$V4" > "$WORK/v4.ls.after"
assert "解除安裝的預覽：離開碼 0，檔案清單與 settings.json 都沒變" \
  "[[ ${V4RC} -eq 0 ]] && cmp -s '$WORK/v4.ls.before' '$WORK/v4.ls.after' && cmp -s '$WORK/v4.before' '$V4/settings.json'"
# 刪檔之前要先留備份，而且備份是刪掉的那份內容。
QM_CLAUDE_DIR="$V4" "$INSTALLER" --uninstall --apply > "$WORK/v4.un2.out" 2>&1
assert "刪掉自己建的檔之前留了備份，內容與被刪的那份相同" \
  "cmp -s '$WORK/v4.before' \"\$(find '$V4' -name 'settings.json.bak-*' -print -quit)\""

# 存檔時把結尾換行去掉（很多編輯器會）：拿掉之後仍然「什麼都不剩」，照樣刪檔。
V5="$WORK/created-no-trailing-newline"; rm -rf "$V5"; mkdir -p "$V5"
QM_CLAUDE_DIR="$V5" "$INSTALLER" --apply > "$WORK/v5.out" 2>&1
printf '%s' "$(cat "$V5/settings.json")" > "$V5/settings.json"
QM_CLAUDE_DIR="$V5" "$INSTALLER" --uninstall --apply > "$WORK/v5.un.out" 2>&1
assert "新建的檔少了結尾換行：解除仍然把它拿掉" "[[ ! -e '$V5/settings.json' ]]"

# 新建的檔被改成拿不掉的樣子：拒絕是對的，但不可以叫人去找一份不存在的備份
# （新建時沒有東西可以備份）。兩種寫法：鍵加在 statusLine 上面、逗號開頭的排版。
V6N=0
for edit in above leading-comma; do
  V6N=$((V6N + 1))
  V6="$WORK/created-then-${edit}"; rm -rf "$V6"; mkdir -p "$V6"
  QM_CLAUDE_DIR="$V6" "$INSTALLER" --apply > "$WORK/v6.${V6N}.out" 2>&1
  python3 - "$V6/settings.json" "$edit" <<'PY'
import sys
p, edit = sys.argv[1], sys.argv[2]
raw = open(p).read()
if edit == "above":
    raw = raw.replace('{\n  "statusLine"', '{\n  "model": "x",\n  "statusLine"', 1)
else:
    raw = raw.replace('\n  }\n}', '\n  }\n  ,"model": "x"\n}', 1)
open(p, "w").write(raw)
PY
  cp "$V6/settings.json" "$WORK/v6.${V6N}.before"
  set +e; QM_CLAUDE_DIR="$V6" "$INSTALLER" --uninstall --apply > "$WORK/v6.${V6N}.un.out" 2>&1; V6RC=$?; set -e
  assert "新建的檔被改過（${edit}）：拒絕、不噴 traceback、不動檔" \
    "[[ ${V6RC} -ne 0 ]] && ! grep -q 'Traceback' '$WORK/v6.${V6N}.un.out' && cmp -s '$WORK/v6.${V6N}.before' '$V6/settings.json'"
  assert "新建的檔被改過（${edit}）：不叫人去找不存在的備份，改說自己刪那一段" \
    "! grep -q 'bak-' '$WORK/v6.${V6N}.un.out' && grep -q '自己' '$WORK/v6.${V6N}.un.out'"
done

# 沒有檔就跑解除：與「有檔但沒裝過」同一句話、同一個離開碼。
V7="$WORK/uninstall-no-file"; rm -rf "$V7"; mkdir -p "$V7"
set +e; QM_CLAUDE_DIR="$V7" "$INSTALLER" --uninstall --apply > "$WORK/v7.out" 2>&1; V7RC=$?; set -e
assert "沒有 settings.json 就跑 --uninstall：離開碼 0、說沒有東西要還原、不建檔" \
  "[[ ${V7RC} -eq 0 && -z \$(ls -A '$V7') ]] && grep -q '沒有東西要還原' '$WORK/v7.out'"

# `"statusLine": null` 不是「沒有 statusLine」：插一段進去會變成兩個同名的鍵，
# 後面的 null 生效，tee 根本沒接上，卻印「已建立」。看不懂 → 拒絕。
V8="$WORK/statusline-null"; rm -rf "$V8"; mkdir -p "$V8"
printf '{\n  "statusLine": null,\n  "model": "x"\n}\n' > "$V8/settings.json"
cp "$V8/settings.json" "$WORK/v8.before"
set +e; QM_CLAUDE_DIR="$V8" "$INSTALLER" --apply > "$WORK/v8.out" 2>&1; V8RC=$?; set -e
assert "statusLine 是 null：拒絕、不動檔" \
  "[[ ${V8RC} -ne 0 ]] && ! grep -q 'Traceback' '$WORK/v8.out' && cmp -s '$WORK/v8.before' '$V8/settings.json'"

# 合法 JSON 但不是物件、或根本不是 UTF-8：拒絕，不是 traceback。
V9N=0
for body in '[]' 'null' '"x"' '\377\376'; do
  V9N=$((V9N + 1))
  V9="$WORK/not-object-${V9N}"; rm -rf "$V9"; mkdir -p "$V9"
  printf "$body" > "$V9/settings.json"; cp "$V9/settings.json" "$WORK/v9.${V9N}.before"
  for action in "--apply" "--uninstall --apply"; do
    set +e; QM_CLAUDE_DIR="$V9" "$INSTALLER" $action > "$WORK/v9.out" 2>&1; V9RC=$?; set -e
    assert "settings.json 是第 ${V9N} 種怪內容（${action}）：拒絕、不噴 traceback、不動檔" \
      "[[ ${V9RC} -ne 0 ]] && ! grep -q 'Traceback' '$WORK/v9.out' && cmp -s '$WORK/v9.${V9N}.before' '$V9/settings.json'"
  done
done

# 備份檔的權限：0600 的 settings.json（裡面可能有 env）備份不可以是 0644。
V10="$WORK/backup-perm"; rm -rf "$V10"; mkdir -p "$V10"
printf '{\n  "model": "x"\n}\n' > "$V10/settings.json"; chmod 0600 "$V10/settings.json"
( umask 022; QM_CLAUDE_DIR="$V10" "$INSTALLER" --apply > "$WORK/v10.out" 2>&1 )
assert "0600 的 settings.json 的備份也是 0600" \
  "[[ \"\$(stat -f '%Lp' \"\$(find '$V10' -name 'settings.json.bak-*' -print -quit)\")\" == '600' ]]"

# 空物件的幾種寫法：插入 statusLine 不可以留下尾端逗號。
EMPTY_N=0
for empty in '{}' '{}\n' '{\n}\n' '{ }\n' '{\r\n}\r\n'; do
  EMPTY_N=$((EMPTY_N + 1))
  E="$WORK/empty-${EMPTY_N}"; rm -rf "$E"; mkdir -p "$E"
  printf "$empty" > "$E/settings.json"
  cp "$E/settings.json" "$WORK/empty-${EMPTY_N}.before"
  set +e; QM_CLAUDE_DIR="$E" "$INSTALLER" --apply > "$WORK/empty-${EMPTY_N}.out" 2>&1; ERC=$?; set -e
  assert "空物件 ${empty}：--apply 離開碼 0" "[[ ${ERC} -eq 0 ]]"
  assert "空物件 ${empty}：不噴 traceback" "! grep -q 'Traceback' '$WORK/empty-${EMPTY_N}.out'"
  assert "空物件 ${empty}：結果是合法 JSON 且走 tee" "is_tee_json '$E/settings.json'"
  assert "空物件 ${empty}：備份與原檔逐 byte 相同" \
    "cmp -s '$WORK/empty-${EMPTY_N}.before' \"\$(find '$E' -name 'settings.json.bak-*' -print -quit)\""
  set +e; QM_CLAUDE_DIR="$E" "$INSTALLER" --uninstall --apply > "$WORK/empty-${EMPTY_N}.un.out" 2>&1; EUN=$?; set -e
  assert "空物件 ${empty}：--uninstall 還原成原本的 byte" \
    "[[ ${EUN} -eq 0 ]] && cmp -s '$WORK/empty-${EMPTY_N}.before' '$E/settings.json'"
done

# ── code review 補的：會弄壞使用者設定的幾種形狀 ─────────────────
echo "▸ 不會弄壞的形狀"

# 1) settings.json 是 symlink（dotfiles 管理：stow / chezmoi / yadm 都這樣）
SL="$WORK/symlink"; make_claude_dir "$SL" "$WORK/symlink/statusline.sh"
mkdir -p "$WORK/dotfiles"
mv "$SL/settings.json" "$WORK/dotfiles/settings.json"
ln -s "$WORK/dotfiles/settings.json" "$SL/settings.json"
cp "$WORK/dotfiles/settings.json" "$WORK/symlink.before"
set +e; QM_CLAUDE_DIR="$SL" "$INSTALLER" --apply > "$WORK/sl.out" 2>&1; SLRC=$?; set -e
assert "symlink 的 settings.json 安裝後仍然是 symlink" "[[ -L '$SL/settings.json' ]]"
assert "寫的是 symlink 指到的那個檔，不是把 symlink 換成普通檔" \
  "grep -q quotamonster-tee '$WORK/dotfiles/settings.json'"
set +e; QM_CLAUDE_DIR="$SL" "$INSTALLER" --uninstall --apply > /dev/null 2>&1; set -e
assert "symlink 情況下 --uninstall 還原成原本的 byte" \
  "cmp -s '$WORK/symlink.before' '$WORK/dotfiles/settings.json'"

# 2) CRLF 換行（Windows 編輯過、或 core.autocrlf 簽出來的 dotfiles）
CR="$WORK/crlf"; make_claude_dir "$CR" "$WORK/crlf/statusline.sh"
python3 - "$CR/settings.json" <<'PY'
import sys
p = sys.argv[1]
with open(p, "rb") as f:
    data = f.read()
with open(p, "wb") as f:
    f.write(data.replace(b"\n", b"\r\n"))
PY
cp "$CR/settings.json" "$WORK/crlf.before"
set +e; QM_CLAUDE_DIR="$CR" "$INSTALLER" --apply > /dev/null 2>&1; set -e
CRBAK="$(find "$CR" -name 'settings.json.bak-*' | head -1)"
assert "CRLF 檔的備份與原檔逐 byte 相同（不可以被偷偷轉成 LF）" \
  "cmp -s '$WORK/crlf.before' '$CRBAK'"
assert "CRLF 檔安裝後仍然是 CRLF" \
  "[[ \$(grep -c \$'\\r' '$CR/settings.json') -gt 0 ]]"
set +e; QM_CLAUDE_DIR="$CR" "$INSTALLER" --uninstall --apply > /dev/null 2>&1; set -e
assert "CRLF 檔 --uninstall 還原成原本的 byte" \
  "cmp -s '$WORK/crlf.before' '$CR/settings.json'"

# 3) 命令字串在檔案裡是 \u 跳脫的（json.dump 預設、很多格式化工具也這樣）
UE="$WORK/uescape"; rm -rf "$UE"; mkdir -p "$UE"
cat > "$UE/狀態列.sh" <<'INNER'
#!/usr/bin/env bash
cat >/dev/null
printf 'zh inner'
INNER
chmod +x "$UE/狀態列.sh"
python3 - "$UE" <<'PY'
import json, sys, os
d = sys.argv[1]
cfg = {"model": "opus[1m]",
       "statusLine": {"type": "command", "command": os.path.join(d, "狀態列.sh")},
       "theme": "dark"}
# ensure_ascii=True → 非 ASCII 會變成 \uXXXX
open(os.path.join(d, "settings.json"), "w").write(json.dumps(cfg, indent=2) + "\n")
PY
cp "$UE/settings.json" "$WORK/uescape.before"
set +e; QM_CLAUDE_DIR="$UE" "$INSTALLER" --apply > "$WORK/ue.out" 2>&1; UERC=$?; set -e
assert "\\u 跳脫的非 ASCII 路徑可以安裝" "[[ ${UERC} -eq 0 ]]"
set +e; QM_CLAUDE_DIR="$UE" "$INSTALLER" --uninstall --apply > /dev/null 2>&1; set -e
assert "\\u 跳脫的情況下 --uninstall 還原成原本的 byte" \
  "cmp -s '$WORK/uescape.before' '$UE/settings.json'"

# ── settings.json 的權限不可以被放寬 ─────────────────────────────
# os.replace() 換上去的是新建的檔，權限由當下 umask 決定、不繼承被換掉的那一個。
# 〔實測 2026-09-21〕一個 0600 的 settings.json（裡面放 hooks 與 env）
# 裝完之後變成 0644 —— 同群組與其他人都讀得到。
echo "▸ 權限"
PERM="$WORK/perm"
make_claude_dir "$PERM" "$PERM/statusline.sh"
chmod 0600 "$PERM/settings.json"
PERM_BEFORE="$(stat -f '%Lp' "$PERM/settings.json")"
QM_CLAUDE_DIR="$PERM" "$INSTALLER" --apply >/dev/null 2>&1
PERM_AFTER="$(stat -f '%Lp' "$PERM/settings.json")"
assert "0600 的 settings.json 裝完之後還是 0600（不是 0644）" \
  "[[ '${PERM_BEFORE}' == '${PERM_AFTER}' ]]"

# 同一件事在「已經裝過、再跑一次」那條路徑上也要成立
QM_CLAUDE_DIR="$PERM" "$INSTALLER" --apply >/dev/null 2>&1
assert "重複安裝也不放寬權限" \
  "[[ '${PERM_BEFORE}' == \"\$(stat -f '%Lp' '$PERM/settings.json')\" ]]"

# ── wrapper 必須用 rename 換，不可以就地覆寫 ──────────────────────
# wrapper 正在被每一次狀態列渲染呼叫。就地覆寫有一個 truncate 空窗，
# 〔實測〕落在那個空窗的渲染會讀到殘檔 —— 12 種長度的殘檔 stdout 全是 0 byte。
# rename 沒有那個空窗。兩者的可觀測差別：inode 會不會變。
echo "▸ wrapper 原子換檔"
INO_BEFORE="$(stat -f '%i' "$PERM/quotamonster-tee.sh")"
# 先弄髒它，確保接下來那次安裝真的有東西要換
printf '# dirty\n' >> "$PERM/quotamonster-tee.sh"
QM_CLAUDE_DIR="$PERM" "$INSTALLER" --apply >/dev/null 2>&1
INO_AFTER="$(stat -f '%i' "$PERM/quotamonster-tee.sh")"
assert "換 wrapper 走 rename（inode 改變），不是就地覆寫" \
  "[[ '${INO_BEFORE}' != '${INO_AFTER}' ]]"
assert "換完之後 wrapper 與 repo 裡的那份逐 byte 相同" \
  "cmp -s '$ROOT/scripts/quotamonster-tee.sh' '$PERM/quotamonster-tee.sh'"
assert "沒有留下 .qm-tmp 殘檔" \
  "[[ -z \$(find '$PERM' -name '*.qm-tmp' -print -quit) ]]"

# ── 之前沒測到的拒絕條件 ─────────────────────────────────────────
echo "▸ 之前沒測到的拒絕條件"

R5="$WORK/not-executable"; make_claude_dir "$R5" "$WORK/not-executable/statusline.sh"
chmod 644 "$R5/statusline.sh"
cp "$R5/settings.json" "$WORK/r5.before"
set +e; QM_CLAUDE_DIR="$R5" "$INSTALLER" --apply > "$WORK/r5.out" 2>&1; R5RC=$?; set -e
assert "命令指向不可執行的檔案時拒絕" "[[ ${R5RC} -ne 0 ]]"
assert "不可執行時不動 settings.json" "cmp -s '$WORK/r5.before' '$R5/settings.json'"

R6="$WORK/bad-type"; make_claude_dir "$R6" "$WORK/bad-type/statusline.sh"
python3 - "$R6/settings.json" <<'PY'
import json, sys
p = sys.argv[1]
d = json.load(open(p))
d["statusLine"]["type"] = "static"
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
cp "$R6/settings.json" "$WORK/r6.before"
set +e; QM_CLAUDE_DIR="$R6" "$INSTALLER" --apply > "$WORK/r6.out" 2>&1; R6RC=$?; set -e
assert "statusLine.type 不是 command 時拒絕" "[[ ${R6RC} -ne 0 ]]"
assert "type 不對時不動 settings.json" "cmp -s '$WORK/r6.before' '$R6/settings.json'"

# 同一個命令字串在檔案裡出現兩次（例如某個 hook 也跑同一支腳本）
R7="$WORK/ambiguous"; make_claude_dir "$R7" "$WORK/ambiguous/statusline.sh"
python3 - "$R7/settings.json" "$WORK/ambiguous/statusline.sh" <<'PY'
import json, sys
p, cmd = sys.argv[1], sys.argv[2]
d = json.load(open(p))
d["hooks"]["Stop"] = [{"hooks": [{"type": "command", "command": cmd}]}]
open(p, "w").write(json.dumps(d, indent=2) + "\n")
PY
cp "$R7/settings.json" "$WORK/r7.before"
set +e; QM_CLAUDE_DIR="$R7" "$INSTALLER" --apply > "$WORK/r7.out" 2>&1; R7RC=$?; set -e
assert "命令字串在檔案裡不只出現一次時拒絕（不猜該改哪一個）" "[[ ${R7RC} -ne 0 ]]"
assert "有歧義時不動 settings.json" "cmp -s '$WORK/r7.before' '$R7/settings.json'"

# --help 不可以把程式碼印出來當說明
set +e; HELP="$("$INSTALLER" --help 2>&1)"; set -e
assert "--help 不會把 set -euo pipefail 當成說明印出來" \
  "[[ '$HELP' != *'set -euo pipefail'* ]]"
assert "--help 印得出用法" "[[ '$HELP' == *'--uninstall'* ]]"

echo
REACHED_END=1
if (( FAIL == 0 )); then
  echo "✓ ${PASS} 項全數通過"
else
  echo "✗ ${FAIL} 項失敗（通過 ${PASS} 項）" >&2
  exit 1
fi
