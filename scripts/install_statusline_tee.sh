#!/usr/bin/env bash
# 為什麼需要這支腳本：
# statusline tee 要生效，Claude Code 呼叫的那條命令就必須改成先經過 wrapper。
# 那條命令住在 ~/.claude/settings.json —— 一個同時放著 hooks、plugin 設定、
# 主題的檔案。改壞它不是「功能沒生效」，是使用者的環境壞掉。
#
# 所以這支腳本的預設行為是「只印 diff，什麼都不改」。要真的動手得明講 --apply。
#
#   bash scripts/install_statusline_tee.sh              # 看 diff
#   bash scripts/install_statusline_tee.sh --apply      # 安裝
#   bash scripts/install_statusline_tee.sh --uninstall --apply   # 還原
#
# 環境變數 QM_CLAUDE_DIR 可以指到別的目錄（測試用，預設 ~/.claude）。
#
# 保證（每一條都有對應的測試，見 scripts/test_install_statusline_tee.sh）：
#   - 只有 statusLine.command 這一個字串會變，檔案其餘 byte 完全不動
#   - 動手之前一定留下時間戳備份
#   - 原本的命令字串原樣存進 quotamonster-tee.original，--uninstall 逐 byte 還原
#   - 看不懂的設定（statusLine 形狀不對、命令不是可執行檔、JSON 壞掉）一律拒絕，不猜
#   - **完全沒有 statusLine 時改成「從零建立」一條**（2026-09-21 起）——
#     沒有東西可以保留，就沒有東西會被猜壞；而 ~/.claude.json 的額度欄位
#     不會自己更新，沒有 tee 的話只剩 app 定時問的額度報表（可以關），
#     拒絕等於讓多數新使用者拿不到跟著每次回應更新的數字。
#     --uninstall 會把整段拿掉，回到原本的 byte。
#   - **連 settings.json 都沒有時新建一個只有 statusLine 的**（2026-12-26 起，
#     理由同上）；--uninstall 會把自己建的那個檔拿掉（之後在那一段後面加了別的
#     設定就留著、只拿掉 statusLine；那一段被改到認不出來就拒絕，不猜）。
#     連 ~/.claude 資料夾都沒有時仍然拒絕。
set -euo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLAUDE_DIR="${QM_CLAUDE_DIR:-$HOME/.claude}"

MODE=show
ACTION=install
for arg in "$@"; do
  case "$arg" in
    --apply)     MODE=apply ;;
    --uninstall) ACTION=uninstall ;;
    -h|--help)
      # 從第 2 行開始印註解，遇到第一行不是註解就停。
      # 寫死行號會在說明變長變短時把 set -euo pipefail 當成說明印出來。
      awk 'NR>1 { if ($0 !~ /^#/) exit; sub(/^# ?/, ""); print }' "${BASH_SOURCE[0]}"
      exit 0 ;;
    *)
      echo "✗ 不認得的參數：$arg" >&2
      exit 2 ;;
  esac
done

exec python3 - "$ROOT" "$CLAUDE_DIR" "$MODE" "$ACTION" <<'PY'
import difflib, json, os, shlex, shutil, sys, time

ROOT, CLAUDE_DIR, MODE, ACTION = sys.argv[1:5]

SETTINGS    = os.path.join(CLAUDE_DIR, "settings.json")
# dotfiles 管理工具（stow / chezmoi / yadm）會把 settings.json 做成 symlink。
# os.replace() 換掉的是**連結本身**，會把 symlink 變成普通檔，
# 而 dotfiles 倉庫裡那份從此被孤立、使用者的還原流程也失效。
# 所有讀寫都走 realpath。
SETTINGS_REAL = os.path.realpath(SETTINGS)
WRAPPER_SRC = os.path.join(ROOT, "scripts", "quotamonster-tee.sh")
WRAPPER_DST = os.path.join(CLAUDE_DIR, "quotamonster-tee.sh")
ORIGINAL    = os.path.join(CLAUDE_DIR, "quotamonster-tee.original")
MARKER      = "quotamonster-tee.sh"
# 這個檔在＝settings.json 是這支腳本**新建**的（安裝前根本沒有那個檔）。
# --uninstall 靠它分辨「原本沒有檔」與「原本是空物件」：前者把檔拿掉，後者留一個 {}。
CREATED     = os.path.join(CLAUDE_DIR, "quotamonster-tee.created-settings")
# 新建時當成「原本的內容」的那個字串。新建出來的檔＝對它做 insert_status_line。
BLANK       = "{}\n"


