#!/bin/sh
# shellcheck shell=dash
# Безопасное переключение с HomeProxy / re:homeproxy (sing-box / sing-box-extended / hiddify-core) на Tachyon 2.0 для OpenWrt 25+
# Репозиторий: https://github.com/kirill7006/rehomeproxy-to-tachyon

set -u

SCRIPT_VERSION="1.1.0"
TACHYON_REPO="Dushnilin/tachyon"
CORE_REPO="Dushnilin/tachyon-core"

LOG_FILE="${HP_TACHYON_LOG:-/tmp/hp-tachyon.log}"
STAGE_DIR="/tmp/hp-tachyon-stage"
BACKUP_DIR="/root/homeproxy-backup"
STATE_FILE="$BACKUP_DIR/state.env"

GH_MIRRORS="https://gh-proxy.org/ https://gh-proxy.com/ https://ghfast.top/ https://ghproxy.net/ https://gh.nxnow.top/"

# Параметры запуска по умолчанию
MODE="migrate"
ASSUME_YES=0
DRY_RUN=0
BG_MODE=0
CHANNEL="auto"
EDITION="full"
EDITION_EXPLICIT=0
TAG_REQUESTED=""
CORE_TAG_REQUESTED=""
ARCH_OVERRIDE=""
CUSTOM_MIRROR=""
PROXY_OVERRIDE=""
MIN_FREE_FULL_MB=28
MIN_FREE_LIGHT_MB=16
MIN_TMP_FREE_MB=35

# Рабочее состояние
ARCH=""
BOARD_MODEL=""
BOARD_NAME=""
IS_NETIS_NX62=0
OPENWRT_RELEASE=""
OVERLAY_MOUNT=""
OVERLAY_FREE_MB=0
TMP_FREE_MB=0
MEM_AVAIL_MB=0
HAS_CURL=0
HAS_SHA256=0

HP_LABEL="HomeProxy"
HP_PKG=""
CORE_PKG=""
HP_MIXED_PORT="5330"
HP_TUN_NAME="singtun0"
HP_TABLE_MARK="100"
HP_TPROXY_MARK="101"
HP_TUN_MARK="102"
HP_PROXY_ALIVE=0
HAS_ADGUARD=0
FLOW_OFFLOAD=0
FLOW_OFFLOAD_HW=0

TACHYON_TAG=""
TACHYON_VER=""
CORE_TAG=""
APP_ASSET=""
APP_URL=""
APP_SUMS_URL=""
CORE_ASSET=""
CORE_URL=""
CORE_SUMS_URL=""
ACTUAL_CORE_EDITION="full"

WORKING_MIRROR=""
USE_PROXY_URL=""

ORIG_SAVED_ARGS="$*"

# Цвета вывода (только для TTY)
if [ -t 1 ] && [ -z "${NO_COLOR:-}" ]; then
    C_RED='\033[0;31m'
    C_GREEN='\033[0;32m'
    C_YELLOW='\033[1;33m'
    C_CYAN='\033[0;36m'
    C_BOLD='\033[1m'
    C_RESET='\033[0m'
else
    C_RED=''
    C_GREEN=''
    C_YELLOW=''
    C_CYAN=''
    C_BOLD=''
    C_RESET=''
fi

_ts() {
    date '+%H:%M:%S' 2>/dev/null || printf '00:00:00'
}

_log_raw() {
    printf '%s\n' "$1" >>"$LOG_FILE" 2>/dev/null || true
}

info() {
    _log_raw "[$(_ts)] INFO: $1"
    printf "${C_CYAN}[i]${C_RESET} %s\n" "$1"
}

ok() {
    _log_raw "[$(_ts)] OK: $1"
    printf "${C_GREEN}[OK]${C_RESET} %s\n" "$1"
}

warn() {
    _log_raw "[$(_ts)] WARN: $1"
    printf "${C_YELLOW}[!]${C_RESET} %s\n" "$1" >&2
}

err() {
    _log_raw "[$(_ts)] ERROR: $1"
    printf "${C_RED}[ОШИБКА]${C_RESET} %s\n" "$1" >&2
}

step_banner() {
    _log_raw "[$(_ts)] STEP: $1"
    printf "\n${C_BOLD}=== %s ===${C_RESET}\n" "$1"
}

cmd_exists() {
    command -v "$1" >/dev/null 2>&1
}

init_log() {
    if [ ! -f "$LOG_FILE" ]; then
        : >"$LOG_FILE" 2>/dev/null || true
    fi
    _log_raw "===== hp-tachyon v${SCRIPT_VERSION} start ($(date 2>/dev/null || true)) mode=${MODE} ====="
}

usage() {
    cat <<'EOF'
hp-tachyon — безопасный установщик и переключатель HomeProxy / re:homeproxy <-> Tachyon 2.0 (OpenWrt 25+)

Использование:
  sh hp-tachyon.sh [параметры]

Основные режимы:
  (без флагов)         Показать диагностику, план 4 этапов и спросить подтверждение
  -n, --dry-run        Только симуляция (Dry-Run): проверить роутер, место, сервисы и релизы
                       без остановки HomeProxy / re:homeproxy и без изменений на диске
  -y, --yes            Выполнить переключение без интерактивного подтверждения
      --bg             Запустить переключение в фоне (nohup/HUP-safe), чтобы обрыв SSH не прервал
                       процесс; лог пишется в /tmp/hp-tachyon.log
      --status         Показать текущее состояние HomeProxy / re:homeproxy, Tachyon, Flash, RAM и сети
      --rollback       Вернуть HomeProxy / re:homeproxy: остановить Tachyon и запустить старый стек
      --use-tachyon    Переключиться обратно на уже установленный Tachyon 2.0

Параметры версии и загрузки:
      --channel <ch>   Канал Tachyon: auto (по умолчанию — стабильный v2.x, либо актуальный beta v2.x),
                       stable (строго без beta/rc) или beta
      --prerelease     То же, что --channel beta
      --tag <tag>      Установить конкретный тег Tachyon (например, v2.0.1 или v2.0.2-beta.8)
      --core-tag <tag> Указать конкретный тег tachyon-core (по умолчанию последний)
      --light          Установить облегчённую сборку _light (экономит ~15 МБ Flash)
      --full           Установить полную сборку (по умолчанию)
      --mirror <url>   Использовать своё зеркало GitHub (например, https://gh-proxy.org/)
      --proxy <url>    Использовать HTTP/SOCKS-прокси (например, http://127.0.0.1:5330)
      --arch <arch>    Принудительно указать архитектуру (aarch64, x86_64, armv7 и др.)
  -h, --help           Показать эту справку
EOF
}

parse_args() {
    while [ $# -gt 0 ]; do
        case "$1" in
            -h|--help)
                usage
                exit 0
                ;;
            -n|--dry-run)
                DRY_RUN=1
                MODE="dry-run"
                ;;
            -y|--yes)
                ASSUME_YES=1
                ;;
            --bg)
                BG_MODE=1
                ;;
            --status)
                MODE="status"
                ;;
            --rollback)
                MODE="rollback"
                ;;
            --use-tachyon|--switch-tachyon)
                MODE="use-tachyon"
                ;;
            --channel)
                shift
                [ $# -gt 0 ] || { err "Флаг --channel требует значение: auto, stable или beta"; exit 1; }
                case "$1" in
                    auto|stable|beta) CHANNEL="$1" ;;
                    *) err "Неизвестный канал '$1'. Допустимо: auto, stable, beta"; exit 1 ;;
                esac
                ;;
            --prerelease|--beta)
                CHANNEL="beta"
                ;;
            --tag)
                shift
                [ $# -gt 0 ] || { err "Флаг --tag требует значение"; exit 1; }
                case "$1" in
                    v*) TAG_REQUESTED="$1" ;;
                    *) TAG_REQUESTED="v$1" ;;
                esac
                ;;
            --core-tag)
                shift
                [ $# -gt 0 ] || { err "Флаг --core-tag требует значение"; exit 1; }
                case "$1" in
                    v*) CORE_TAG_REQUESTED="$1" ;;
                    *) CORE_TAG_REQUESTED="v$1" ;;
                esac
                ;;
            --light)
                EDITION="light"
                EDITION_EXPLICIT=1
                ;;
            --full)
                EDITION="full"
                EDITION_EXPLICIT=1
                ;;
            --edition)
                shift
                [ $# -gt 0 ] || { err "Флаг --edition требует значение: full или light"; exit 1; }
                case "$1" in
                    full|light)
                        EDITION="$1"
                        EDITION_EXPLICIT=1
                        ;;
                    *) err "Неизвестная редакция '$1'. Допустимо: full, light"; exit 1 ;;
                esac
                ;;
            --mirror)
                shift
                [ $# -gt 0 ] || { err "Флаг --mirror требует URL"; exit 1; }
                CUSTOM_MIRROR="$1"
                ;;
            --proxy)
                shift
                [ $# -gt 0 ] || { err "Флаг --proxy требует URL"; exit 1; }
                PROXY_OVERRIDE="$1"
                ;;
            --arch)
                shift
                [ $# -gt 0 ] || { err "Флаг --arch требует значение"; exit 1; }
                ARCH_OVERRIDE="$1"
                ;;
            *)
                err "Неизвестный параметр: $1 (используйте --help)"
                exit 1
                ;;
        esac
        shift
    done
}

# ==============================================================================
# Детектирование платформы, памяти, архитектуры и re:homeproxy
# ==============================================================================

