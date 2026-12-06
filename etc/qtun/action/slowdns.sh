#!/bin/sh
# /etc/qtun/action/slowdns.sh
# q-slows + Q-SSH-WORKER + Mihomo launcher (optimized for logs.sh auto-trim)

set -u

BASE="/etc/qtun"
RUN="$BASE/run"
TMP_DIR="/tmp/qtun"

# Core binaries
SLOWDNS_BIN="$BASE/core/q-slows"
QSSH_BIN="$BASE/core/Q-SSH-WORKER"
CLASH_BIN="$BASE/core/clash"

get_mode() {
    local m
    m="$(uci -q get qtun.main.slowdns_mode)"
    case "$m" in
        qssh|vmess|vless) echo "$m" ;;
        *) echo "qssh" ;;
    esac
}

SUB_MODE="$(get_mode)"

# Configs
SRC_CFG="$BASE/config/slowdns/slowdns-${SUB_MODE}.json"
DST_SLOW="$TMP_DIR/slowdns.json"
DST_ACC="$TMP_DIR/slowdns-${SUB_MODE}.json"

CLASH_DIR="$BASE/config/clash"
CLASH_CFG="$CLASH_DIR/slowdns.yaml"

# PID files
SLOWDNS_PID="$RUN/slowdns.pid"
QSSH_PID="$RUN/q-ssh.pid"
CLASH_PID="$RUN/clash.pid"

# Logs
SLOWDNS_LOG="$RUN/slowdns.log"
QSSH_LOG="$RUN/q-ssh.log"
CLASH_LOG="$RUN/clash.log"

mkdir -p "$RUN" "$TMP_DIR"

log() {
    /etc/qtun/action/logs.sh process "$1"
}

rotate_log() {
    [ -n "${1:-}" ] && /etc/qtun/action/logs.sh rotate "$1"
}

is_running() {
    [ -f "$1" ] || return 1
    PID="$(cat "$1" 2>/dev/null)"
    [ -n "$PID" ] && kill -0 "$PID" 2>/dev/null
}

kill_pid_file() {
    FILE="$1"

    [ -f "$FILE" ] || return 0

    while read -r pid; do
        [ -n "$pid" ] && kill "$pid" 2>/dev/null
    done < "$FILE"

    rm -f "$FILE"
}

auto_rotate_pid_log() {
    PID_FILE="$1"
    LOG_FILE="$2"

    (
        while true; do
            [ -f "$PID_FILE" ] || break

            PID="$(cat "$PID_FILE" 2>/dev/null)"

            [ -n "$PID" ] || break

            if ! kill -0 "$PID" 2>/dev/null; then
                break
            fi

            rotate_log "$LOG_FILE"

            sleep 10
        done
    ) &
}

stop_existing() {
    rotate_log "$SLOWDNS_LOG"
    rotate_log "$QSSH_LOG"
    rotate_log "$CLASH_LOG"

    if [ -f "$SLOWDNS_PID" ]; then
        kill_pid_file "$SLOWDNS_PID"
        log "Stopped old q-slows"
    fi

    if [ -f "$QSSH_PID" ]; then
        kill_pid_file "$QSSH_PID"
        log "Stopped old Q-SSH-WORKER"
    fi

    if [ -f "$CLASH_PID" ]; then
        kill_pid_file "$CLASH_PID"
        log "Stopped old Clash"
    fi

    killall -9 q-slows Q-SSH-WORKER clash mihomo 2>/dev/null

    rm -f "$DST_SLOW" "$TMP_DIR"/slowdns-*.json

    sleep 2
}