def die(msg):
    print("✗ " + msg, file=sys.stderr)
    sys.exit(1)


def shell_quote(path):
    """把絕對路徑變成一段安全的 shell 字面量。

    在 $HOME 底下的路徑寫成 "$HOME/..." —— 使用者打開 settings.json 一眼看得懂，
    而且換帳號也還能動。路徑裡有會被 shell 再解讀的字元時退回 shlex.quote，
    寧可醜一點也不要產生一條會壞掉的命令。
    """
    home = os.path.expanduser("~")
    if path.startswith(home + os.sep):
        rest = path[len(home) + 1:]
        if not any(c in rest for c in '"$`\\'):
            return '"$HOME/%s"' % rest
    return shlex.quote(path)


def expand(cmd):
    """把設定裡的命令字串解析成一個檔案路徑，解析不出來就回 None。"""
    try:
        parts = shlex.split(cmd)
    except ValueError:
        return None
    if len(parts) != 1:
        return None                      # 帶參數 → 不是單純的腳本路徑
    p = os.path.expanduser(os.path.expandvars(parts[0]))
    return p if os.path.isfile(p) and os.access(p, os.X_OK) else None


def read_settings(missing_ok=False):
    """回 (raw, data)。檔案不存在時 raw 是 None —— 「沒有這個檔」，與「檔案是
    空物件」不同，呼叫端要分開處理：`missing_ok`（安裝）回 (None, {})，
    否則（解除）回 (None, None)。"""
    if not os.path.isfile(SETTINGS_REAL):
        if not os.path.isdir(CLAUDE_DIR):
            die("找不到 %s 這個資料夾 —— Claude Code 還沒在這台機器上跑過？\n"
                "  先開一次 Claude Code，再回來跑這支腳本。" % CLAUDE_DIR)
        # ⚠️ 「不是一個檔」不等於「沒有這個檔」。那個位置上有別的東西（資料夾），
        # 或它是一條連到不存在的資料夾的 symlink，新建都寫不進去 ——
        # 而且會寫到一半才失敗（wrapper 與記號檔已經落地）。先在這裡擋掉。
        if os.path.exists(SETTINGS_REAL):
            die("%s 不是一個檔案。不認得的形狀，不動。" % SETTINGS)
        if not os.path.isdir(os.path.dirname(SETTINGS_REAL)):
            die("%s 是一條連到 %s 的連結，但那個資料夾不存在。不動它，先自己看一眼。"
                % (SETTINGS, SETTINGS_REAL))
        if missing_ok:
            return None, {}
        return None, None
    # newline="" 關掉 universal newline 轉換。少了它，CRLF 的 settings.json
    # 讀進來就變成 LF，「逐 byte 相同的備份」根本不是逐 byte 相同。
    try:
        raw = open(SETTINGS_REAL, encoding="utf-8", newline="").read()
        data = json.loads(raw)
    except Exception as e:
        die("%s 不是合法的 JSON（%s）。不動它，先自己看一眼。" % (SETTINGS, e))
    if not isinstance(data, dict):
        die("%s 最外層不是一個物件（是 %s）。不認得的形狀，不動。"
            % (SETTINGS, type(data).__name__))
    return raw, data