check_root() {
    if [ "$(id -u 2>/dev/null || echo 1)" -ne 0 ]; then
        err "Скрипт должен запускаться от имени root (по SSH на роутере)."
        exit 1
    fi
}

check_openwrt_25() {
    if [ ! -r /etc/openwrt_release ]; then
        err "Файл /etc/openwrt_release не найден. Скрипт предназначен только для OpenWrt 25+."
        return 1
    fi
    OPENWRT_RELEASE="$(sed -n "s/^DISTRIB_RELEASE=['\"]\{0,1\}\([^'\"]*\)['\"]\{0,1\}.*/\1/p" /etc/openwrt_release 2>/dev/null | head -n 1)"
    _cow_major="$(printf '%s' "$OPENWRT_RELEASE" | sed -n 's/^\([0-9][0-9]*\).*/\1/p')"
    if ! cmd_exists apk || [ ! -d /lib/apk/db ]; then
        err "Менеджер пакетов apk не найден (OpenWrt: ${OPENWRT_RELEASE:-неизвестно})."
        err "Скрипт поддерживает только OpenWrt 25+ (apk, fw4, procd)."
        return 1
    fi
    case "$OPENWRT_RELEASE" in
        SNAPSHOT*|MAIN*)
            ;;
        *)
            if [ -n "$_cow_major" ] && [ "$_cow_major" -lt 25 ]; then
                err "Обнаружен OpenWrt ${OPENWRT_RELEASE}. Поддерживается только OpenWrt 25+ (apk)."
                return 1
            fi
            ;;
    esac
    return 0
}

_arm_cpuinfo_lacks_vfp() {
    [ -r /proc/cpuinfo ] || return 1
    awk '
        BEGIN { has_features=0; has_vfp=0 }
        /^(Features|flags)[ \t]*:/ {
            has_features=1
            if ($0 ~ /(vfp|vfpv3|vfpv4|neon|asimd)/) has_vfp=1
        }
        END { exit (has_features && !has_vfp) ? 0 : 1 }
    ' /proc/cpuinfo 2>/dev/null
}

detect_arch() {
    if [ -n "$ARCH_OVERRIDE" ]; then
        case "$ARCH_OVERRIDE" in
            aarch64|x86_64|i386_pentium4|armv7|armv6|riscv64|mipsel|mips)
                ARCH="$ARCH_OVERRIDE"
                return 0
                ;;
            *)
                err "Неподдерживаемая архитектура --arch '${ARCH_OVERRIDE}'."
                return 1
                ;;
        esac
    fi
    _da_dist=""
    if [ -r /etc/openwrt_release ]; then
        _da_dist="$(sed -n "s/^DISTRIB_ARCH=['\"]\{0,1\}\([^'\"]*\)['\"]\{0,1\}.*/\1/p" /etc/openwrt_release 2>/dev/null | head -n 1)"
    fi
    _da_apk=""
    [ -r /etc/apk/arch ] && _da_apk="$(tr '\r\n' '  ' < /etc/apk/arch 2>/dev/null || true)"
    cmd_exists apk && _da_apk="${_da_apk} $(apk --print-arch 2>/dev/null || true)"
    _da_uname="$(uname -m 2>/dev/null || echo unknown)"
    _da_raw="${_da_dist} ${_da_apk} ${_da_uname}"
    case "$_da_raw" in
        *aarch64*|*arm64*) ARCH="aarch64" ;;
        *x86_64*|*amd64*) ARCH="x86_64" ;;
        *riscv64*) ARCH="riscv64" ;;
        *mips64*)
            err "64-битный MIPS (${_da_raw}) не поддерживается Tachyon 2.0."
            return 1
            ;;
        *mipsel*|*mips32el*) ARCH="mipsel" ;;
        *mips*) ARCH="mips" ;;
        *arm_cortex*|*armv7*)
            if _arm_cpuinfo_lacks_vfp; then
                ARCH="armv6"
            else
                ARCH="armv7"
            fi
            ;;
        *arm*) ARCH="armv6" ;;
        *i386_pentium4*|*i686*|*i586*|*i386*) ARCH="i386_pentium4" ;;
        *)
            err "Не удалось определить архитектуру: ${_da_raw}"
            return 1
            ;;
    esac
    return 0
}

detect_board_and_resources() {
    if [ -r /tmp/sysinfo/model ]; then
        BOARD_MODEL="$(tr -d '\r\n' < /tmp/sysinfo/model 2>/dev/null || true)"
    else
        BOARD_MODEL="$(uname -m 2>/dev/null || echo Unknown)"
    fi
    if [ -r /tmp/sysinfo/board_name ]; then
        BOARD_NAME="$(tr -d '\r\n' < /tmp/sysinfo/board_name 2>/dev/null || true)"
    else
        BOARD_NAME=""
    fi

    case "${BOARD_MODEL} ${BOARD_NAME}" in
        *[Nn][Ee][Tt][Ii][Ss]*[Nn][Xx]62*|*[Nn][Ee][Tt][Ii][Ss]*[Nn][Ss]*62*|*netcore*n60-pro*|*netcore,n60-pro*)
            IS_NETIS_NX62=1
            ;;
        *)
            IS_NETIS_NX62=0
            ;;
    esac

    # Свободное место на /overlay (или / если /overlay не отдельный mount)
    if df -k /overlay >/dev/null 2>&1; then
        _dbr_ov="$(df -Pk /overlay 2>/dev/null | awk 'NR==2 {print $6 "|" int($4/1024)}')"
        OVERLAY_MOUNT="${_dbr_ov%%|*}"
        OVERLAY_FREE_MB="${_dbr_ov##*|}"
    else
        _dbr_ov="$(df -Pk / 2>/dev/null | awk 'NR==2 {print $6 "|" int($4/1024)}')"
        OVERLAY_MOUNT="${_dbr_ov%%|*}"
        OVERLAY_FREE_MB="${_dbr_ov##*|}"
    fi

    TMP_FREE_MB="$(df -Pk /tmp 2>/dev/null | awk 'NR==2 {print int($4/1024)}')"
    [ -n "$TMP_FREE_MB" ] || TMP_FREE_MB=0

    if [ -r /proc/meminfo ]; then
        MEM_AVAIL_MB="$(awk '/MemAvailable:/ {print int($2/1024); found=1; exit} END {if (!found) print 0}' /proc/meminfo 2>/dev/null)"
        if [ "${MEM_AVAIL_MB:-0}" -eq 0 ]; then
            MEM_AVAIL_MB="$(awk '/MemFree:/ {print int($2/1024); exit}' /proc/meminfo 2>/dev/null)"
        fi
    fi

    if cmd_exists curl; then
        HAS_CURL=1
    else
        HAS_CURL=0
    fi
    if cmd_exists sha256sum; then
        HAS_SHA256=1
    else
        HAS_SHA256=0
    fi
}

_is_proc_running() {
    _ipr_name="$1"
    if cmd_exists pgrep; then
        pgrep -x "$_ipr_name" >/dev/null 2>&1 && return 0
    fi
    ps w 2>/dev/null | grep -E "(^|[ /])${_ipr_name}([ ]|$)" | grep -v grep >/dev/null 2>&1
}

_hp_core_running() {
    _is_proc_running hiddify-core || _is_proc_running sing-box || _is_proc_running sing-box-extended
}

_is_pkg_installed() {
    apk info -e "$1" >/dev/null 2>&1
}

inspect_environment() {
    HP_PKG=""
    HP_LABEL="HomeProxy"
    if _is_pkg_installed luci-app-re-homeproxy; then
        HP_PKG="luci-app-re-homeproxy"
        HP_LABEL="re:homeproxy"
    elif _is_pkg_installed luci-app-homeproxy; then
        HP_PKG="luci-app-homeproxy"
    elif _is_pkg_installed homeproxy; then
        HP_PKG="homeproxy"
    elif [ -x /etc/init.d/homeproxy ]; then
        HP_PKG="homeproxy-init"
    fi
    [ -f /usr/share/homeproxy/scripts/core_mgmt.uc ] && HP_LABEL="re:homeproxy"

    CORE_PKG=""
    if _is_pkg_installed sing-box-extended; then
        CORE_PKG="sing-box-extended"
    elif _is_pkg_installed sing-box; then
        CORE_PKG="sing-box"
    elif _is_pkg_installed sing-box-tiny; then
        CORE_PKG="sing-box-tiny"
    elif _is_pkg_installed hiddify-core; then
        CORE_PKG="hiddify-core"
    elif cmd_exists hiddify-core; then
        CORE_PKG="hiddify-core (bin)"
    elif cmd_exists sing-box-extended; then
        CORE_PKG="sing-box-extended (bin)"
    elif cmd_exists sing-box; then
        CORE_PKG="sing-box (bin)"
    fi

    _ie_mp="$(uci -q get homeproxy.infra.mixed_port 2>/dev/null || true)"
    case "$_ie_mp" in
        ''|*[!0-9]*) HP_MIXED_PORT="5330" ;;
        *) HP_MIXED_PORT="$_ie_mp" ;;
    esac

    _ie_tun="$(uci -q get homeproxy.infra.tun_name 2>/dev/null || true)"
    case "$_ie_tun" in
        ''|*[!A-Za-z0-9_.-]*) HP_TUN_NAME="singtun0" ;;
        *) HP_TUN_NAME="$_ie_tun" ;;
    esac

    _ie_tm="$(uci -q get homeproxy.infra.table_mark 2>/dev/null || true)"
    case "$_ie_tm" in ''|*[!0-9]*) HP_TABLE_MARK="100" ;; *) HP_TABLE_MARK="$_ie_tm" ;; esac

    _ie_tp="$(uci -q get homeproxy.infra.tproxy_mark 2>/dev/null || true)"
    case "$_ie_tp" in ''|*[!0-9]*) HP_TPROXY_MARK="101" ;; *) HP_TPROXY_MARK="$_ie_tp" ;; esac

    _ie_tmk="$(uci -q get homeproxy.infra.tun_mark 2>/dev/null || true)"
    case "$_ie_tmk" in ''|*[!0-9]*) HP_TUN_MARK="102" ;; *) HP_TUN_MARK="$_ie_tmk" ;; esac

    HP_PROXY_ALIVE=0
    if _hp_core_running; then
        if [ -r /proc/net/tcp ] && cmd_exists curl; then
            if curl -sI --connect-timeout 2 --max-time 4 -x "http://127.0.0.1:${HP_MIXED_PORT}" "https://github.com" >/dev/null 2>&1; then
                HP_PROXY_ALIVE=1
            fi
        fi
    fi

    HAS_ADGUARD=0
    if _is_pkg_installed adguardhome || _is_proc_running AdGuardHome || [ -x /etc/init.d/adguardhome ]; then
        HAS_ADGUARD=1
    fi

    FLOW_OFFLOAD=0
    FLOW_OFFLOAD_HW=0
    [ "$(uci -q get firewall.@defaults[0].flow_offloading 2>/dev/null || echo 0)" = "1" ] && FLOW_OFFLOAD=1
    [ "$(uci -q get firewall.@defaults[0].flow_offloading_hw 2>/dev/null || echo 0)" = "1" ] && FLOW_OFFLOAD_HW=1
}