prepare_config() {
    if [ ! -f "$SRC_CFG" ]; then
        log "SlowDNS config not found: $SRC_CFG"
        return 1
    fi

    SRC_CFG="$SRC_CFG" DST_SLOW="$DST_SLOW" DST_ACC="$DST_ACC" lua -e '
        local src = os.getenv("SRC_CFG")
        local dst_slow = os.getenv("DST_SLOW")
        local dst_qssh = os.getenv("DST_ACC")
        local jsonc = require "luci.jsonc"
        local fs = require "nixio.fs"

        local raw = fs.readfile(src)
        if not raw then os.exit(1) end

        local d = jsonc.parse(raw)
        if not d or type(d.slowdns) ~= "table" or type(d.account) ~= "table" then
            os.exit(2)
        end

        if not d.slowdns.ns or d.slowdns.ns == "" or not d.slowdns.pubkey or d.slowdns.pubkey == "" then
            os.exit(3)
        end

        local res = d.slowdns.resolver
        if not res or res == "" or res == "auto" then
            local resolv = fs.readfile("/tmp/resolv.conf.d/resolv.conf.auto") or ""
            local wan_dns = nil
            for ip in resolv:gmatch("nameserver%s+(%d+%.%d+%.%d+%.%d+)") do
                if not ip:match("^127%.") then
                    wan_dns = ip
                    break
                end
            end
            d.slowdns.resolver = wan_dns or "127.0.0.1"
        end

        fs.writefile(dst_slow, jsonc.stringify(d.slowdns, true):gsub("\\/", "/"))
        fs.writefile(dst_qssh, jsonc.stringify(d.account, true):gsub("\\/", "/"))
    '

    if [ $? -ne 0 ]; then
        log "Failed to parse SlowDNS JSON config: $SRC_CFG"
        return 1
    fi

    return 0
}

get_listen_host_port() {
    DST_SLOW="$DST_SLOW" lua -e '
        local cfg_path = os.getenv("DST_SLOW")
        local jsonc = require "luci.jsonc"
        local fs = require "nixio.fs"
        local d = jsonc.parse(fs.readfile(cfg_path) or "") or {}
        local listen = d.listen or "127.0.0.1:7000"
        local h, p = listen:match("^(.-):(%d+)$")
        print((h or "127.0.0.1") .. " " .. (p or "7000"))
    '
}

start_slowdns() {
    log "Starting q-slows (mode: $SUB_MODE)..."

    if [ ! -x "$SLOWDNS_BIN" ]; then
        log "q-slows binary not found: $SLOWDNS_BIN"
        return 1
    fi

    prepare_config || return 1

    : > "$SLOWDNS_LOG"

    GOMEMLIMIT=20MiB GOGC=50 "$SLOWDNS_BIN" -c "$DST_SLOW" > "$SLOWDNS_LOG" 2>&1 &
    PID=$!
    echo "$PID" > "$SLOWDNS_PID"

    auto_rotate_pid_log "$SLOWDNS_PID" "$SLOWDNS_LOG"

    set -- $(get_listen_host_port)
    LISTEN_HOST="$1"
    LISTEN_PORT="$2"

	READY=0
    for t in $(busybox seq 1 15); do
        sleep 1

        if ! kill -0 "$PID" 2>/dev/null; then
            log "q-slows died during handshake"
            [ -f "$SLOWDNS_LOG" ] && log "Last Log: $(tail -n 20 "$SLOWDNS_LOG")"
            rm -f "$SLOWDNS_PID"
            return 1
        fi

        if grep -q "SlowDNS session up" "$SLOWDNS_LOG" 2>/dev/null && \
           netstat -tunlp 2>/dev/null | grep -q "$LISTEN_HOST:$LISTEN_PORT"; then
            READY=1
            break
        fi
    done

    if [ "$READY" -eq 1 ]; then
        log "q-slows started on $LISTEN_HOST:$LISTEN_PORT (PID $PID)"
        return 0
    fi

    log "q-slows failed to establish session, aborting client"
    [ -f "$SLOWDNS_LOG" ] && log "Last Log: $(tail -n 20 "$SLOWDNS_LOG")"
    kill "$PID" 2>/dev/null
    rm -f "$SLOWDNS_PID"
    return 1
}