def current_command(data):
    # ⚠️ 「沒有這個鍵」與「鍵在、值是 null」要分開。後者若當成沒有、再插一段進去，
    # 檔案裡會有兩個 statusLine，JSON 解析取後面那個（null）—— tee 沒接上，
    # 卻印「已建立」。〔審查實測 2026-12-26〕
    if "statusLine" in data and data["statusLine"] is None:
        die("statusLine 是 null。不認得的形狀，不動。\n"
            "  把 settings.json 裡那一行刪掉再回來，就會從零建立一條。")
    sl = data.get("statusLine")
    if sl is None:
        # ⚠️ 這裡原本直接 die（「沒有原本的腳本就沒有東西可以包」）。
        # 2026-09-21 改成回 None，由呼叫端走「從零建立」那條路。
        #
        # 為什麼不算違反「看不懂的設定一律拒絕，不猜」：**沒有東西可以保留，
        # 就沒有東西會被猜壞。** 那條規矩擋的是「看不懂既有的設定卻硬要包」。
        # 底下 `sl` 存在但形狀不對的兩個 die 一個都沒有放寬。
        #
        # 為什麼非改不可：〔實測 2026-09-21〕`~/.claude.json` 的額度欄位不會自己
        # 更新。沒有 tee 的話只剩 app 定時問的額度報表（可以關）；而多數新使用者
        # 沒有自訂 statusLine，原本的拒絕等於讓他們裝不了 tee。
        return None
    if not isinstance(sl, dict):
        die("statusLine 不是一個物件（是 %s）。不認得的形狀，不動。" % type(sl).__name__)
    if sl.get("type") != "command":
        die('statusLine.type 是 %r，不是 "command"。不認得的形狀，不動。' % sl.get("type"))
    cmd = sl.get("command")
    if not isinstance(cmd, str) or not cmd.strip():
        die("statusLine.command 不是一個字串。不認得的形狀，不動。")
    return cmd


def encodings_of(value):
    """一個字串在 JSON 檔裡可能長的兩種樣子。

    很多工具（Python 的 json.dump 預設、不少格式化器）會把非 ASCII 寫成 \\uXXXX。
    比對與寫回都必須用**同一種**寫法，否則 --uninstall 還原出來的 byte 會與原檔不同。
    """
    literal = json.dumps(value, ensure_ascii=False)
    escaped = json.dumps(value)
    return [literal] if literal == escaped else [literal, escaped]


def swap_command(raw, old_cmd, new_cmd):
    """只換 command 那一個字串，其餘 byte 一個都不動。

    出現次數（兩種跳脫寫法加總）不是剛好一次就拒絕動手 ——
    寧可不動，也不要改到別的地方（例如剛好也跑同一支腳本的某個 hook）。
    """
    variants = encodings_of(old_cmd)
    total = sum(raw.count(v) for v in variants)
    if total != 1:
        die("在 settings.json 裡找到 %d 處與 statusLine.command 相同的字面量，\n"
            "  沒辦法保證只改到那一個。不動。" % total)
    needle = next(v for v in variants if raw.count(v) == 1)
    # 用與原檔相同的跳脫風格寫回去
    escaped_style = (needle == json.dumps(old_cmd))
    out = raw.replace(needle, json.dumps(new_cmd, ensure_ascii=escaped_style), 1)

    # 改完要能 parse，而且除了那一個字串以外整棵樹都一樣
    before = json.loads(raw)
    after = json.loads(out)
    before["statusLine"] = dict(before["statusLine"]); before["statusLine"].pop("command", None)
    probe = json.loads(out)
    probe["statusLine"] = dict(probe["statusLine"]); probe["statusLine"].pop("command", None)
    if before != probe or after["statusLine"]["command"] != new_cmd:
        die("改寫後的 settings.json 與預期不符。已中止，原檔未動。")
    return out


def show_diff(raw, out):
    print("".join(difflib.unified_diff(
        raw.splitlines(keepends=True), out.splitlines(keepends=True),
        fromfile=SETTINGS, tofile=SETTINGS + "（改後）")), end="")