# ==============================================================================
# Сеть, зеркала GitHub, разрешение релизов и проверка SHA-256
# ==============================================================================

_norm_mirror() {
    _nm="$1"
    while :; do
        case "$_nm" in
            */) _nm="${_nm%/}" ;;
            *) break ;;
        esac
    done
    [ -n "$_nm" ] && printf '%s/' "$_nm"
}

_fetch_to_file() {
    _ftf_url="$1"
    _ftf_out="$2"
    _ftf_proxy="${3:-}"
    _ftf_max="${4:-30}"

    if cmd_exists curl; then
        if [ -n "$_ftf_proxy" ]; then
            curl -fsSL --connect-timeout 8 --max-time "$_ftf_max" --retry 1 \
                -A "hp-tachyon/${SCRIPT_VERSION}" -x "$_ftf_proxy" \
                -o "$_ftf_out" "$_ftf_url" >>"$LOG_FILE" 2>&1 && [ -s "$_ftf_out" ] && return 0
        else
            curl -fsSL --connect-timeout 8 --max-time "$_ftf_max" --retry 1 \
                -A "hp-tachyon/${SCRIPT_VERSION}" \
                -o "$_ftf_out" "$_ftf_url" >>"$LOG_FILE" 2>&1 && [ -s "$_ftf_out" ] && return 0
        fi
        rm -f "$_ftf_out" 2>/dev/null || true
        return 1
    elif cmd_exists wget; then
        if [ -n "$_ftf_proxy" ]; then
            http_proxy="$_ftf_proxy" https_proxy="$_ftf_proxy" HTTP_PROXY="$_ftf_proxy" HTTPS_PROXY="$_ftf_proxy" \
                wget -q -T "$_ftf_max" -O "$_ftf_out" "$_ftf_url" >>"$LOG_FILE" 2>&1 && [ -s "$_ftf_out" ] && return 0
        else
            wget -q -T "$_ftf_max" -O "$_ftf_out" "$_ftf_url" >>"$LOG_FILE" 2>&1 && [ -s "$_ftf_out" ] && return 0
        fi
        rm -f "$_ftf_out" 2>/dev/null || true
        return 1
    fi
    return 1
}

# Для github.com: прямо -> прокси (если есть) -> зеркала
download_gh_url() {
    _dgu_url="$1"
    _dgu_out="$2"
    _dgu_max="${3:-90}"

    if [ -n "$CUSTOM_MIRROR" ]; then
        _dgu_cm="$(_norm_mirror "$CUSTOM_MIRROR")"
        _fetch_to_file "${_dgu_cm}${_dgu_url}" "$_dgu_out" "$PROXY_OVERRIDE" "$_dgu_max" && {
            WORKING_MIRROR="$_dgu_cm"
            return 0
        }
    fi

    if [ -n "$WORKING_MIRROR" ]; then
        _fetch_to_file "${WORKING_MIRROR}${_dgu_url}" "$_dgu_out" "" "$_dgu_max" && return 0
    fi

    if [ -n "$PROXY_OVERRIDE" ]; then
        _fetch_to_file "$_dgu_url" "$_dgu_out" "$PROXY_OVERRIDE" "$_dgu_max" && return 0
    fi

    # 1. Прямое соединение (быстрый таймаут 8с на коннект)
    if _fetch_to_file "$_dgu_url" "$_dgu_out" "" "$_dgu_max"; then
        return 0
    fi

    # 2. Через локальный mixed_port re:homeproxy, если он жив
    if _hp_core_running; then
        if _fetch_to_file "$_dgu_url" "$_dgu_out" "http://127.0.0.1:${HP_MIXED_PORT}" "$_dgu_max"; then
            USE_PROXY_URL="http://127.0.0.1:${HP_MIXED_PORT}"
            return 0
        fi
    fi

    # 3. Встроенные зеркала GitHub
    for _dgu_m in $GH_MIRRORS; do
        if _fetch_to_file "${_dgu_m}${_dgu_url}" "$_dgu_out" "" "$_dgu_max"; then
            WORKING_MIRROR="$_dgu_m"
            return 0
        fi
    done

    return 1
}

# Для api.github.com: прямо -> прокси -> fallback через releases.atom на github.com (поддерживает зеркала)
fetch_api_json() {
    _faj_url="$1"
    _faj_out="$2"

    if [ -n "$PROXY_OVERRIDE" ]; then
        _fetch_to_file "$_faj_url" "$_faj_out" "$PROXY_OVERRIDE" 20 && return 0
    fi
    if _fetch_to_file "$_faj_url" "$_faj_out" "" 20; then
        return 0
    fi
    if _hp_core_running; then
        if _fetch_to_file "$_faj_url" "$_faj_out" "http://127.0.0.1:${HP_MIXED_PORT}" 20; then
            USE_PROXY_URL="http://127.0.0.1:${HP_MIXED_PORT}"
            return 0
        fi
    fi
    return 1
}

_extract_latest_tag_from_json() {
    tr ',{}' '\n\n\n' < "$1" 2>/dev/null | \
        sed -n 's/.*"tag_name"[[:space:]]*:[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
}

_is_v2_tag() {
    _ivt_v="${1#v}"
    _ivt_v="${_ivt_v#V}"
    case "$_ivt_v" in
        [2-9].*|[1-9][0-9].*) return 0 ;;
        *) return 1 ;;
    esac
}

_is_prerelease_tag() {
    case "$1" in
        *-*) return 0 ;;
        *) return 1 ;;
    esac
}

_extract_non_draft_tags_from_json() {
    tr ',' '\n' < "$1" 2>/dev/null | awk '
    function flush_rel() {
        if (tag != "" && draft != 1) {
            print tag
        }
        tag = ""; draft = 0
    }
    {
        if ($0 ~ /"draft"[[:space:]]*:[[:space:]]*true/) draft = 1
        if (match($0, /"tag_name"[[:space:]]*:[[:space:]]*"[^"]+"/)) {
            s = substr($0, RSTART, RLENGTH)
            sub(/^.*"tag_name"[[:space:]]*:[[:space:]]*"/, "", s)
            sub(/".*$/, "", s)
            tag = s
        }
        if ($0 ~ /"published_at"[[:space:]]*:/) {
            flush_rel()
        }
    }
    END { flush_rel() }
    ' 2>/dev/null
}

_pick_best_v2_tag() {
    _pbv_tags="$1"
    _pbv_first_pre=""
    for _pbv_t in $_pbv_tags; do
        _is_v2_tag "$_pbv_t" || continue
        if [ "$CHANNEL" = "beta" ]; then
            printf '%s' "$_pbv_t"
            return 0
        fi
        if _is_prerelease_tag "$_pbv_t"; then
            [ -n "$_pbv_first_pre" ] || _pbv_first_pre="$_pbv_t"
        else
            printf '%s' "$_pbv_t"
            return 0
        fi
    done
    if [ "$CHANNEL" = "auto" ] && [ -n "$_pbv_first_pre" ]; then
        printf '%s' "$_pbv_first_pre"
        return 0
    fi
    return 1
}

_fallback_tags_from_atom() {
    _fta_repo="$1"
    _fta_tmp="$STAGE_DIR/releases.atom.$$"
    mkdir -p "$STAGE_DIR"
    if ! download_gh_url "https://github.com/${_fta_repo}/releases.atom" "$_fta_tmp" 20; then
        rm -f "$_fta_tmp" 2>/dev/null || true
        return 1
    fi
    _fta_tags="$(sed -n 's|.*/releases/tag/\([^"<>]*\)".*|\1|p' "$_fta_tmp" 2>/dev/null)"
    rm -f "$_fta_tmp" 2>/dev/null || true
    [ -n "$_fta_tags" ] || return 1
    printf '%s\n' "$_fta_tags"
}