start_qssh() {
    log "Starting Q-SSH-WORKER..."

    if [ ! -x "$QSSH_BIN" ]; then
        log "Q-SSH-WORKER binary not found: $QSSH_BIN"
        return 1
    fi

    if ! is_running "$SLOWDNS_PID"; then
        log "Q-SSH-WORKER aborted: q-slows is not running"
        return 1
    fi

    : > "$QSSH_LOG"

    GOMEMLIMIT=20MiB GOGC=50 "$QSSH_BIN" --dial "$DST_ACC" > "$QSSH_LOG" 2>&1 &
    PID=$!
    echo "$PID" > "$QSSH_PID"

    auto_rotate_pid_log "$QSSH_PID" "$QSSH_LOG"

    READY=0
    for t in $(busybox seq 1 45); do
        sleep 1

        if ! kill -0 "$PID" 2>/dev/null; then
            log "Q-SSH-WORKER died during connection"
            [ -f "$QSSH_LOG" ] && log "Last Log: $(tail -n 20 "$QSSH_LOG")"
            rm -f "$QSSH_PID"
            return 1
        fi

        if netstat -tunlp 2>/dev/null | grep -q "127.0.0.1:1080"; then
            READY=1
            break
        fi
    done

    if [ "$READY" -eq 1 ]; then
        log "Q-SSH-WORKER started on 127.0.0.1:1080 (PID $PID)"
        return 0
    fi

    log "Q-SSH-WORKER failed to bind 127.0.0.1:1080 after 45s"
    [ -f "$QSSH_LOG" ] && log "Last Log: $(tail -n 20 "$QSSH_LOG")"
    kill "$PID" 2>/dev/null
    rm -f "$QSSH_PID"
    return 1
}

start_client() {
    case "$SUB_MODE" in
        qssh)
            start_qssh || return 1
            ;;
        vmess|vless)
            log "Protocol $SUB_MODE is not implemented yet"
            return 1
            ;;
    esac
}

start_clash() {
    log "Starting Clash..."

    if [ ! -x "$CLASH_BIN" ]; then
        log "Clash binary not found: $CLASH_BIN"
        return 1
    fi

    if [ ! -f "$CLASH_CFG" ]; then
        log "Clash config not found: $CLASH_CFG"
        return 1
    fi

    : > "$CLASH_LOG"

    "$CLASH_BIN" -d "$CLASH_DIR" -f "$CLASH_CFG" > "$CLASH_LOG" 2>&1 &

    echo "$!" > "$CLASH_PID"

    auto_rotate_pid_log "$CLASH_PID" "$CLASH_LOG"

    sleep 3

    if is_running "$CLASH_PID"; then
        log "Clash started (PID $(cat "$CLASH_PID"))"
        return 0
    fi

    log "Clash failed"
    [ -f "$CLASH_LOG" ] && log "Last Log: $(tail -n 20 "$CLASH_LOG")"

    return 1
}

check_ports() {
    log "Checking active listeners..."
    netstat -lntp 2>/dev/null | grep -E '127.0.0.1:(7000|1080|7890|7892|9090)'
}

status_stack() {
    rotate_log "$SLOWDNS_LOG"
    rotate_log "$QSSH_LOG"
    rotate_log "$CLASH_LOG"

    is_running "$SLOWDNS_PID" && log "q-slows: RUNNING" || log "q-slows: STOPPED"
    is_running "$QSSH_PID" && log "Q-SSH-WORKER: RUNNING" || log "Q-SSH-WORKER: STOPPED"
    is_running "$CLASH_PID" && log "Mihomo: RUNNING" || log "Mihomo: STOPPED"

    check_ports
}

main() {
    log "Initializing SlowDNS stack ($SUB_MODE)..."

    stop_existing

    if ! start_slowdns; then
        stop_existing
        exit 1
    fi

    sleep 1

    if ! start_client; then
        stop_existing
        exit 1
    fi

    sleep 1

    if ! start_clash; then
        stop_existing
        exit 1
    fi

    check_ports

    log "SlowDNS stack started successfully"
    log "Use routing.sh to redirect traffic"
}

case "${1:-}" in
    start)
        main
        ;;
    stop)
        stop_existing
        log "SlowDNS stack stopped"
        ;;
    restart)
        stop_existing
        sleep 2
        main
        ;;
    status)
        status_stack
        ;;
    *)
        echo "Usage: $0 {start|stop|restart|status}"
        exit 1
        ;;
esac