def install_wrapper():
    """把 wrapper 換成 repo 裡的版本 —— **原子地**。

    ⚠️ 原本用 shutil.copyfile 就地覆寫，而那支檔案**正在被每一次狀態列渲染呼叫**。
    〔實測 2026-09-21〕把全長 5506 byte 的 wrapper 截成各種長度餵給 bash：
    12 種殘檔的 stdout **全部是 0 byte**（＝狀態列整條空白）；其中 2850/3000/5445
    byte 的殘檔 rc=1 且完全不叫內層，5445 那個甚至已經把快取寫出去了；
    2200/3500/4000/4900/5100 byte 則是 rc=2 語法錯誤。
    copyfile 的 truncate 空窗只有微秒級〔推論：與 3 秒一次的渲染重疊機率很低，
    我沒有量過那個機率〕，但這個風險完全不需要存在 —— rename 是原子的。
    """
    tmp = WRAPPER_DST + ".qm-tmp"
    shutil.copyfile(WRAPPER_SRC, tmp)
    os.chmod(tmp, 0o755)
    os.replace(tmp, WRAPPER_DST)


def write_atomically(path, text):
    """原子換檔，而且**保留目標原本的權限**。

    ⚠️ os.replace() 換上去的是新建的那個檔，它的權限由當下的 umask 決定，
    不會繼承被換掉的那一個。〔實測 2026-09-21〕一個原本 0600 的 settings.json
    （裡面放 hooks 與 env）裝完之後變成 **0644** —— 同群組與其他使用者都讀得到。
    這支腳本的整個賣點是「只動 statusLine.command 這一個字串」，
    把權限放寬顯然不在那個承諾裡面。
    """
    tmp = path + ".qm-tmp"
    try:
        mode = os.stat(path).st_mode & 0o7777
    except OSError:
        mode = None                      # 目標還不存在 → 沒有東西要保留
    with open(tmp, "w", encoding="utf-8", newline="") as f:
        f.write(text)
    if mode is not None:
        os.chmod(tmp, mode)              # 要在 replace **之前**，否則有一瞬間是寬的
    os.replace(tmp, path)


STATUS_LINE_BLOCK = ('\n  "statusLine": {\n'
                     '    "type": "command",\n'
                     '    "command": %s\n'
                     '  }')


def insert_status_line(raw, new_cmd):
    """在沒有 statusLine 的 settings.json 裡**插入**一個，其餘 byte 一個都不動。

    ⚠️ 刻意不用 `json.dumps(data)` 重寫整個檔 —— 那會把使用者的縮排、鍵的順序、
    尾端換行全部換掉，而這支腳本的整個賣點就是「只動該動的那一段」。
    JSON 的鍵沒有順序，所以插在最前面與插在最後面等價；插在最前面
    不必處理「前一個鍵要不要補逗號」。

    ⚠️ 但**後面**有沒有鍵要處理：空物件（`{}`）後面沒有東西，接逗號就是不合法的
    JSON。〔實測 2026-12-26〕settings.json 是 `{}` 的人裝的時候看到的是下面那行
    自我斷言丟出來的 traceback。空物件改接換行。
    """
    i = raw.index("{")
    tail = "\n" if json.loads(raw) == {} else ","
    block = STATUS_LINE_BLOCK % json.dumps(new_cmd) + tail
    out = raw[:i + 1] + block + raw[i + 1:]
    json.loads(out)              # 自我斷言：插出來的東西必須仍然是合法 JSON
    return out


def remove_status_line(raw):
    """把 `insert_status_line` 插進去的那一段**原樣拿掉**，回到插入前的 byte。

    ⚠️ 不可以改成「把 command 換成空字串」—— 那會留下一個 command 是 "" 的
    statusLine，Claude Code 會拿空命令去跑，狀態列整條變空白。
    「原本沒有」與「原本是空的」是兩件事（規矩：nil 不是零）。

    - Returns: 拿掉之後的內容；找不到那一段時回 None（呼叫端要拒絕動手，不猜）。
    """
    i = raw.index("{")
    for cmd in (shell_quote(WRAPPER_DST), WRAPPER_DST):
        # 兩種結尾都要認：後面有別的鍵時接的是逗號，原本是空物件時接的是換行
        # （見 insert_status_line）。同一個位置不會同時是兩者，所以不會認錯。
        for tail in (",", "\n"):
            block = STATUS_LINE_BLOCK % json.dumps(cmd) + tail
            if raw[i + 1:i + 1 + len(block)] != block:
                continue
            out = raw[:i + 1] + raw[i + 1 + len(block):]
            try:
                json.loads(out)  # 自我斷言：拿掉之後仍然是合法 JSON
            except ValueError:
                continue         # 例如後面的鍵用逗號開頭的排版接上來（`\n  ,"x": 1`）
            return out
    return None