resolve_releases() {
    mkdir -p "$STAGE_DIR"
    TACHYON_TAG=""
    CORE_TAG=""

    # 1. Тег основного пакета Tachyon (только ветка v2.*)
    if [ -n "$TAG_REQUESTED" ]; then
        TACHYON_TAG="$TAG_REQUESTED"
    else
        _rr_json="$STAGE_DIR/tachyon-release.json"
        if [ "$CHANNEL" != "beta" ]; then
            if fetch_api_json "https://api.github.com/repos/${TACHYON_REPO}/releases/latest" "$_rr_json"; then
                _rr_latest="$(_extract_latest_tag_from_json "$_rr_json")"
                if [ -n "$_rr_latest" ] && _is_v2_tag "$_rr_latest"; then
                    TACHYON_TAG="$_rr_latest"
                fi
            fi
        fi

        if [ -z "$TACHYON_TAG" ]; then
            _rr_tags=""
            if fetch_api_json "https://api.github.com/repos/${TACHYON_REPO}/releases?per_page=100" "$_rr_json"; then
                _rr_tags="$(_extract_non_draft_tags_from_json "$_rr_json" || true)"
            fi
            if [ -z "$_rr_tags" ]; then
                _rr_tags="$(_fallback_tags_from_atom "$TACHYON_REPO" || true)"
            fi
            if [ -n "$_rr_tags" ]; then
                TACHYON_TAG="$(_pick_best_v2_tag "$_rr_tags" || true)"
            fi
        fi
    fi

    if [ -z "$TACHYON_TAG" ]; then
        if [ "$CHANNEL" = "stable" ]; then
            err "Стабильный релиз Tachyon 2.x сейчас не найден среди опубликованных (попробуйте --channel auto или --channel beta)."
        else
            err "Не удалось получить версию Tachyon 2.x из GitHub (${TACHYON_REPO}). Проверьте интернет или --mirror / --proxy."
        fi
        return 1
    fi
    case "$TACHYON_TAG" in
        v*) ;;
        V*) TACHYON_TAG="v${TACHYON_TAG#V}" ;;
        *)  TACHYON_TAG="v${TACHYON_TAG}" ;;
    esac
    TACHYON_VER="${TACHYON_TAG#v}"

    # 2. Тег ядра tachyon-core
    if [ -n "$CORE_TAG_REQUESTED" ]; then
        CORE_TAG="$CORE_TAG_REQUESTED"
    else
        _rr_cjson="$STAGE_DIR/core-release.json"
        if fetch_api_json "https://api.github.com/repos/${CORE_REPO}/releases/latest" "$_rr_cjson"; then
            CORE_TAG="$(_extract_latest_tag_from_json "$_rr_cjson")"
        fi
        if [ -z "$CORE_TAG" ]; then
            CORE_TAG="$(_fallback_tags_from_atom "$CORE_REPO" 2>/dev/null | head -n 1 || true)"
        fi
    fi

    if [ -z "$CORE_TAG" ]; then
        err "Не удалось получить версию tachyon-core из GitHub (${CORE_REPO})."
        return 1
    fi

    _rr_ed_sfx=""
    [ "$EDITION" = "light" ] && _rr_ed_sfx="_light"

    APP_ASSET="tachyon-${ARCH}-${TACHYON_TAG}${_rr_ed_sfx}.apk"
    APP_URL="https://github.com/${TACHYON_REPO}/releases/download/${TACHYON_TAG}/${APP_ASSET}"
    APP_SUMS_URL="https://github.com/${TACHYON_REPO}/releases/download/${TACHYON_TAG}/SHA256SUMS"

    CORE_ASSET="tachyon-core-${ARCH}-${CORE_TAG}${_rr_ed_sfx}.apk"
    CORE_URL="https://github.com/${CORE_REPO}/releases/download/${CORE_TAG}/${CORE_ASSET}"
    CORE_SUMS_URL="https://github.com/${CORE_REPO}/releases/download/${CORE_TAG}/SHA256SUMS"
    ACTUAL_CORE_EDITION="$EDITION"

    return 0
}

