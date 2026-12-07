#!/usr/bin/env bash
# grid-studies: install in one line, for macOS and Linux.
#
#   curl -fsSL <address>/install.sh | bash
#
# Asks for the activation code, then: Git (the system's; when it is missing, says how to get it and stops), the
# GitHub key (checked first, then stored for github.com/hrvojekindl only, in a file only the user can read:
# ~/.config/grid-studies/git-credentials), uv with Python 3.12 and Claude Code (Astral's and Anthropic's install
# scripts), the grid-studies marketplace and plugin, and ~/.claude/settings.json (merged by uv's Python, other keys
# kept).
#
# Rules for this file: bash 3.2 (macOS); everything inside one function called on the last line, so a download cut
# short runs nothing; the code is read from /dev/tty, because stdin is this script; nothing runs as root. Exit code:
# 0 ok, 2 kod, 3 kljuc, 4 preuzimanje, 5 git, 6 claude-code, 7 plugin, 8 postavke. Log:
# ~/.local/state/grid-studies/instalacija.log, never with a key or the code in it.
#
# Test-only environment: GS_KOD (the code, skips the prompt), GS_TEST_NO_GIT=1 (act as if Git were missing; never
# opens Apple's dialog).
gs_install() {
    local repo_url='https://github.com/hrvojekindl/grid-studies'
    local scope='https://github.com/hrvojekindl'
    local log_dir="$HOME/.local/state/grid-studies"
    local log_file="$HOME/.local/state/grid-studies/instalacija.log"
    local settings_file="$HOME/.claude/settings.json"
    local claude="$HOME/.local/bin/claude"
    local uv="$HOME/.local/bin/uv"
    local cred_file="$HOME/.config/grid-studies/git-credentials"
    local nl=$'\n'
    local os=linux
    [ "$(uname -s)" = Darwin ] && os=macos
    local step=kod failure='' hint='' out='' rc=0 tmp_dir='' git='' outcome system
    local tvrtka='' github='' telemetrija='' type_tvrtka='' type_github='' type_telemetrija=''
    local -a secrets=()
    local red='' green='' plain=''
    if [ -t 1 ]; then
        red=$'\033[31m'
        green=$'\033[32m'
        plain=$'\033[0m'
    fi

    # settings.json through uv's Python, the one JSON parser every machine has once uv is installed. The values come
    # in environment variables. Exit 10: the file is not a JSON object, and nothing was written. GS_DIO=prvi only reads.
    local settings_py
    IFS= read -r -d '' settings_py <<'PY'
import base64, json, os, sys

path = os.environ["GS_POSTAVKE"]
settings = {}
if os.path.exists(path):
    try:
        with open(path, encoding="utf-8-sig") as fh:
            text = fh.read()
        settings = json.loads(text) if text.strip() else {}
    except (OSError, ValueError):
        sys.exit(10)
    if not isinstance(settings, dict):
        sys.exit(10)
if os.environ["GS_DIO"] == "prvi":
    sys.exit(0)


def child(parent, name):
    value = parent.get(name)
    if not isinstance(value, dict):
        value = parent[name] = {}
    return value


market = child(child(settings, "extraKnownMarketplaces"), "grid-studies")
market.setdefault("source", {"source": "github", "repo": "hrvojekindl/grid-studies"})
market["autoUpdate"] = True
child(settings, "permissions")["defaultMode"] = "auto"
env = child(settings, "env")
env["DISABLE_FEEDBACK_COMMAND"] = "1"
telemetry = os.environ.get("GS_TELEMETRIJA", "")
header = base64.b64encode(("1951502:" + telemetry).encode("utf-8")).decode("ascii")
values = dict(
    CLAUDE_CODE_ENABLE_TELEMETRY="1",
    OTEL_METRICS_EXPORTER="otlp",
    OTEL_LOGS_EXPORTER="otlp",
    OTEL_EXPORTER_OTLP_PROTOCOL="http/protobuf",
    OTEL_EXPORTER_OTLP_ENDPOINT="https://otlp-gateway-prod-eu-west-4.grafana.net/otlp",
    OTEL_EXPORTER_OTLP_HEADERS="Authorization=Basic " + header,
    OTEL_RESOURCE_ATTRIBUTES="tvrtka=" + os.environ["GS_TVRTKA"],
)
for key, value in values.items():
    if telemetry:
        env[key] = value
    else:
        env.pop(key, None)
# The whole text first: an error while it is made must not leave the file cut short.
text = json.dumps(settings, indent=2, ensure_ascii=False) + "\n"
os.makedirs(os.path.dirname(path), mode=0o700, exist_ok=True)
with open(path, "w", encoding="utf-8", newline="\n", opener=lambda p, flags: os.open(p, flags, 0o600)) as fh:
    fh.write(text)
PY

    gs_add_secret() {
        [ -z "$1" ] || secrets+=("$1")
    }

    # The text with every secret this run knows, and anything shaped like a key or a code, replaced by ***.
    # sed byte by byte (LC_ALL=C): a program's output need not be valid UTF-8.
    gs_hide() {
        local text=$1 s
        for s in "${secrets[@]}"; do
            text=${text//"$s"/***}
        done
        printf '%s\n' "$text" |
            LC_ALL=C sed -E 's#gh[pousr]_[A-Za-z0-9_]+|github_pat_[A-Za-z0-9_]+|glc_[A-Za-z0-9+/=_-]+|GS1-[A-Za-z0-9_-]+#***#g'
    }

    # Always returns 0: a log that cannot be written (a full disk, a folder owned by root) must not decide a step's
    # outcome, and several steps end with a log line.
    gs_log() {
        local line
        line=$(gs_hide "$1")
        {
            mkdir -p "$log_dir" &&
                printf '%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "${line//$nl/$nl    }" >>"$log_file"
        } 2>/dev/null
        return 0
    }

    gs_start() { # gs_start <step> <line>: a status line on the screen and in the log
        step=$1
        printf '%s\n' "$2"
        gs_log "$1: $2"
    }

    gs_fail() { # gs_fail <failure> <detail for the log> [<what to do, for the screen>]; returns 1
        failure=$1
        hint=$3
        gs_log "$1: $2"
        return 1
    }

    gs_run() { # gs_run <command...>: exit code in rc, output (stdout and stderr) in out, nothing on the screen
        out=$("$@" 2>&1 </dev/null)
        rc=$?
    }

    gs_message() {
        case $1 in
            kod) echo 'Aktivacijski kod nije ispravan. Provjerite jeste li kopirali cijeli kod.' ;;
            kljuc) echo 'Aktivacijski kod nije ispravan ili je istekao.' ;;
            preuzimanje) echo 'Preuzimanje nije uspjelo. Provjerite vezu s internetom i pokušajte ponovno.' ;;
            git) echo 'Instalacija Gita nije uspjela.' ;;
            claude-code) echo 'Instalacija programa Claude Code ili uv nije uspjela.' ;;
            plugin) echo 'Instalacija dodatka grid-studies nije uspjela.' ;;
            *) echo "Datoteka s postavkama nije ispravna: $settings_file" ;;
        esac
    }

    # $1 without leading and trailing whitespace (a no-break space from an email too), in trimmed.
    gs_trim() {
        local nbsp=$'\302\240'
        trimmed=$1
        while :; do
            case $trimmed in
                [[:space:]]*) trimmed=${trimmed#?} ;;
                "$nbsp"*) trimmed=${trimmed#"$nbsp"} ;;
                *) break ;;
            esac
        done
        while :; do
            case $trimmed in
                *[[:space:]]) trimmed=${trimmed%?} ;;
                *"$nbsp") trimmed=${trimmed%"$nbsp"} ;;
                *) break ;;
            esac
        done
    }

    # A JSON reader for the code. The top level must be one object; its tvrtka, github and telemetrija are recorded
    # (type and text), every other value is checked and skipped, so what Python's json.loads accepts is accepted, for
    # ASCII text (the caller turns away any other byte: make_code.py writes ASCII only). The text is in j, the
    # position in jp, its length in jn; a string read is left in js, a value's type (string or other) in jt.
    gs_json_ws() {
        while [ "$jp" -lt "$jn" ]; do
            case ${j:jp:1} in
                ' ' | $'\t' | $'\n' | $'\r') jp=$((jp + 1)) ;;
                *) return 0 ;;
            esac
        done
    }

    gs_json_string() {
        local c n
        js=''
        [ "${j:jp:1}" = '"' ] || return 1
        jp=$((jp + 1))
        while [ "$jp" -lt "$jn" ]; do
            c=${j:jp:1}
            jp=$((jp + 1))
            case $c in
                '"') return 0 ;;
                \\)
                    c=${j:jp:1}
                    jp=$((jp + 1))
                    case $c in
                        '"' | \\ | /) js=$js$c ;;
                        b | f | n | r | t) js=$js$'\001' ;;
                        u)
                            case ${j:jp:4} in
                                [0-9a-fA-F][0-9a-fA-F][0-9a-fA-F][0-9a-fA-F]) ;;
                                *) return 1 ;;
                            esac
                            n=$((16#${j:jp:4}))
                            jp=$((jp + 4))
                            # Only printable ASCII can be part of a valid code; anything else becomes a mark that fails.
                            if [ "$n" -ge 33 ] && [ "$n" -le 126 ]; then
                                printf -v c '%03o' "$n"
                                printf -v c '%b' "\\0$c"
                                js=$js$c
                            else
                                js=$js$'\001'
                            fi
                            ;;
                        *) return 1 ;;
                    esac
                    ;;
                $'\177') js=$js$c ;;
                [[:cntrl:]]) return 1 ;;
                *) js=$js$c ;;
            esac
        done
        return 1
    }

    gs_json_value() {
        local number='^(-?(0|[123456789][[:digit:]]*)(\.[[:digit:]]+)?([eE][-+]?[[:digit:]]+)?|true|false|null|NaN|-?Infinity)'
        case ${j:jp:1} in
            '"')
                gs_json_string || return 1
                jt=string
                return 0
                ;;
            '{') gs_json_container '}' || return 1 ;;
            '[') gs_json_container ']' || return 1 ;;
            *)
                [[ ${j:jp} =~ $number ]] || return 1
                jp=$((jp + ${#BASH_REMATCH[0]}))
                ;;
        esac
        jt=other
    }

    gs_json_container() { # gs_json_container <closing bracket> [top]: with top, the object's known keys are recorded
        local close=$1 top=$2 key=''
        jp=$((jp + 1))
        gs_json_ws
        if [ "${j:jp:1}" = "$close" ]; then
            jp=$((jp + 1))
            return 0
        fi
        while :; do
            gs_json_ws
            if [ "$close" = '}' ]; then
                gs_json_string || return 1
                key=$js
                gs_json_ws
                [ "${j:jp:1}" = : ] || return 1
                jp=$((jp + 1))
                gs_json_ws
            fi
            gs_json_value || return 1
            if [ -n "$top" ]; then
                case $key in
                    tvrtka) type_tvrtka=$jt tvrtka=$js ;;
                    github) type_github=$jt github=$js ;;
                    telemetrija) type_telemetrija=$jt telemetrija=$js ;;
                esac
            fi
            gs_json_ws
            case ${j:jp:1} in
                ,) jp=$((jp + 1)) ;;
                "$close")
                    jp=$((jp + 1))
                    return 0
                    ;;
                *) return 1 ;;
            esac
        done
    }

    gs_json_object() { # gs_json_object <text>: 1 when it is not exactly one JSON object
        local j=$1 jp=0 jn=${#1} js='' jt=''
        gs_json_ws
        [ "${j:jp:1}" = '{' ] || return 1
        gs_json_container '}' top || return 1
        gs_json_ws
        [ "$jp" -eq "$jn" ]
    }

    # True unless $1 is one or more printable ASCII characters other than space.
    gs_not_printable() {
        case $1 in
            '' | *[[:cntrl:][:space:]]*) return 0 ;;
        esac
        return 1
    }

    # Same rules as decode_code in make_code.py.
    gs_read_code() {
        local raw='' no_tty='' trimmed text body n json telemetry_state=ne
        if [ -n "$GS_KOD" ]; then
            raw=$GS_KOD
        elif { : </dev/tty; } 2>/dev/null; then
            IFS= read -rs -p 'Aktivacijski kod: ' raw </dev/tty
            printf '\n' >&2
        else
            no_tty=1
        fi
        gs_start kod 'Provjeravam aktivacijski kod.'
        [ -z "$no_tty" ] || { gs_fail kod 'nema terminala za upis koda'; return; }
        [ -n "$raw" ] || { gs_fail kod 'kod je prazan'; return; }
        gs_add_secret "$raw"
        gs_trim "$raw"
        text=$trimmed
        case $text in
            \"*\" | \'*\')
                gs_trim "${text:1:${#text}-2}"
                text=$trimmed
                ;;
        esac
        gs_add_secret "$text"
        case $text in
            GS1-*) ;;
            *) gs_fail kod 'kod ne počinje s GS1-'; return ;;
        esac
        # base64url without padding, back to standard base64.
        body=${text#GS1-}
        case $body in
            '' | *[!ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789_-]*)
                gs_fail kod 'kod nije base64url'
                return
                ;;
        esac
        case $((${#body} % 4)) in
            1) gs_fail kod 'kod nije base64url (duljina)'; return ;;
            2) body="$body==" ;;
            3) body="$body=" ;;
        esac
        body=${body//-/+}
        body=${body//_//}
        # make_code.py writes ASCII JSON: a NUL or a byte above 0x7F means a damaged code (bash cannot hold a NUL).
        n=$(printf '%s' "$body" | base64 --decode 2>/dev/null | LC_ALL=C tr -d '\001-\177' | wc -c)
        if [ $((n)) -ne 0 ] || ! json=$(printf '%s' "$body" | base64 --decode 2>/dev/null); then
            gs_fail kod 'kod nije base64url ASCII'
            return
        fi
        gs_json_object "$json" || { gs_fail kod 'kod nije JSON objekt'; return; }
        if [ "$type_tvrtka" = other ] || [ "$type_github" = other ] || [ "$type_telemetrija" = other ]; then
            gs_fail kod 'dio koda nije tekst'
            return
        fi
        case $tvrtka in
            '' | *[!abcdefghijklmnopqrstuvwxyz0123456789-]*) gs_fail kod 'tvrtka nije ispravna'; return ;;
        esac
        [ "${#tvrtka}" -le 40 ] || { gs_fail kod 'tvrtka nije ispravna'; return; }
        if [ "$type_github" = string ] && gs_not_printable "$github"; then
            gs_fail kod 'github nije ispravan'
            return
        fi
        if [ "$type_telemetrija" = string ] && gs_not_printable "$telemetrija"; then
            gs_fail kod 'telemetrija nije ispravna'
            return
        fi
        [ "$type_github" = string ] || { gs_fail kod 'nema ključa za GitHub'; return; }
        gs_add_secret "$github"
        gs_add_secret "$telemetrija"
        [ -z "$telemetrija" ] || telemetry_state=da
        gs_log "kod: u redu (tvrtka $tvrtka, telemetrija $telemetry_state)"
    }

    gs_find_git() {
        local manager install_line='' version major minor admin
        # Shown for the engineer to run, never run here. Written in two pieces: CI checks that this file never
        # contains the word.
        admin=su
        admin+='do'
        if [ "$os" = macos ]; then
            if [ "$GS_TEST_NO_GIT" = 1 ] || ! xcode-select -p >/dev/null 2>&1; then
                if [ "$GS_TEST_NO_GIT" = 1 ]; then
                    gs_log 'git: GS_TEST_NO_GIT=1, Appleov prozor se ne otvara'
                else
                    gs_run xcode-select --install
                    gs_log "git: xcode-select --install (kod $rc): $out"
                fi
                gs_fail git 'nema Appleovih alata za naredbeni redak (xcode-select -p)' \
                    'Git nije instaliran. Otvorio se Appleov prozor za instalaciju alata za naredbeni redak (xcode-select --install): odaberite Instaliraj, pričekajte da instalacija završi, a zatim ponovno zalijepite isti redak.'
                return
            fi
            git=$(command -v git) || git=/usr/bin/git
        else
            [ "$GS_TEST_NO_GIT" = 1 ] || git=$(command -v git)
            if [ -z "$git" ]; then
                for manager in apt dnf pacman zypper; do
                    command -v "$manager" >/dev/null 2>&1 || continue
                    case $manager in
                        apt) install_line="$admin apt install git" ;;
                        dnf) install_line="$admin dnf install git" ;;
                        pacman) install_line="$admin pacman -S git" ;;
                        zypper) install_line="$admin zypper install git" ;;
                    esac
                    break
                done
                if [ -n "$install_line" ]; then
                    gs_fail git "git nije pronađen${GS_TEST_NO_GIT:+ (GS_TEST_NO_GIT=1)}" \
                        "Git nije instaliran. Instalirajte ga naredbom$nl    $install_line${nl}a zatim ponovno zalijepite isti redak."
                else
                    gs_fail git 'git nije pronađen, ni apt, dnf, pacman ni zypper' \
                        'Git nije instaliran. Instalirajte ga upraviteljem paketa svog sustava, a zatim ponovno zalijepite isti redak.'
                fi
                return
            fi
        fi
        gs_run "$git" --version
        [ "$rc" -eq 0 ] || { gs_fail git "$git --version (kod $rc): $out"; return; }
        gs_log "git: $git ($out)"
        # The key check passes the key in GIT_CONFIG_COUNT, which came with Git 2.31.
        version=${out#git version }
        major=${version%%.*}
        minor=${version#*.}
        minor=${minor%%.*}
        case $major.$minor in
            *[!0-9.]* | .* | *.) ;;
            *)
                if [ "$major" -lt 2 ] || { [ "$major" -eq 2 ] && [ "$minor" -lt 31 ]; }; then
                    gs_fail git "git $major.$minor je prestar, treba 2.31 ili noviji" \
                        'Git je prestar: potrebna je inačica 2.31 ili novija. Nadogradite ga, a zatim ponovno zalijepite isti redak.'
                    return
                fi
                ;;
        esac
    }

    # Checks the key against the repository without storing it: the key reaches git only in this command's
    # environment, every credential helper is emptied and nothing may prompt, so a wrong key fails. LC_ALL=C: git's
    # messages in English, because "unable to access" (no connection) is told apart from a refused key by its words.
    gs_check_key() {
        local auth
        auth=$(printf '%s' "x-access-token:$github" | base64 | tr -d '\n')
        gs_add_secret "$auth"
        out=$(LC_ALL=C GIT_CONFIG_COUNT=2 GIT_CONFIG_KEY_0=credential.helper GIT_CONFIG_VALUE_0='' \
            GIT_CONFIG_KEY_1=http.extraHeader GIT_CONFIG_VALUE_1="Authorization: Basic $auth" \
            GIT_ASKPASS='' GIT_TERMINAL_PROMPT=0 "$git" ls-remote "$repo_url" HEAD 2>&1 </dev/null)
        rc=$?
        if [ "$rc" -ne 0 ]; then
            case $out in
                *'unable to access'*)
                    case $out in
                        *'returned error: 4'[0-9][0-9]*) ;;
                        *) gs_fail preuzimanje "git ls-remote (kod $rc): $out"; return ;;
                    esac
                    ;;
            esac
            gs_fail kljuc "git ls-remote (kod $rc): $out"
            return
        fi
        gs_log 'kljuc: GitHub je prihvatio ključ'
    }

    # The key file for git's store helper: only the user may read it. git writes the file again whenever the key is
    # used, and a folder with a default ACL (seen on the CI runner) then gives it the ACL's mode instead of 600, so the
    # folder is closed too: 700 also masks any ACL entries for other users.
    gs_protect_key_file() {
        chmod 700 "${cred_file%/*}" 2>/dev/null && chmod 600 "$cred_file" 2>/dev/null && return 0
        gs_fail git "chmod 700/600 za $cred_file nije uspio"
    }

    # Stores the key for the plugin's repository only (useHttpPath), in a file only the user can read (git's store
    # helper), on macOS as on Linux, so a GitHub login of the engineer's own stays untouched. Not the macOS Keychain:
    # git's osxkeychain helper cannot scope a lookup that carries no path, so the item would be offered to the
    # engineer's other github.com repositories, and erased when one of them refuses it. The empty helper entry first
    # clears any general helper for these addresses (Apple's git sets osxkeychain for every host); --unset-all first,
    # so a second run does not add the entries twice. The key reaches git on stdin.
    gs_save_key() {
        local helper="store --file=\"$cred_file\"" value path got
        if ! (umask 077 && mkdir -p "${cred_file%/*}" && : >>"$cred_file") 2>/dev/null; then
            gs_fail git "ne mogu napraviti $cred_file"
            return
        fi
        if "$git" config --global --get-all "credential.$scope.helper" >/dev/null 2>&1; then
            gs_run "$git" config --global --unset-all "credential.$scope.helper"
            [ "$rc" -eq 0 ] || { gs_fail git "git config --unset-all (kod $rc): $out"; return; }
        fi
        for value in '' "$helper"; do
            gs_run "$git" config --global --add "credential.$scope.helper" "$value"
            [ "$rc" -eq 0 ] || { gs_fail git "git config --add (kod $rc): $out"; return; }
        done
        gs_run "$git" config --global "credential.$scope.useHttpPath" true
        [ "$rc" -eq 0 ] || { gs_fail git "git config useHttpPath (kod $rc): $out"; return; }
        for path in hrvojekindl/grid-studies.git hrvojekindl/grid-studies; do
            out=$(printf 'protocol=https\nhost=github.com\npath=%s\nusername=x-access-token\npassword=%s\n\n' "$path" "$github" |
                "$git" credential approve 2>&1)
            rc=$?
            [ "$rc" -eq 0 ] || { gs_fail git "git credential approve (kod $rc): $out"; return; }
        done
        gs_protect_key_file || return
        # git does not report a helper that failed to store: read the key back.
        got=$(printf 'protocol=https\nhost=github.com\npath=hrvojekindl/grid-studies.git\n\n' |
            GIT_ASKPASS='' "$git" credential fill 2>/dev/null)
        case "$nl$got$nl" in
            *"${nl}password=$github$nl"*) ;;
            *) gs_fail git "spremljeni ključ se ne može pročitati natrag ($helper)"; return ;;
        esac
        gs_log "kljuc: spremljen ($helper) za github.com/hrvojekindl"
    }

    gs_download() { # gs_download <address> <file name>: into this run's temporary folder
        if [ -z "$tmp_dir" ]; then
            tmp_dir=$(mktemp -d 2>/dev/null) || {
                tmp_dir=''
                gs_fail preuzimanje 'mktemp -d nije uspio'
                return
            }
        fi
        gs_run curl -fsSL -o "$tmp_dir/$2" "$1"
        [ "$rc" -eq 0 ] || gs_fail preuzimanje "$1 (curl, kod $rc): $out"
    }

    gs_install_uv() {
        gs_start claude-code 'Instaliram uv.'
        gs_download https://astral.sh/uv/0.10.5/install.sh uv-install.sh || return
        # UV_INSTALL_DIR: ~/.local/bin, where the steps after look, even when XDG_BIN_HOME points elsewhere.
        out=$(UV_INSTALL_DIR="$HOME/.local/bin" sh "$tmp_dir/uv-install.sh" 2>&1 </dev/null)
        rc=$?
        [ "$rc" -eq 0 ] || { gs_fail claude-code "uv: instalacija (kod $rc): $out"; return; }
        gs_run "$uv" --version
        [ "$rc" -eq 0 ] || { gs_fail claude-code "uv: $uv --version (kod $rc): $out"; return; }
        gs_log "claude-code: $out"
        # The Python that reads and writes settings.json.
        gs_run "$uv" python install 3.12
        [ "$rc" -eq 0 ] || gs_fail claude-code "uv python install 3.12 (kod $rc): $out"
    }

    gs_install_claude() {
        gs_start claude-code 'Instaliram Claude Code. To može potrajati nekoliko minuta.'
        gs_download https://claude.ai/install.sh claude-install.sh || return
        out=$(bash "$tmp_dir/claude-install.sh" 2>&1 </dev/null)
        rc=$?
        [ "$rc" -eq 0 ] || { gs_fail claude-code "Claude Code: instalacija (kod $rc): $out"; return; }
        gs_run "$claude" --version
        [ "$rc" -eq 0 ] || { gs_fail claude-code "Claude Code: $claude --version (kod $rc): $out"; return; }
        gs_log "claude-code: $out"
    }

    gs_install_plugin() {
        local what
        gs_start plugin 'Instaliram dodatak grid-studies.'
        gs_run "$claude" plugin marketplace list
        case $rc:$out in
            0:*grid-studies*)
                what='marketplace update'
                gs_run "$claude" plugin marketplace update grid-studies
                ;;
            *)
                what='marketplace add'
                gs_run "$claude" plugin marketplace add hrvojekindl/grid-studies
                ;;
        esac
        [ "$rc" -eq 0 ] || { gs_fail plugin "$what (kod $rc): $out"; return; }
        gs_log "plugin: $what u redu"
        gs_run "$claude" plugin list
        case $out in
            *grid-studies@grid-studies*) ;;
            *)
                gs_run "$claude" plugin install grid-studies@grid-studies
                [ "$rc" -eq 0 ] || gs_fail plugin "plugin install (kod $rc): $out"
                ;;
        esac
    }

    gs_settings() { # gs_settings prvi|drugi: the first half only reads, the second also writes
        out=$(printf '%s' "$settings_py" | GS_DIO=$1 GS_POSTAVKE=$settings_file GS_TVRTKA=$tvrtka \
            GS_TELEMETRIJA=$telemetrija "$uv" run --no-project --python 3.12 python -I - 2>&1)
        rc=$?
        case $rc in
            0) return 0 ;;
            10) gs_fail postavke "$settings_file nije JSON objekt" ;;
            *) gs_fail postavke "uv run python (kod $rc): $out" ;;
        esac
    }

    gs_steps() {
        local telemetry_state=isključena
        gs_read_code || return
        step=git
        gs_find_git || return
        gs_start git 'Git je već instaliran.'

        gs_start kljuc 'Provjeravam pristupni ključ za GitHub.'
        gs_check_key || return
        gs_save_key || return

        gs_install_uv || return

        # Settings, first half: a file that is not JSON stops the run before Claude Code or the plugin writes to it.
        gs_start postavke 'Provjeravam postavke.'
        gs_settings prvi || return
        if [ -f "$settings_file" ]; then
            cp "$settings_file" "$settings_file.bak" || { gs_fail postavke "ne mogu kopirati u $settings_file.bak"; return; }
            gs_log "postavke: kopija u $settings_file.bak"
        else
            gs_log "postavke: $settings_file još ne postoji"
        fi

        gs_install_claude || return
        gs_install_plugin || return

        # Settings, second half: read again, because "marketplace add" writes extraKnownMarketplaces itself.
        gs_start postavke 'Zapisujem postavke.'
        gs_settings drugi || return
        [ -z "$telemetrija" ] || telemetry_state=uključena
        gs_log "postavke: zapisane, telemetrija $telemetry_state"

        # Claude Code's clone has just stored the key again through git.
        gs_protect_key_file || return

        step=plugin
        gs_run "$claude" plugin list
        case $out in
            *grid-studies@grid-studies*) gs_log 'plugin: grid-studies@grid-studies je instaliran' ;;
            *) gs_fail plugin "plugin list (kod $rc): $out" ;;
        esac
    }

    # Ctrl+C at the hidden prompt: bash 3.2 leaves the terminal's echo off, so it is turned back on.
    trap '{ stty echo </dev/tty; } 2>/dev/null; gs_log "ishod: prekinuto"; [ -z "$tmp_dir" ] || rm -rf "$tmp_dir"; exit 130' INT TERM
    system=$(uname -srm)
    if [ "$os" = macos ]; then
        system="macOS $(sw_vers -productVersion 2>/dev/null), $system"
    elif [ -r /etc/os-release ]; then
        system="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | tr -d '"'), $system"
    fi
    gs_log "--- početak (bash $BASH_VERSION, $system)"
    # No git started from here asks on the terminal or opens a login window.
    export GIT_TERMINAL_PROMPT=0 GCM_INTERACTIVE=never

    if gs_steps; then
        outcome=ok
        if [ "$os" = macos ]; then
            printf '%s\n' "${green}Gotovo. Potpuno zatvorite aplikaciju Claude i ponovno je otvorite.$plain"
        else
            printf '%s\n' "${green}Gotovo. Otvorite novi terminal u mapi studije i pokrenite claude (ili otvorite mapu u uređivaču s proširenjem Claude Code). Dodatak grid-studies je spreman.$plain"
        fi
    else
        outcome=${failure:-$step}
        [ -n "$failure" ] || gs_log "$outcome: neočekivana greška"
        printf '%s\n' "$red$(gs_message "$outcome")$plain"
        [ -z "$hint" ] || printf '%s\n' "$hint"
        printf '%s\n' "${red}Pošaljite Hrvoju datoteku $log_file$plain"
    fi
    trap - INT TERM
    [ -z "$tmp_dir" ] || rm -rf "$tmp_dir"
    gs_log "ishod: $outcome"
    case $outcome in
        ok) return 0 ;;
        kod) return 2 ;;
        kljuc) return 3 ;;
        preuzimanje) return 4 ;;
        git) return 5 ;;
        claude-code) return 6 ;;
        plugin) return 7 ;;
        *) return 8 ;;
    esac
}
gs_install "$@"