def forget_created():
    """這次安裝面對的是一個**本來就在**的 settings.json → 上一次留下的「新建」記號作廢。

    記號可能過期：上次新建之後，使用者自己把 statusLine 拿掉、留下一個 `{}`，
    那次的 --uninstall 沒有東西要還原，記號就留在那裡。不清掉的話，這次的
    --uninstall 會把使用者的 `{}` 當成自己建的檔刪掉。
    """
    if os.path.exists(CREATED):
        os.remove(CREATED)


def backup(raw):
    dst = "%s.bak-%s" % (SETTINGS, time.strftime("%Y%m%d-%H%M%S"))
    # ⚠️ 備份與原檔同一份內容（可能有 env），權限也要跟原檔一樣。
    # 〔審查實測 2026-12-26〕原本 0600 的 settings.json，備份是 0644。
    # 用 os.open 帶 mode 建檔：先建再 chmod 會有一瞬間是寬的。
    mode = os.stat(SETTINGS_REAL).st_mode & 0o7777
    fd = os.open(dst, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, mode)
    with os.fdopen(fd, "w", encoding="utf-8", newline="") as f:
        f.write(raw)
    os.chmod(dst, mode)                  # 同名備份已經在的話，O_CREAT 的 mode 不生效
    return dst


# ── install ──────────────────────────────────────────────────────
def install():
    raw, data = read_settings(missing_ok=True)
    creating = raw is None               # 連 settings.json 都沒有 → 新建
    cmd = current_command(data)

    if cmd is None:
        # 從零建立。內層留空 → wrapper 自己印一行最小狀態列（見它的第 3 段）。
        new_cmd = shell_quote(WRAPPER_DST)
        out = insert_status_line(BLANK if creating else raw, new_cmd)
        if creating:
            raw = ""                     # diff 從「什麼都沒有」畫起
            print("▸ 找不到 %s，所以會**新建**這個檔，裡面只有狀態列這一段。" % SETTINGS)
        print("▸ 你還沒有設定過狀態列，所以這次是**從零建立**一條。")
        print("▸ 會安裝：%s" % WRAPPER_DST)
        print("▸ 沒有內層腳本 —— wrapper 會自己印出「模型 · ctx · 5h · 7d」。")
        print("▸ 之後想換成自己的：用 /statusline 設好，再跑一次 --uninstall --apply、"
              "然後重新安裝。")
        print()
        show_diff(raw, out)
        print()
        if MODE != "apply":
            print("（這是預覽。確認沒問題後加 --apply 才會真的改。）")
            return 0
        # 新建時沒有東西可以備份 —— 不留一份空的假備份（「沒有」不是「空的」）。
        bak = None if creating else backup(raw)
        install_wrapper()
        # ⚠️ ORIGINAL 寫成空字串：--uninstall 才知道「原本什麼都沒有」，
        # 要把整個 statusLine 拿掉而不是還原成某個命令。
        with open(ORIGINAL, "w", encoding="utf-8") as f:
            f.write("")
        if creating:
            with open(CREATED, "w", encoding="utf-8") as f:
                f.write("")
        else:
            forget_created()
        write_atomically(SETTINGS_REAL, out)
        print("✓ 備份：%s" % bak if bak else "✓ 新建了 %s（原本沒有，所以沒有備份）" % SETTINGS)
        print("✓ 已建立狀態列並接上 tee。下一次 Claude Code 渲染狀態列就會生效。")
        return 0

    if MARKER in cmd:
        # 已經裝過了。只把 wrapper 更新成 repo 裡的最新版，設定不動。
        if MODE == "apply":
            install_wrapper()
            print("✓ 已經安裝過，只更新了 %s" % WRAPPER_DST)
        else:
            print("✓ 已經安裝過，settings.json 不需要改動")
        return 0

    inner = expand(cmd)
    if inner is None:
        die("目前的 statusLine.command 不是一個可執行的腳本檔：\n"
            "      %s\n"
            "  這支安裝腳本只會包裝「一個可執行檔」。帶參數的命令、或是像\n"
            "  npx 這種要另外解析的寫法，包起來的風險比收益高，所以不猜。\n"
            "  要的話請自己把那條命令改成一個腳本檔再回來。" % cmd)

    new_cmd = "QM_STATUSLINE_INNER=%s %s" % (shell_quote(inner), shell_quote(WRAPPER_DST))
    out = swap_command(raw, cmd, new_cmd)

    print("▸ 會安裝：%s" % WRAPPER_DST)
    print("▸ 內層仍然是：%s" % inner)
    print()
    show_diff(raw, out)
    print()

    if MODE != "apply":
        print("（這是預覽。確認沒問題後加 --apply 才會真的改。）")
        return 0

    bak = backup(raw)
    install_wrapper()
    with open(ORIGINAL, "w", encoding="utf-8") as f:
        f.write(cmd)                      # 原樣保存，--uninstall 才能逐 byte 還原
    write_atomically(SETTINGS_REAL, out)

    print("✓ 備份：%s" % bak)
    print("✓ 原本的命令已存進：%s" % ORIGINAL)
    print("✓ 已安裝。下一次狀態列重新渲染時就會開始寫快取（改 command 會跳過 debounce，通常是立刻）。")
    return 0