verify_sha256_entry() {
    _vs_file="$1"
    _vs_sums="$2"
    _vs_name="$3"

    if ! cmd_exists sha256sum; then
        warn "sha256sum недоступен; проверка контрольной суммы $_vs_name пропущена."
        return 0
    fi
    _vs_expected="$(awk -v name="$_vs_name" '
        {
            f=$2
            sub(/^\*/, "", f)
            sub(/^\.\//, "", f)
            n=split(f, parts, "/")
            base=parts[n]
            if (f == name || base == name) {
                print tolower($1)
                exit
            }
        }
    ' "$_vs_sums" 2>/dev/null)"
    if [ -z "$_vs_expected" ]; then
        err "Контрольная сумма для $_vs_name не найдена в SHA256SUMS."
        return 1
    fi
    _vs_actual="$(sha256sum "$_vs_file" 2>/dev/null | awk '{print tolower($1)}')"
    if [ "$_vs_expected" != "$_vs_actual" ]; then
        err "Не совпала SHA-256 для $_vs_name! Ожидалось: $_vs_expected, получено: $_vs_actual."
        return 1
    fi
    ok "SHA-256 подтверждён для $_vs_name"
    return 0
}

# ==============================================================================
# Состояние, бэкап и действия остановки/запуска служб
# ==============================================================================

_fw_section_exists() {
    uci -q get "firewall.$1" >/dev/null 2>&1
}

_service_is_enabled() {
    _sie_svc="/etc/init.d/$1"
    [ -x "$_sie_svc" ] || return 1
    "$_sie_svc" enabled >/dev/null 2>&1
}

save_backup_and_state() {
    mkdir -p "$BACKUP_DIR"

    _sbs_hp_init_en=0
    _service_is_enabled homeproxy && _sbs_hp_init_en=1

    # При повторном запуске поверх уже активного Tachyon сохраняем исходный state.env для корректного отката
    if [ -r "$STATE_FILE" ] && [ "$_sbs_hp_init_en" -eq 0 ] && ! _hp_core_running; then
        info "Исходный state.env уже сохранён в ${BACKUP_DIR}/ — сохраняем без перезаписи."
        return 0
    fi

    _sbs_hp_uci_en="$(uci -q get homeproxy.config.enabled 2>/dev/null || echo '')"

    _sbs_sb_en=0; _service_is_enabled sing-box && _sbs_sb_en=1
    _sbs_sbe_en=0; _service_is_enabled sing-box-extended && _sbs_sbe_en=1
    _sbs_hc_en=0; _service_is_enabled hiddify-core && _sbs_hc_en=1
    _sbs_z2_en=0; _service_is_enabled zapret2 && _sbs_z2_en=1
    _sbs_zp_en=0; _service_is_enabled zapret && _sbs_zp_en=1
    _sbs_cp_en=0; _service_is_enabled ciadpi && _sbs_cp_en=1
    _sbs_bp_en=0; _service_is_enabled byedpi && _sbs_bp_en=1

    _sbs_fw_fwd=""; _fw_section_exists homeproxy_forward && _sbs_fw_fwd="$(uci -q get firewall.homeproxy_forward.enabled 2>/dev/null || echo 1)"
    _sbs_fw_in="";  _fw_section_exists homeproxy_input   && _sbs_fw_in="$(uci -q get firewall.homeproxy_input.enabled 2>/dev/null || echo 1)"
    _sbs_fw_post=""; _fw_section_exists homeproxy_post  && _sbs_fw_post="$(uci -q get firewall.homeproxy_post.enabled 2>/dev/null || echo 1)"

    cat >"$STATE_FILE" <<EOF
BACKUP_CREATED_AT="$(date '+%Y-%m-%d %H:%M:%S' 2>/dev/null || true)"
ORIG_HP_INIT_ENABLED=${_sbs_hp_init_en}
ORIG_HP_UCI_ENABLED="${_sbs_hp_uci_en}"
ORIG_SINGBOX_ENABLED=${_sbs_sb_en}
ORIG_SINGBOX_EXT_ENABLED=${_sbs_sbe_en}
ORIG_HIDDIFY_ENABLED=${_sbs_hc_en}
ORIG_ZAPRET2_ENABLED=${_sbs_z2_en}
ORIG_ZAPRET_ENABLED=${_sbs_zp_en}
ORIG_CIADPI_ENABLED=${_sbs_cp_en}
ORIG_BYEDPI_ENABLED=${_sbs_bp_en}
ORIG_FW_HOMEPROXY_FORWARD="${_sbs_fw_fwd}"
ORIG_FW_HOMEPROXY_INPUT="${_sbs_fw_in}"
ORIG_FW_HOMEPROXY_POST="${_sbs_fw_post}"
EOF

    # Компактный бэкап конфигов (< 512 КБ на файл, без тяжёлых geosite/geoip .db)
    _sbs_list="$BACKUP_DIR/files.list"
    : >"$_sbs_list"
    for _sbs_f in /etc/config/homeproxy /etc/config/zapret2 /etc/config/zapret /etc/config/firewall /etc/config/dhcp; do
        [ -f "$_sbs_f" ] && printf '%s\n' "$_sbs_f" >>"$_sbs_list"
    done
    if [ -d /etc/homeproxy ]; then
        find /etc/homeproxy -type f -size -512k 2>/dev/null >>"$_sbs_list" || true
    fi
    for _sbs_d in /etc/hiddify /etc/sing-box /etc/zapret2; do
        if [ -d "$_sbs_d" ]; then
            find "$_sbs_d" -type f -size -512k 2>/dev/null >>"$_sbs_list" || true
        fi
    done

    if [ -s "$_sbs_list" ]; then
        # Уберём ведущий / для чистого tar
        sed 's|^/||' "$_sbs_list" >"${_sbs_list}.rel"
        tar -czf "$BACKUP_DIR/configs-backup.tar.gz" -C / -T "${_sbs_list}.rel" >>"$LOG_FILE" 2>&1 || true
        rm -f "$_sbs_list" "${_sbs_list}.rel" 2>/dev/null || true
    fi
    [ -f /etc/config/homeproxy ] && cp -f /etc/config/homeproxy "$BACKUP_DIR/homeproxy.uci" 2>/dev/null || true

    ok "Резервная копия конфигов и состояния сохранена в ${BACKUP_DIR}/"
}

stop_rehomeproxy_stack() {
    info "Остановка и отключение автозапуска ${HP_LABEL} и сопутствующих служб..."

    if [ -x /etc/init.d/homeproxy ]; then
        /etc/init.d/homeproxy stop >>"$LOG_FILE" 2>&1 || true
        /etc/init.d/homeproxy disable >>"$LOG_FILE" 2>&1 || true
    fi

    for _srs_svc in sing-box sing-box-extended hiddify-core zapret2 zapret ciadpi byedpi; do
        if [ -x "/etc/init.d/$_srs_svc" ]; then
            "/etc/init.d/$_srs_svc" stop >>"$LOG_FILE" 2>&1 || true
            "/etc/init.d/$_srs_svc" disable >>"$LOG_FILE" 2>&1 || true
        fi
    done

    sleep 1
    killall -9 hiddify-core sing-box sing-box-extended nfqws2 nfqws ciadpi byedpi 2>/dev/null || true

    _srs_tun_list="singtun0"
    [ -n "$HP_TUN_NAME" ] && [ "$HP_TUN_NAME" != "singtun0" ] && _srs_tun_list="${HP_TUN_NAME} singtun0"
    for _srs_tun in $_srs_tun_list; do
        if ip link show "$_srs_tun" >/dev/null 2>&1; then
            ip link set "$_srs_tun" down 2>/dev/null || true
            ip tuntap del mode tun name "$_srs_tun" 2>/dev/null || true
            ip link del "$_srs_tun" 2>/dev/null || true
        fi
    done

    # Подчищаем возможные остаточные правила маршрутизации HomeProxy / re:homeproxy
    ip rule del fwmark "$HP_TPROXY_MARK" table "$HP_TABLE_MARK" 2>/dev/null || true
    ip rule del fwmark "$HP_TUN_MARK" lookup "$HP_TABLE_MARK" 2>/dev/null || true
    ip -6 rule del fwmark "$HP_TPROXY_MARK" table "$HP_TABLE_MARK" 2>/dev/null || true
    ip -6 rule del fwmark "$HP_TUN_MARK" lookup "$HP_TABLE_MARK" 2>/dev/null || true

    # Удаляем drop-in правила dnsmasq от homeproxy (OpenWrt 25.12 использует /tmp/dnsmasq.<cfg>.d/)
    rm -rf /tmp/dnsmasq*.d/dnsmasq-homeproxy.conf /tmp/dnsmasq*.d/dnsmasq-homeproxy.d \
           /tmp/dnsmasq.d/dnsmasq-homeproxy.conf /tmp/dnsmasq.d/dnsmasq-homeproxy.d 2>/dev/null || true

    # Деактивируем include-секции firewall, чтобы не мешали и не конфликтовали
    _srs_fw_changed=0
    for _srs_fw in homeproxy_forward homeproxy_input homeproxy_post; do
        if _fw_section_exists "$_srs_fw"; then
            uci -q set "firewall.${_srs_fw}.enabled=0" && _srs_fw_changed=1
        fi
    done
    [ "$_srs_fw_changed" -eq 1 ] && uci -q commit firewall >>"$LOG_FILE" 2>&1 || true

    # Перезапустим firewall (сброс пустых цепочек homeproxy_*) и dnsmasq до старта Tachyon
    if [ "$_srs_fw_changed" -eq 1 ] && [ -x /etc/init.d/firewall ]; then
        /etc/init.d/firewall reload >>"$LOG_FILE" 2>&1 || true
    fi
    if [ -x /etc/init.d/dnsmasq ]; then
        /etc/init.d/dnsmasq restart >>"$LOG_FILE" 2>&1 || true
    fi

    ok "Стек ${HP_LABEL} остановлен и выключен из автозапуска (пакеты и конфиги сохранены)."
}

stop_tachyon_stack() {
    info "Остановка и отключение автозапуска Tachyon..."
    if [ -x /etc/init.d/tachyon ]; then
        /etc/init.d/tachyon stop >>"$LOG_FILE" 2>&1 || true
        /etc/init.d/tachyon disable >>"$LOG_FILE" 2>&1 || true
    fi
    if [ -x /etc/init.d/tachyon-core ]; then
        /etc/init.d/tachyon-core stop >>"$LOG_FILE" 2>&1 || true
        /etc/init.d/tachyon-core disable >>"$LOG_FILE" 2>&1 || true
    fi

    # procd останавливает Rust-демон с небольшой задержкой
    sleep 2
    killall -9 tachyon tachyon-core 2>/dev/null || true

    rm -f /tmp/dnsmasq*.d/tachyon.conf /tmp/dnsmasq.d/tachyon.conf 2>/dev/null || true
    ok "Tachyon остановлен."
}

start_rehomeproxy_stack() {
    info "Возврат конфигураций firewall/init и запуск ${HP_LABEL}..."

    # Загрузим исходное состояние, если сохранялось
    ORIG_HP_INIT_ENABLED=1
    ORIG_SINGBOX_ENABLED=0
    ORIG_SINGBOX_EXT_ENABLED=0
    ORIG_HIDDIFY_ENABLED=0
    ORIG_ZAPRET2_ENABLED=0
    ORIG_ZAPRET_ENABLED=0
    ORIG_CIADPI_ENABLED=0
    ORIG_BYEDPI_ENABLED=0
    ORIG_FW_HOMEPROXY_FORWARD="1"
    ORIG_FW_HOMEPROXY_INPUT="1"
    ORIG_FW_HOMEPROXY_POST="1"

    if [ -r "$STATE_FILE" ]; then
        # Безопасный разбор KEY=VALUE без исполнения произвольного кода
        for _k in ORIG_HP_INIT_ENABLED ORIG_SINGBOX_ENABLED ORIG_SINGBOX_EXT_ENABLED ORIG_HIDDIFY_ENABLED \
                  ORIG_ZAPRET2_ENABLED ORIG_ZAPRET_ENABLED ORIG_CIADPI_ENABLED ORIG_BYEDPI_ENABLED \
                  ORIG_FW_HOMEPROXY_FORWARD ORIG_FW_HOMEPROXY_INPUT ORIG_FW_HOMEPROXY_POST; do
            _v="$(sed -n "s/^${_k}=\"\{0,1\}\([^\"#]*\)\"\{0,1\}.*/\1/p" "$STATE_FILE" 2>/dev/null | head -n 1)"
            [ -n "$_v" ] && eval "${_k}=\"\${_v}\""
        done
    fi

    _srs2_fw_changed=0
    if _fw_section_exists homeproxy_forward && [ -n "$ORIG_FW_HOMEPROXY_FORWARD" ]; then
        uci -q set "firewall.homeproxy_forward.enabled=${ORIG_FW_HOMEPROXY_FORWARD}" && _srs2_fw_changed=1
    fi
    if _fw_section_exists homeproxy_input && [ -n "$ORIG_FW_HOMEPROXY_INPUT" ]; then
        uci -q set "firewall.homeproxy_input.enabled=${ORIG_FW_HOMEPROXY_INPUT}" && _srs2_fw_changed=1
    fi
    if _fw_section_exists homeproxy_post && [ -n "$ORIG_FW_HOMEPROXY_POST" ]; then
        uci -q set "firewall.homeproxy_post.enabled=${ORIG_FW_HOMEPROXY_POST}" && _srs2_fw_changed=1
    fi
    [ "$_srs2_fw_changed" -eq 1 ] && uci -q commit firewall >>"$LOG_FILE" 2>&1 || true

    if [ "$_srs2_fw_changed" -eq 1 ] && [ -x /etc/init.d/firewall ]; then
        /etc/init.d/firewall reload >>"$LOG_FILE" 2>&1 || true
    fi

    # Запускаем вспомогательные обходы (если были включены до миграции)
    for _pair in "sing-box:$ORIG_SINGBOX_ENABLED" "sing-box-extended:$ORIG_SINGBOX_EXT_ENABLED" \
                 "hiddify-core:$ORIG_HIDDIFY_ENABLED" "zapret2:$ORIG_ZAPRET2_ENABLED" \
                 "zapret:$ORIG_ZAPRET_ENABLED" "ciadpi:$ORIG_CIADPI_ENABLED" "byedpi:$ORIG_BYEDPI_ENABLED"; do
        _svc="${_pair%%:*}"
        _was_en="${_pair##*:}"
        if [ "$_was_en" = "1" ] && [ -x "/etc/init.d/$_svc" ]; then
            "/etc/init.d/$_svc" enable >>"$LOG_FILE" 2>&1 || true
            "/etc/init.d/$_svc" start >>"$LOG_FILE" 2>&1 || true
        fi
    done

    if [ ! -x /etc/init.d/homeproxy ]; then
        err "Скрипт /etc/init.d/homeproxy не найден — нечего восстанавливать."
        return 1
    fi

    mkdir -p /var/run/homeproxy 2>/dev/null || true
    [ "$ORIG_HP_INIT_ENABLED" = "1" ] && /etc/init.d/homeproxy enable >>"$LOG_FILE" 2>&1 || true
    /etc/init.d/homeproxy restart >>"$LOG_FILE" 2>&1 || /etc/init.d/homeproxy start >>"$LOG_FILE" 2>&1 || true

    if [ -x /etc/init.d/dnsmasq ]; then
        /etc/init.d/dnsmasq restart >>"$LOG_FILE" 2>&1 || true
    fi

    # Проверим запуск ядра homeproxy до 10 сек
    _wait=0
    while [ "$_wait" -lt 10 ]; do
        if _hp_core_running; then
            ok "${HP_LABEL} успешно запущен и активен."
            return 0
        fi
        sleep 1
        _wait=$((_wait + 1))
    done

    warn "Служба homeproxy запущена, но процесс hiddify-core/sing-box не обнаружен (возможно, роутинг был выключен до миграции)."
    return 0
}

