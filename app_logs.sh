#!/bin/bash
# ============================================================
#  App Log Monitor — Separate Email Per App
#  Checks Nginx, MySQL, MongoDB, Zabbix Agent:
#    • Service status + process info
#    • Log file stats (size, last modified)
#    • New error detection with deduped top-offenders
#    • First / last occurrence timestamps per error window
#    • One focused email per app that has issues
#  Platform: Ubuntu / systemd
# ============================================================

ALERT_EMAIL="vishal.anand@xxxx.com"
NUM_LINES=50
STATE_DIR="/root/monitoring-scripts/state"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

ERROR_PATTERN="error|failed|critical|fatal|exception|refused|warning|denied|timeout|panic"

# ─── Apps: display name → systemd service name ───────────
declare -A SVC_NAME
SVC_NAME["nginx"]="nginx"
SVC_NAME["mysql"]="mysql"
SVC_NAME["mongodb"]="mongod"
SVC_NAME["zabbix-agent"]="zabbix-agent"

# ─── Apps: display name → log file path ──────────────────
declare -A LOGS
LOGS["nginx"]="/var/log/nginx/error.log"
LOGS["mysql"]="/var/log/mysql/error.log"
LOGS["mongodb"]="/var/log/mongodb/mongod.log"
LOGS["zabbix-agent"]="/var/log/zabbix/zabbix_agentd.log"

# Consistent ordering across all runs
APP_ORDER=("nginx" "mysql" "mongodb" "zabbix-agent")

mkdir -p "$STATE_DIR"

S="========================================"
s="----------------------------------------"