# ── uninstall ────────────────────────────────────────────────────
def uninstall():
    raw, data = read_settings()
    if raw is None:
        print("✓ 沒有 %s，沒有東西要還原" % SETTINGS)
        return 0
    cmd = current_command(data)

    # cmd 是 None ＝ 根本沒有 statusLine（沒裝過）。None 不能拿來做 `in`。
    if cmd is None or MARKER not in cmd:
        print("✓ statusLine.command 本來就沒有經過 tee，沒有東西要還原")
        return 0

    # 這個檔是安裝時新建的 → 沒有備份可以指給使用者（新建時沒有東西可以備份）。
    # 這時唯一誠實的指示是「自己把那一段刪掉」。
    created = os.path.isfile(CREATED)
    by_hand = ("請自己把 %s 裡 \"statusLine\" 那一段刪掉（這個檔是安裝時新建的，沒有備份）。"
               % SETTINGS if created else
               "請自己從 %s.bak-* 裡挑一份回復。" % SETTINGS)

    if not os.path.isfile(ORIGINAL):
        die("找不到 %s，無法逐 byte 還原原本的命令。\n  %s" % (ORIGINAL, by_hand))
    old_cmd = open(ORIGINAL, encoding="utf-8").read()

    if old_cmd == "":
        # 空字串是「從零建立」留下的記號：原本**根本沒有** statusLine。
        # 這時要把整段拿掉，不是把 command 還原成空字串。
        out = remove_status_line(raw)
        if out is None:
            die("這是一個由 tee 從零建立的 statusLine，但它已經被改過，\n"
                "  沒辦法原樣拿掉。%s" % by_hand)
    else:
        out = swap_command(raw, cmd, old_cmd)
    show_diff(raw, out)
    print()

    if MODE != "apply":
        print("（這是預覽。確認沒問題後加 --apply 才會真的改。）")
        return 0

    bak = backup(raw)
    # 這個檔是安裝時新建的、而且拿掉 statusLine 之後什麼都不剩 → 把檔拿掉，
    # 回到「沒有這個檔」。之後被加了別的設定就只拿掉 statusLine，檔留著。
    # 「什麼都不剩」看內容不看 byte：存檔時少了結尾換行也算。
    if created and json.loads(out) == {}:
        os.remove(SETTINGS_REAL)
        print("✓ %s 是安裝時新建的，已經拿掉。" % SETTINGS)
    else:
        write_atomically(SETTINGS_REAL, out)
    for p in (WRAPPER_DST, ORIGINAL, CREATED):
        if os.path.exists(p):
            os.remove(p)

    print("✓ 備份：%s" % bak)
    print("✓ 已還原，wrapper 已移除。快取目錄沒有動，要清自己刪。")
    return 0


sys.exit(install() if ACTION == "install" else uninstall())
PY