do_rollback() {
    step_banner "Откат к ${HP_LABEL}"
    stop_tachyon_stack
    start_rehomeproxy_stack
}

# ==============================================================================
# Установка зависимостей, загрузка APK и установка Tachyon 2.0
# ==============================================================================

ensure_apk_deps() {
    _ead_required="ca-bundle curl nftables ip-full kmod-nft-tproxy kmod-tun kmod-inet-diag"
    _ead_missing=""

    for _pkg in $_ead_required; do
        if ! _is_pkg_installed "$_pkg"; then
            _ead_missing="${_ead_missing} ${_pkg}"
        fi
    done

    if [ -z "$_ead_missing" ]; then
        ok "Все обязательные зависимости OpenWrt 25+ уже установлены."
        if ! _is_pkg_installed kmod-tcp-bbr; then
            apk add --no-cache kmod-tcp-bbr >>"$LOG_FILE" 2>&1 || true
        fi
        return 0
    fi

    info "Установка недостающих зависимостей через apk:${_ead_missing}"
    apk update >>"$LOG_FILE" 2>&1 || warn "Не удалось обновить индекс apk (проверяем установку из локального кэша)..."

    for _pkg in $_ead_missing; do
        if ! apk add --no-cache "$_pkg" >>"$LOG_FILE" 2>&1; then
            err "Не удалось установить обязательный пакет '${_pkg}'."
            return 1
        fi
        ok "Установлен пакет ${_pkg}"
    done

    # Рекомендуемый, но необязательный пакет
    if ! _is_pkg_installed kmod-tcp-bbr; then
        apk add --no-cache kmod-tcp-bbr >>"$LOG_FILE" 2>&1 || true
    fi
    return 0
}

stage_tachyon_apks() {
    mkdir -p "$STAGE_DIR"

    # 1. Загрузка tachyon-core (с fallback _light -> full, если для ядра нет _light)
    info "Загрузка контрольных сумм ${CORE_ASSET} (${CORE_TAG})..."
    if ! download_gh_url "$CORE_SUMS_URL" "$STAGE_DIR/SHA256SUMS.core" 30; then
        err "Не удалось скачать SHA256SUMS для tachyon-core (${CORE_TAG})."
        return 1
    fi

    info "Загрузка ${CORE_ASSET}..."
    if ! download_gh_url "$CORE_URL" "$STAGE_DIR/${CORE_ASSET}" 180; then
        if [ "$EDITION" = "light" ]; then
            warn "Сборка ${CORE_ASSET} отсутствует, пробуем полную версию ядра tachyon-core..."
            CORE_ASSET="tachyon-core-${ARCH}-${CORE_TAG}.apk"
            CORE_URL="https://github.com/${CORE_REPO}/releases/download/${CORE_TAG}/${CORE_ASSET}"
            ACTUAL_CORE_EDITION="full"
            if ! download_gh_url "$CORE_URL" "$STAGE_DIR/${CORE_ASSET}" 180; then
                err "Не удалось скачать ${CORE_ASSET}."
                return 1
            fi
        else
            err "Не удалось скачать ${CORE_ASSET}."
            return 1
        fi
    fi

    verify_sha256_entry "$STAGE_DIR/${CORE_ASSET}" "$STAGE_DIR/SHA256SUMS.core" "$CORE_ASSET" || return 1

    # 2. Загрузка основного пакета tachyon
    info "Загрузка контрольных сумм ${APP_ASSET} (${TACHYON_TAG})..."
    if ! download_gh_url "$APP_SUMS_URL" "$STAGE_DIR/SHA256SUMS.app" 30; then
        err "Не удалось скачать SHA256SUMS для Tachyon (${TACHYON_TAG})."
        return 1
    fi

    info "Загрузка ${APP_ASSET}..."
    if ! download_gh_url "$APP_URL" "$STAGE_DIR/${APP_ASSET}" 180; then
        err "Не удалось скачать ${APP_ASSET}."
        return 1
    fi

    verify_sha256_entry "$STAGE_DIR/${APP_ASSET}" "$STAGE_DIR/SHA256SUMS.app" "$APP_ASSET" || return 1
    return 0
}

_apk_install_offline() {
    _aio_pkg="$1"
    _aio_noscr="${2:-0}"

    if [ "$_aio_noscr" -eq 1 ]; then
        apk add --allow-untrusted --no-network --repositories-file /dev/null \
            --force-overwrite --force-reinstall --scripts=no "$_aio_pkg" >>"$LOG_FILE" 2>&1 && return 0
        apk add --allow-untrusted --force-overwrite --force-reinstall --scripts=no "$_aio_pkg" >>"$LOG_FILE" 2>&1 && return 0
    else
        apk add --allow-untrusted --no-network --repositories-file /dev/null \
            --force-overwrite --force-reinstall "$_aio_pkg" >>"$LOG_FILE" 2>&1 && return 0
        apk add --allow-untrusted --force-overwrite --force-reinstall "$_aio_pkg" >>"$LOG_FILE" 2>&1 && return 0
    fi
    return 1
}

install_and_start_tachyon() {
    mkdir -p /etc/tachyon

    info "Оффлайн-установка ядра ${CORE_ASSET} (--scripts=no)..."
    if ! _apk_install_offline "$STAGE_DIR/${CORE_ASSET}" 1; then
        err "Ошибка apk при установке ${CORE_ASSET}. Подробности в ${LOG_FILE}."
        return 1
    fi

    # Фиксируем редакцию и отключаем отдельный init-скрипт tachyon-core (его запускает сам tachyon)
    printf '%s\n' "$ACTUAL_CORE_EDITION" > /etc/tachyon/tachyon-core-edition
    if [ -x /etc/init.d/tachyon-core ]; then
        /etc/init.d/tachyon-core stop >>"$LOG_FILE" 2>&1 || true
        /etc/init.d/tachyon-core disable >>"$LOG_FILE" 2>&1 || true
    fi
    rm -f /etc/rc.d/S*tachyon-core /etc/rc.d/K*tachyon-core /etc/tachyon-core/config.json.apk-new /etc/config/tachyon-core.apk-new 2>/dev/null || true

    info "Оффлайн-установка Tachyon ${APP_ASSET}..."
    if ! _apk_install_offline "$STAGE_DIR/${APP_ASSET}" 0; then
        err "Ошибка apk при установке ${APP_ASSET}. Подробности в ${LOG_FILE}."
        return 1
    fi

    # Очистка кэша LuCI и обновление rpcd
    rm -rf /tmp/luci-indexcache* /tmp/luci-modulecache 2>/dev/null || true
    if [ -x /etc/init.d/rpcd ]; then
        /etc/init.d/rpcd reload >>"$LOG_FILE" 2>&1 || true
    fi

    if [ "${SIMULATE_FAIL:-0}" = "1" ]; then
        err "SIMULATE_FAIL=1: имитация сбоя после установки Tachyon для проверки автоотката!"
        return 1
    fi

    info "Включение и запуск службы Tachyon..."
    if ! /etc/init.d/tachyon enable >>"$LOG_FILE" 2>&1; then
        err "Не удалось включить службу /etc/init.d/tachyon."
        return 1
    fi
    if ! /etc/init.d/tachyon restart >>"$LOG_FILE" 2>&1; then
        err "Не удалось запустить службу /etc/init.d/tachyon."
        return 1
    fi

    return 0
}