# ─── Mail helper ─────────────────────────────────────────
send_mail() {
    local SUBJECT=$1
    local MESSAGE=$2
    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

# ─── Gather process info for a running service ───────────
get_process_info() {
    local SVC=$1
    local PID UPTIME CPU MEM

    PID=$(systemctl show -p MainPID --value "$SVC" 2>/dev/null)

    if [ -n "$PID" ] && [ "$PID" != "0" ] && [ -f "/proc/$PID/stat" ]; then
        local START_TICKS HZ NOW_SECS UPTIME_SECS D H M
        START_TICKS=$(awk '{print $22}' /proc/$PID/stat 2>/dev/null)
        HZ=$(getconf CLK_TCK 2>/dev/null || echo 100)
        NOW_SECS=$(awk '{print int($1)}' /proc/uptime 2>/dev/null)
        UPTIME_SECS=$(( NOW_SECS - START_TICKS / HZ ))
        D=$(( UPTIME_SECS / 86400 ))
        H=$(( (UPTIME_SECS % 86400) / 3600 ))
        M=$(( (UPTIME_SECS % 3600) / 60 ))
        UPTIME="${D}d ${H}h ${M}m"
        CPU=$(ps -p "$PID" -o %cpu= 2>/dev/null | tr -d ' ')
        MEM=$(ps -p "$PID" -o %mem= 2>/dev/null | tr -d ' ')
        CPU="${CPU:-(N/A)}"
        MEM="${MEM:-(N/A)}"
    else
        PID="N/A"; UPTIME="N/A"; CPU="N/A"; MEM="N/A"
    fi

    echo "PID:$PID UPTIME:$UPTIME CPU:${CPU}% MEM:${MEM}%"
}

# ─── Get log file metadata ────────────────────────────────
get_log_meta() {
    local FILE=$1
    local SIZE MODIFIED
    if [ -f "$FILE" ]; then
        SIZE=$(du -sh "$FILE" 2>/dev/null | cut -f1)
        MODIFIED=$(stat -c "%y" "$FILE" 2>/dev/null | cut -d'.' -f1)
    else
        SIZE="N/A"; MODIFIED="N/A"
    fi
    echo "SIZE:$SIZE MODIFIED:$MODIFIED"
}

# ─── Check service status — sends its own email if down ──
check_service() {
    local NAME=$1
    local SVC="${SVC_NAME[$NAME]}"
    local LOG_FILE="${LOGS[$NAME]}"

    local STATUS
    STATUS=$(systemctl is-active "$SVC" 2>/dev/null)

    if [ "$STATUS" != "active" ]; then
        echo "  DOWN: $NAME ($STATUS)"

        local JOURNAL_LOGS ERROR_LOGS FILE_LOGS="" FILE_SECTION=""
        JOURNAL_LOGS=$(journalctl -u "$SVC" -n 30 --no-pager --since "1 hour ago" 2>/dev/null)
        ERROR_LOGS=$(journalctl -u "$SVC" -p err --no-pager -n 20 2>/dev/null)

        if [ -f "$LOG_FILE" ]; then
            FILE_LOGS=$(tail -n 20 "$LOG_FILE")
            FILE_SECTION="
$s
  Last 20 Lines from Log File ($LOG_FILE)
$s
$FILE_LOGS
"
        fi

        local BODY="$S
  APP DOWN ALERT
$S
  Host     : $HOST
  Time     : $TIMESTAMP
  App      : $NAME
  Service  : $SVC
  Status   : $STATUS
$S

$s
  Last 30 Journal Lines
$s
${JOURNAL_LOGS:-No journal logs found}

$s
  Recent Errors from Journal
$s
${ERROR_LOGS:-No error logs found}
$FILE_SECTION
$S"

        send_mail "[CRITICAL] App DOWN: $NAME on $HOST" "$BODY"
        echo "  Email sent: $NAME DOWN alert"
        return 1
    fi

    echo "  OK: $NAME is running"
    return 0
}

# ─── Scan log for new errors — sends its own email if any ─
scan_log() {
    local NAME=$1
    local FILE="${LOGS[$NAME]}"
    local SVC="${SVC_NAME[$NAME]}"
    local STATE_FILE="$STATE_DIR/${NAME}.lastline"

    if [ -z "$FILE" ] || [ ! -f "$FILE" ]; then
        echo "  SKIP: $NAME — log file not found ($FILE)"
        return
    fi

    # ── Process & log metadata ──
    local PROC_INFO LOG_META
    PROC_INFO=$(get_process_info "$SVC")
    LOG_META=$(get_log_meta "$FILE")

    local PID UPTIME CPU MEM LOG_SIZE LOG_MODIFIED
    PID=$(echo "$PROC_INFO"         | grep -oP 'PID:\K[^ ]+')
    UPTIME=$(echo "$PROC_INFO"      | grep -oP 'UPTIME:\K[^ ]+')
    CPU=$(echo "$PROC_INFO"         | grep -oP 'CPU:\K[^ ]+')
    MEM=$(echo "$PROC_INFO"         | grep -oP 'MEM:\K[^ ]+')
    LOG_SIZE=$(echo "$LOG_META"     | grep -oP 'SIZE:\K[^ ]+')
    LOG_MODIFIED=$(echo "$LOG_META" | grep -oP 'MODIFIED:\K.*')

    # ── Line tracking ──
    local LAST_LINE=0
    [ -f "$STATE_FILE" ] && LAST_LINE=$(cat "$STATE_FILE")

    local TOTAL_LINES
    TOTAL_LINES=$(wc -l < "$FILE")

    if [ "$TOTAL_LINES" -le "$LAST_LINE" ]; then
        echo "  OK: $NAME — no new log lines"
        echo "$TOTAL_LINES" > "$STATE_FILE"
        return
    fi

    local NEW_LINES=$(( TOTAL_LINES - LAST_LINE ))
    [ "$NEW_LINES" -gt "$NUM_LINES" ] && NEW_LINES=$NUM_LINES

    local RAW_ERRORS
    RAW_ERRORS=$(tail -n "$NEW_LINES" "$FILE" | grep -iE "$ERROR_PATTERN")

    if [ -z "$RAW_ERRORS" ]; then
        echo "  OK: $NAME — no errors in last $NEW_LINES new lines"
        echo "$TOTAL_LINES" > "$STATE_FILE"
        return
    fi

    # ── Error counts ──
    local ERROR_COUNT CRITICAL_COUNT ERROR_ONLY WARNING_COUNT FAILED_COUNT
    ERROR_COUNT=$(echo "$RAW_ERRORS"    | wc -l)
    CRITICAL_COUNT=$(echo "$RAW_ERRORS" | grep -icE "critical|fatal|panic")
    ERROR_ONLY=$(echo "$RAW_ERRORS"     | grep -icE "error")
    WARNING_COUNT=$(echo "$RAW_ERRORS"  | grep -icE "warning")
    FAILED_COUNT=$(echo "$RAW_ERRORS"   | grep -icE "failed|refused|denied")

    # ── First / last occurrence ──
    local FIRST_LINE LAST_LINE_ERR
    FIRST_LINE=$(echo "$RAW_ERRORS"    | head -n 1 | cut -c1-80)
    LAST_LINE_ERR=$(echo "$RAW_ERRORS" | tail -n 1 | cut -c1-80)

    # ── Top recurring errors (deduped, sorted by frequency) ──
    local TOP_ERRORS
    TOP_ERRORS=$(echo "$RAW_ERRORS" \
        | sed 's/[0-9]\{4\}-[0-9]\{2\}-[0-9]\{2\}T[0-9:\.+]*//g' \
        | sed 's/[0-9]\{4\}\/[0-9]\{2\}\/[0-9]\{2\} [0-9:]*//g' \
        | sed 's/\[.*\]//g' \
        | sed 's/pid=[0-9]* //g; s/:[0-9]*\b//g' \
        | sort | uniq -c | sort -rn | head -10 \
        | awk '{count=$1; $1=""; printf "  %4d x  %s\n", count, substr($0,2,90)}')

    # ── Per-type breakdown table ──
    local ERROR_TABLE
    ERROR_TABLE=$(echo "$RAW_ERRORS" | awk '{
        if ($0 ~ /critical|fatal|panic/i) type="CRITICAL"
        else if ($0 ~ /error/i)           type="ERROR"
        else if ($0 ~ /warning/i)         type="WARNING"
        else                              type="INFO"
        printf "  | %-10s | %-65s |\n", type, substr($0, 1, 65)
    }')

    echo "  ERRORS: $NAME — $ERROR_COUNT in last $NEW_LINES lines"

    # Subject escalates to CRITICAL if any critical/fatal/panic present
    local SUBJECT
    if [ "$CRITICAL_COUNT" -gt 0 ]; then
        SUBJECT="[CRITICAL] $CRITICAL_COUNT critical error(s) in $NAME on $HOST"
    else
        SUBJECT="[ALERT] $ERROR_COUNT log error(s) in $NAME on $HOST"
    fi

    local BODY="$S
  APP LOG ERROR ALERT
$S
  Host     : $HOST
  Time     : $TIMESTAMP
  App      : $NAME
  Service  : $SVC
  Log File : $FILE
  Scanned  : last $NEW_LINES new lines  (lines $LAST_LINE → $TOTAL_LINES)
$S

$s
  Process Info
$s
  PID      : $PID
  Uptime   : $UPTIME
  CPU      : $CPU
  Memory   : $MEM

$s
  Log File Info
$s
  Size     : $LOG_SIZE
  Modified : $LOG_MODIFIED

$s
  Error Summary
$s
  TOTAL    : $ERROR_COUNT
  CRITICAL : $CRITICAL_COUNT
  ERROR    : $ERROR_ONLY
  WARNING  : $WARNING_COUNT
  FAILED   : $FAILED_COUNT

$s
  Error Window
$s
  First    : $FIRST_LINE
  Last     : $LAST_LINE_ERR

$s
  Top Recurring Errors (deduped)
$s
${TOP_ERRORS:-  (no repeating patterns)}

$s
  Full Breakdown
$s
  +------------+-------------------------------------------------------------------+
  | TYPE       | LOG LINE                                                          |
  +------------+-------------------------------------------------------------------+
$ERROR_TABLE
  +------------+-------------------------------------------------------------------+

$s
  Raw Error Lines
$s
$RAW_ERRORS

$S"

    send_mail "$SUBJECT" "$BODY"
    echo "  Email sent: $NAME — $ERROR_COUNT errors"

    echo "$TOTAL_LINES" > "$STATE_FILE"
}

# ─── Main ────────────────────────────────────────────────
echo "Running app log monitor on $HOST at $TIMESTAMP"
echo "=================================="

for NAME in "${APP_ORDER[@]}"; do
    echo "[ $NAME ]"
    if check_service "$NAME"; then
        scan_log "$NAME"
    fi
    echo ""
done

echo "=================================="
echo "App log monitor complete at $(date '+%Y-%m-%d %H:%M:%S')"