verify_tachyon_health() {
    info "Проверка работоспособности Tachyon (процесс, ядро, TachyonTable, table 100, fw4, doctor)..."

    # Ждём до 20 секунд полного старта Tachyon, ядра tachyon-core, table 100 и inet TachyonTable
    _vth_i=0
    _vth_proc=0
    _vth_core=0
    _vth_t100=0
    _vth_nft=0
    while [ "$_vth_i" -lt 20 ]; do
        _is_proc_running tachyon && _vth_proc=1 || _vth_proc=0
        _is_proc_running tachyon-core && _vth_core=1 || _vth_core=0
        ip route show table 100 2>/dev/null | grep -q 'local' && _vth_t100=1 || _vth_t100=0
        nft list table inet TachyonTable >/dev/null 2>&1 && _vth_nft=1 || _vth_nft=0
        if [ "$_vth_proc" -eq 1 ] && [ "$_vth_core" -eq 1 ] && [ "$_vth_t100" -eq 1 ] && [ "$_vth_nft" -eq 1 ]; then
            break
        fi
        sleep 2
        _vth_i=$((_vth_i + 2))
    done

    if [ "$_vth_proc" -ne 1 ]; then
        err "Процесс tachyon не запущен спустя 20 секунд."
        return 1
    fi
    if [ "$_vth_core" -ne 1 ]; then
        err "Процесс tachyon-core не запущен спустя 20 секунд."
        return 1
    fi
    if [ "$_vth_t100" -ne 1 ]; then
        err "Таблица маршрутизации table 100 (local 0.0.0.0/0 dev lo) отсутствует!"
        return 1
    fi
    if [ "$_vth_nft" -ne 1 ]; then
        err "Таблица nftables inet TachyonTable не создана!"
        return 1
    fi
    ok "Процессы tachyon/tachyon-core запущены, table 100 и TachyonTable активны."

    if ! fw4 check >>"$LOG_FILE" 2>&1; then
        err "Проверка fw4 check завершилась с ошибкой."
        return 1
    fi
    ok "Firewall fw4 прошёл проверку без ошибок (fw4 check = 0)."

    # tachyon doctor возвращает JSON со статусом healthy; даём до ~10с на прогрев проверок
    if cmd_exists tachyon; then
        _vth_healthy=""
        _vth_passed="?"
        _vth_total="?"
        _vth_doc=""
        _vth_attempt=0
        while [ "$_vth_attempt" -lt 5 ]; do
            _vth_doc="$(tachyon doctor 2>>"$LOG_FILE" || true)"
            if [ -n "$_vth_doc" ]; then
                _vth_flat="$(printf '%s' "$_vth_doc" | tr '{},' '\n\n\n')"
                _vth_healthy="$(printf '%s' "$_vth_flat" | sed -n 's/.*"healthy"[[:space:]]*:[[:space:]]*\([a-z][a-z]*\).*/\1/p' | head -n 1)"
                _vth_passed="$(printf '%s' "$_vth_flat" | sed -n 's/.*"checks_passed"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
                _vth_total="$(printf '%s' "$_vth_flat" | sed -n 's/.*"checks_total"[[:space:]]*:[[:space:]]*\([0-9][0-9]*\).*/\1/p' | head -n 1)"
                [ "$_vth_healthy" = "true" ] && break
            fi
            _vth_attempt=$((_vth_attempt + 1))
            sleep 2
        done
        _log_raw "DOCTOR_OUTPUT: ${_vth_doc}"

        if [ -n "$_vth_doc" ]; then
            if [ "$_vth_healthy" != "true" ]; then
                err "tachyon doctor сообщил healthy=${_vth_healthy:-неизвестно} (${_vth_passed:-?}/${_vth_total:-?})."
                return 1
            fi
            ok "tachyon doctor: healthy=true (${_vth_passed:-?}/${_vth_total:-?} проверок пройдено)."
        else
            warn "tachyon doctor вернул пустой вывод; базовые проверки TPROXY пройдены."
        fi
    fi

    # Неблокирующая проверка внешней связности
    if cmd_exists curl; then
        _vth_code="$(curl -s -o /dev/null -w '%{http_code}' --connect-timeout 6 --max-time 10 https://cp.cloudflare.com/generate_204 2>/dev/null || echo 000)"
        if [ "$_vth_code" = "204" ] || [ "$_vth_code" = "200" ]; then
            ok "Доступ в интернет со стороны роутера подтверждён (HTTP ${_vth_code})."
        else
            warn "Внешняя проверка cp.cloudflare.com вернула HTTP ${_vth_code} (проверьте интернет вручную, локальный стек Tachyon здоров)."
        fi
    fi

    return 0
}

# ==============================================================================
# Режимы: --status, --use-tachyon, --rollback, --dry-run, --bg и основной запуск
# ==============================================================================

print_status_report() {
    detect_arch || true
    detect_board_and_resources
    inspect_environment

    step_banner "Состояние роутера и прокси-стека"
    printf "Модель / плата   : %s (%s)\n" "$BOARD_MODEL" "${BOARD_NAME:-n/a}"
    if [ "$IS_NETIS_NX62" -eq 1 ]; then
        printf "Профиль железа   : ${C_GREEN}Netis NX62 / MT7986A Filogic 830 (128 МБ SPI-NAND UBI, 512 МБ RAM)${C_RESET}\n"
    fi
    printf "OpenWrt / Арх.   : %s / %s\n" "${OPENWRT_RELEASE:-unknown}" "${ARCH:-unknown}"
    printf "Свободно Flash   : %s МБ (раздел %s)\n" "$OVERLAY_FREE_MB" "${OVERLAY_MOUNT:-/}"
    printf "Свободно /tmp    : %s МБ | Доступно RAM: %s МБ\n" "$TMP_FREE_MB" "$MEM_AVAIL_MB"
    printf "%-16s : %s (ядро: %s, смешанный порт: %s)\n" "$HP_LABEL" "${HP_PKG:-не установлен}" "${CORE_PKG:-нет}" "$HP_MIXED_PORT"

    _psr_hp_run="остановлен"
    if _hp_core_running; then
        _psr_hp_run="РАБОТАЕТ"
    fi
    _psr_hp_en="отключён"
    _service_is_enabled homeproxy && _psr_hp_en="включён в автозапуск"
    printf "Статус homeproxy : %s (%s)\n" "$_psr_hp_run" "$_psr_hp_en"

    _psr_tach_ver="$(apk info -v tachyon 2>/dev/null | head -n 1 || true)"
    _psr_tach_run="остановлен"
    _is_proc_running tachyon && _psr_tach_run="РАБОТАЕТ"
    _psr_tach_en="отключён"
    _service_is_enabled tachyon && _psr_tach_en="включён в автозапуск"
    printf "Tachyon 2.0      : %s | %s (%s)\n" "${_psr_tach_ver:-не установлен}" "$_psr_tach_run" "$_psr_tach_en"

    _psr_t100="нет"
    ip route show table 100 2>/dev/null | grep -q 'local' && _psr_t100="активна"
    _psr_tun="нет"
    ip link show "${HP_TUN_NAME:-singtun0}" >/dev/null 2>&1 && _psr_tun="поднят"
    printf "Сеть             : table 100=%s | %s=%s | FlowOffload=%s (HW=%s) | AdGuardHome=%s\n" \
        "$_psr_t100" "${HP_TUN_NAME:-singtun0}" "$_psr_tun" "$FLOW_OFFLOAD" "$FLOW_OFFLOAD_HW" "$HAS_ADGUARD"

    if [ -d "$BACKUP_DIR" ]; then
        printf "Бэкап            : %s\n" "$BACKUP_DIR"
    fi

    if _is_proc_running tachyon && cmd_exists tachyon; then
        _psr_doc="$(tachyon doctor 2>/dev/null || true)"
        [ -n "$_psr_doc" ] && printf "Tachyon doctor   : %s\n" "$_psr_doc"
    fi
}

_get_lan_ip() {
    _gli_ip="$(uci -q get network.lan.ipaddr 2>/dev/null | awk '{print $1}' | head -n 1 || true)"
    _gli_ip="${_gli_ip%%/*}"
    if [ -z "$_gli_ip" ] && cmd_exists ip; then
        _gli_ip="$(ip -4 addr show br-lan 2>/dev/null | awk '/inet / {print $2; exit}')"
        _gli_ip="${_gli_ip%%/*}"
    fi
    [ -n "$_gli_ip" ] || _gli_ip="192.168.1.1"
    printf '%s' "$_gli_ip"
}

preflight_audit() {
    step_banner "Предварительная диагностика и симуляция"

    check_openwrt_25 || return 1
    detect_arch || return 1
    detect_board_and_resources
    inspect_environment

    ok "OpenWrt ${OPENWRT_RELEASE}, архитектура для Tachyon: ${ARCH}"
    info "Устройство: ${BOARD_MODEL}${BOARD_NAME:+ ($BOARD_NAME)}"
    if [ "$IS_NETIS_NX62" -eq 1 ]; then
        ok "Распознан Netis NX62 (MT7986A Filogic 830, 512 МБ RAM, 128 МБ SPI-NAND со сжатием UBIFS)."
    fi

    # Выбор минимального порога памяти на Flash в зависимости от редакции и наличия предыдущей установки
    if _is_pkg_installed tachyon && _is_pkg_installed tachyon-core; then
        _pa_min_flash=8
        info "Обнаружены ранее установленные пакеты Tachyon (переустановка поверх — требуется от 8 МБ запаса)."
    elif [ "$EDITION" = "light" ]; then
        _pa_min_flash="$MIN_FREE_LIGHT_MB"
    else
        _pa_min_flash="$MIN_FREE_FULL_MB"
    fi

    info "Свободно Flash (${OVERLAY_MOUNT:-/}): ${OVERLAY_FREE_MB} МБ | /tmp: ${TMP_FREE_MB} МБ | RAM доступно: ${MEM_AVAIL_MB} МБ"

    if [ "$OVERLAY_FREE_MB" -lt "$_pa_min_flash" ]; then
        err "Недостаточно места на разделе ${OVERLAY_MOUNT:-/}: свободно ${OVERLAY_FREE_MB} МБ, требуется минимум ${_pa_min_flash} МБ для редакции '${EDITION}'."
        if [ "$EDITION" = "full" ] && [ "$OVERLAY_FREE_MB" -ge "$MIN_FREE_LIGHT_MB" ]; then
            warn "Совет: запустите с флагом --light (требуется от ${MIN_FREE_LIGHT_MB} МБ)."
        else
            warn "Освободите место вручную (скрипт не удаляет ${HP_LABEL} для сохранения возможности отката)."
        fi
        return 1
    fi
    if [ "$TMP_FREE_MB" -lt "$MIN_TMP_FREE_MB" ]; then
        err "Недостаточно памяти в /tmp (${TMP_FREE_MB} МБ < ${MIN_TMP_FREE_MB} МБ) для временной загрузки пакетов."
        return 1
    fi

    info "Текущий стек: ${HP_LABEL} (${HP_PKG:-не найден}) | ядро: ${CORE_PKG:-нет} | прокси ${HP_MIXED_PORT}: $([ "$HP_PROXY_ALIVE" -eq 1 ] && echo 'отвечает' || echo 'не используется/не отвечает')"

    if [ "$FLOW_OFFLOAD_HW" -eq 1 ] || [ "$FLOW_OFFLOAD" -eq 1 ]; then
        ok "Обнаружен Flow Offloading (SW=${FLOW_OFFLOAD}, HW=${FLOW_OFFLOAD_HW}). Tachyon автоматически добавит исключение для TPROXY."
    fi
    if [ "$HAS_ADGUARD" -eq 1 ]; then
        warn "Обнаружен AdGuard Home: убедитесь в настройках DNS Tachyon после переключения."
    fi

    # Проверка доступности релизов GitHub (read-only в dry-run)
    info "Запрос актуальных версий в GitHub (канал: ${CHANNEL}, редакция: ${EDITION})..."
    resolve_releases || return 1
    ok "К установке намечены: ${APP_ASSET} (${TACHYON_TAG}) и ${CORE_ASSET} (${CORE_TAG})"

    printf "\nПлан безопасного переключения (4 этапа):\n"
    printf "  1. Доустановка системных пакетов (если не хватает), скачивание %s и %s в /tmp с проверкой SHA-256 — интернет через %s ещё работает.\n" "$CORE_ASSET" "$APP_ASSET" "$HP_LABEL"
    printf "  2. Сохранение резервной копии конфигов в %s/ и мягкая остановка+отключение %s (без удаления пакетов!), очистка dnsmasq-homeproxy и %s.\n" "$BACKUP_DIR" "$HP_LABEL" "${HP_TUN_NAME:-singtun0}"
    printf "  3. Оффлайн-установка tachyon-core (--scripts=no) и tachyon из /tmp, очистка кэша LuCI, включение и запуск Tachyon.\n"
    printf "  4. Проверка процесса tachyon, таблицы маршрутизации table 100, fw4 check и tachyon doctor; при любом сбое — автоматический откат к %s.\n\n" "$HP_LABEL"

    _pa_lan_ip="$(_get_lan_ip)"
    printf "${C_YELLOW}ВАЖНО:${C_RESET} Правила маршрутизации, подписки и прокси-узлы НЕ конвертируются автоматически.\n"
    printf "После перехода на Tachyon их нужно задать вручную в панели http://%s:1680 (бэкап останется в %s/).\n\n" "$_pa_lan_ip" "$BACKUP_DIR"

    return 0
}

confirm_or_abort() {
    [ "$ASSUME_YES" -eq 1 ] && return 0

    printf "Выполнить переключение на Tachyon 2.0 сейчас? Введите «д» (или «y») для старта, Enter или «н» для отмены: "
    _coa_ans=""
    IFS= read -r _coa_ans || _coa_ans=""

    case "$_coa_ans" in
        y|Y|yes|YES|д|Д|да|ДА)
            return 0
            ;;
        *)
            info "Операция отменена пользователем. В системе ничего не изменено."
            return 1
            ;;
    esac
}

run_use_tachyon() {
    step_banner "Переключение обратно на Tachyon 2.0"
    if [ ! -x /etc/init.d/tachyon ] || ! cmd_exists tachyon; then
        err "Tachyon ещё не установлен на роутере. Запустите скрипт без --use-tachyon для установки."
        return 1
    fi
    stop_rehomeproxy_stack
    info "Включение и запуск Tachyon 2.0..."
    /etc/init.d/tachyon enable >>"$LOG_FILE" 2>&1 || true
    /etc/init.d/tachyon restart >>"$LOG_FILE" 2>&1 || {
        err "Не удалось запустить Tachyon. Выполняем откат к ${HP_LABEL}..."
        do_rollback
        return 1
    }
    if ! verify_tachyon_health; then
        err "Проверка здоровья Tachyon не пройдена! Запускаем откат к ${HP_LABEL}..."
        do_rollback
        return 1
    fi
    ok "Роутер снова работает через Tachyon 2.0 (${HP_LABEL} остановлен и сохранён)."
    return 0
}

launch_background() {
    # Формируем повторный запуск без --bg и с -y
    _lb_script="$0"
    if [ ! -f "$_lb_script" ]; then
        err "Фоновый режим --bg требует запуска скрипта из файла (например: curl -o /tmp/hp-tachyon.sh ... && sh /tmp/hp-tachyon.sh --bg)."
        exit 1
    fi

    _lb_args="-y"
    [ "$CHANNEL" = "beta" ] && _lb_args="${_lb_args} --channel beta"
    [ "$EDITION" = "light" ] && _lb_args="${_lb_args} --light"
    [ -n "$TAG_REQUESTED" ] && _lb_args="${_lb_args} --tag ${TAG_REQUESTED}"
    [ -n "$CORE_TAG_REQUESTED" ] && _lb_args="${_lb_args} --core-tag ${CORE_TAG_REQUESTED}"
    [ -n "$CUSTOM_MIRROR" ] && _lb_args="${_lb_args} --mirror ${CUSTOM_MIRROR}"
    [ -n "$PROXY_OVERRIDE" ] && _lb_args="${_lb_args} --proxy ${PROXY_OVERRIDE}"
    [ -n "$ARCH_OVERRIDE" ] && _lb_args="${_lb_args} --arch ${ARCH_OVERRIDE}"

    info "Запуск в фоновом режиме (устойчиво к обрыву SSH)..."
    (
        trap '' HUP
        # shellcheck disable=SC2086
        exec sh "$_lb_script" $_lb_args
    ) </dev/null >>"$LOG_FILE" 2>&1 &
    _lb_pid=$!

    ok "Процесс запущен в фоне (PID: ${_lb_pid})."
    printf "Наблюдать за ходом работы: tail -f %s\n" "$LOG_FILE"
    printf "Проверить итог позже   : sh %s --status\n" "$_lb_script"
}

run_migration() {
    preflight_audit || return 1

    if [ "$DRY_RUN" -eq 1 ]; then
        ok "Симуляция (Dry-Run) завершена успешно. Никаких изменений на роутере не внесено."
        return 0
    fi

    confirm_or_abort || return 0

    step_banner "Этап 1/4: Подготовка зависимостей и загрузка APK в /tmp"
    ensure_apk_deps || {
        err "Подготовка пакетов не удалась; ${HP_LABEL} продолжает работать без изменений."
        return 1
    }
    stage_tachyon_apks || {
        err "Загрузка пакетов Tachyon не удалась; ${HP_LABEL} продолжает работать без изменений."
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        return 1
    }
    ok "Этап 1/4 завершён: все APK скачаны и проверены по SHA-256."

    step_banner "Этап 2/4: Бэкап конфигов и мягкая остановка ${HP_LABEL}"
    save_backup_and_state
    stop_rehomeproxy_stack

    step_banner "Этап 3/4: Оффлайн-установка и запуск Tachyon 2.0"
    if ! install_and_start_tachyon; then
        err "Установка/запуск Tachyon не удались. Выполняем автоматический откат!"
        do_rollback
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        return 1
    fi

    step_banner "Этап 4/4: Проверка здоровья Tachyon и очистка временных файлов"
    if ! verify_tachyon_health; then
        err "Tachyon не прошёл проверку здоровья! Выполняем автоматический откат!"
        do_rollback
        rm -rf "$STAGE_DIR" 2>/dev/null || true
        return 1
    fi

    rm -rf "$STAGE_DIR" 2>/dev/null || true

    _lan_ip="$(_get_lan_ip)"

    printf "\n${C_GREEN}${C_BOLD}Готово! Роутер переведён на Tachyon 2.0 (${TACHYON_TAG}, ядро ${CORE_TAG}).${C_RESET}\n"
    printf "  • Веб-панель Tachyon : http://%s:1680 (или в LuCI: Службы -> Tachyon)\n" "$_lan_ip"
    printf "  • Бэкап %-12s : %s/\n" "$HP_LABEL" "$BACKUP_DIR"
    printf "  • Лог установки      : %s\n" "$LOG_FILE"
    printf "  • Вернуть %-10s одной командой: sh %s --rollback\n\n" "$HP_LABEL" "${0:-hp-tachyon.sh}"
    printf "${C_YELLOW}Напоминание:${C_RESET} Откройте панель Tachyon и заново добавьте подписки, узлы и правила маршрутизации.\n"
    return 0
}

main() {
    parse_args "$@"
    init_log
    check_root

    if [ "$BG_MODE" -eq 1 ]; then
        if [ "$MODE" != "migrate" ]; then
            err "Флаг --bg поддерживается только для установки/переключения."
            exit 1
        fi
        launch_background
        exit 0
    fi

    case "$MODE" in
        status)
            check_openwrt_25 || true
            print_status_report
            ;;
        rollback)
            check_openwrt_25 || exit 1
            detect_board_and_resources
            inspect_environment
            do_rollback
            ;;
        use-tachyon)
            check_openwrt_25 || exit 1
            detect_board_and_resources
            inspect_environment
            run_use_tachyon
            ;;
        dry-run|migrate)
            run_migration
            ;;
    esac
}

main "$@"
