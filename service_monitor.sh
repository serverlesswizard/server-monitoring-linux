#!/bin/bash
# ============================================================
#  Unified Service & App Log Monitor — Single Summary Email
#  Auto-discovers all meaningful services, checks status,
#  scans logs, then sends ONE consolidated email at the end.
#  Platform: Ubuntu / systemd
# ============================================================

ALERT_EMAIL="vishal.anand@xxxx.com"
NUM_LINES=50
STATE_DIR="/root/monitoring-scripts/state"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

ERROR_PATTERN="error|failed|critical|fatal|exception|refused|warning|denied|timeout|panic"

# ─── Well-known log file locations ───────────────────────
declare -A KNOWN_LOGS
KNOWN_LOGS["nginx"]="/var/log/nginx/error.log"
KNOWN_LOGS["apache2"]="/var/log/apache2/error.log"
KNOWN_LOGS["httpd"]="/var/log/httpd/error_log"
KNOWN_LOGS["mysql"]="/var/log/mysql/error.log"
KNOWN_LOGS["mysqld"]="/var/log/mysql/error.log"
KNOWN_LOGS["mariadb"]="/var/log/mysql/error.log"
KNOWN_LOGS["mongod"]="/var/log/mongodb/mongod.log"
KNOWN_LOGS["postgresql"]="/var/log/postgresql/postgresql-*.log"
KNOWN_LOGS["redis"]="/var/log/redis/redis-server.log"
KNOWN_LOGS["redis-server"]="/var/log/redis/redis-server.log"
KNOWN_LOGS["asterisk"]="/var/log/asterisk/full"
KNOWN_LOGS["zabbix-agent"]="/var/log/zabbix/zabbix_agentd.log"
KNOWN_LOGS["zabbix-server"]="/var/log/zabbix/zabbix_server.log"
KNOWN_LOGS["fail2ban"]="/var/log/fail2ban.log"
KNOWN_LOGS["ufw"]="/var/log/ufw.log"
KNOWN_LOGS["docker"]="/var/log/docker.log"
KNOWN_LOGS["php8.1-fpm"]="/var/log/php8.1-fpm.log"
KNOWN_LOGS["php8.2-fpm"]="/var/log/php8.2-fpm.log"
KNOWN_LOGS["php7.4-fpm"]="/var/log/php7.4-fpm.log"
KNOWN_LOGS["rabbitmq-server"]="/var/log/rabbitmq/rabbit@$(hostname).log"
KNOWN_LOGS["elasticsearch"]="/var/log/elasticsearch/elasticsearch.log"
KNOWN_LOGS["kibana"]="/var/log/kibana/kibana.log"
KNOWN_LOGS["postfix"]="/var/log/mail.log"
KNOWN_LOGS["dovecot"]="/var/log/mail.log"
KNOWN_LOGS["vsftpd"]="/var/log/vsftpd.log"
KNOWN_LOGS["samba"]="/var/log/samba/log.smbd"
KNOWN_LOGS["openvpn"]="/var/log/openvpn.log"
KNOWN_LOGS["haproxy"]="/var/log/haproxy.log"

# ─── Noise filter ────────────────────────────────────────
SKIP_PATTERNS=(
    "^getty@"
    "^user@"
    "^session-"
    "^systemd-"
    "^dbus$"
    "^dbus-"
    "^accounts-daemon"
    "^acpid"
    "^atd"
    "^blk-availability"
    "^console-setup"
    "^cloud-"
    "^colord"
    "^cpufrequtils"
    "^cryptdisks"
    "^dconf"
    "^dm-event"
    "^e2scrub"
    "^finalrd"
    "^fwupd"
    "^gdm"
    "^grub"
    "^irqbalance"
    "^iscsid"
    "^keyboard-setup"
    "^kmod"
    "^lightdm"
    "^lvm2"
    "^lxcfs"
    "^mdadm"
    "^ModemManager"
    "^motd"
    "^multipathd"
    "^netplan"
    "^networkd-dispatcher"
    "^NetworkManager"
    "^nfs-"
    "^open-iscsi"
    "^packagekit"
    "^plymouth"
    "^polkit"
    "^power-profiles"
    "^pppd-dns"
    "^rsync"
    "^rtkit"
    "^setvtrgb"
    "^snapd"
    "^speech-dispatcher"
    "^thermald"
    "^ua-"
    "^ubuntu-"
    "^udisks2"
    "^unattended-upgrades"
    "^upower"
    "^ureadahead"
    "^wpa_supplicant"
    "^x11"
    "^xdg"
)

mkdir -p "$STATE_DIR"

# ─── Accumulators ────────────────────────────────────────
SERVICES_OK=()
SERVICES_DOWN=()
SERVICES_WITH_ERRORS=()
BODY_DOWN=""
BODY_ERRORS=""

# ─── Helpers ─────────────────────────────────────────────
send_mail() {
    local SUBJECT=$1
    local MESSAGE=$2
    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

should_skip() {
    local SVC=$1
    for PATTERN in "${SKIP_PATTERNS[@]}"; do
        [[ "$SVC" =~ $PATTERN ]] && return 0
    done
    return 1
}

discover_services() {
    systemctl list-units --type=service --no-pager --no-legend \
        --state=loaded 2>/dev/null \
    | awk '{print $1}' \
    | sed 's/\.service$//' \
    | sort -u
}

# ─── Check service status ────────────────────────────────
check_service() {
    local SVC=$1
    local LOG_FILE=$2

    local STATUS
    STATUS=$(systemctl is-active "$SVC" 2>/dev/null)

    if [ "$STATUS" != "active" ]; then
        SERVICES_DOWN+=("$SVC")
        echo "  DOWN: $SVC ($STATUS)"

        local JOURNAL_LOGS ERROR_LOGS FILE_LOGS=""
        JOURNAL_LOGS=$(journalctl -u "$SVC" -n 30 --no-pager --since "1 hour ago" 2>/dev/null)
        ERROR_LOGS=$(journalctl -u "$SVC" -p err --no-pager -n 20 2>/dev/null)

        if [ -n "$LOG_FILE" ] && [ -f "$LOG_FILE" ]; then
            FILE_LOGS=$(tail -n 20 "$LOG_FILE")
            [ "$SVC" = "asterisk" ] && \
                ERROR_LOGS=$(grep -iE "error|fail|critical|warning" "$LOG_FILE" | tail -n 20)
        fi

        local FILE_SECTION=""
        [ -n "$FILE_LOGS" ] && FILE_SECTION="
  Last 20 Lines from Log File ($LOG_FILE)
- - - - - - - - - - - - - - - - - - - - -
$FILE_LOGS
"
        BODY_DOWN+="
........................................
  SERVICE : $SVC
  STATUS  : $STATUS
........................................

  Last 30 Journal Lines
- - - - - - - - - - - - - - - - - - - - -
${JOURNAL_LOGS:-No journal logs found}

  Recent Errors from Journal
- - - - - - - - - - - - - - - - - - - - -
${ERROR_LOGS:-No error logs found}
$FILE_SECTION"

        return 1
    else
        SERVICES_OK+=("$SVC")
        echo "  OK: $SVC"
        return 0
    fi
}

# ─── Scan log file for new errors ────────────────────────
scan_log() {
    local SVC=$1
    local FILE=$2
    local STATE_FILE="$STATE_DIR/${SVC}.lastline"

    [ -z "$FILE" ] && return

    FILE=$(ls $FILE 2>/dev/null | tail -n 1)
    [ -z "$FILE" ] || [ ! -f "$FILE" ] && return

    local LAST_LINE=0
    [ -f "$STATE_FILE" ] && LAST_LINE=$(cat "$STATE_FILE")

    local TOTAL_LINES
    TOTAL_LINES=$(wc -l < "$FILE")

    if [ "$TOTAL_LINES" -le "$LAST_LINE" ]; then
        echo "  OK: $SVC — no new log lines"
        echo "$TOTAL_LINES" > "$STATE_FILE"
        return
    fi

    local NEW_LINES=$(( TOTAL_LINES - LAST_LINE ))
    [ "$NEW_LINES" -gt "$NUM_LINES" ] && NEW_LINES=$NUM_LINES

    local RAW_ERRORS
    RAW_ERRORS=$(tail -n "$NEW_LINES" "$FILE" | grep -iE "$ERROR_PATTERN")

    if [ -z "$RAW_ERRORS" ]; then
        echo "  OK: $SVC — no errors in last $NEW_LINES new lines"
        echo "$TOTAL_LINES" > "$STATE_FILE"
        return
    fi

    local ERROR_COUNT CRITICAL_COUNT ERROR_ONLY WARNING_COUNT FAILED_COUNT
    ERROR_COUNT=$(echo "$RAW_ERRORS"    | wc -l)
    CRITICAL_COUNT=$(echo "$RAW_ERRORS" | grep -icE "critical|fatal|panic")
    ERROR_ONLY=$(echo "$RAW_ERRORS"     | grep -icE "error")
    WARNING_COUNT=$(echo "$RAW_ERRORS"  | grep -icE "warning")
    FAILED_COUNT=$(echo "$RAW_ERRORS"   | grep -icE "failed|refused|denied")

    local ERROR_TABLE
    ERROR_TABLE=$(echo "$RAW_ERRORS" | awk '{
        if ($0 ~ /critical|fatal|panic/i) type="CRITICAL"
        else if ($0 ~ /error/i)           type="ERROR"
        else if ($0 ~ /warning/i)         type="WARNING"
        else                              type="INFO"
        printf "| %-10s | %-60s |\n", type, substr($0, 1, 60)
    }')

    SERVICES_WITH_ERRORS+=("$SVC ($ERROR_COUNT errors)")
    echo "  ERRORS: $SVC — $ERROR_COUNT in last $NEW_LINES lines"

    BODY_ERRORS+="
........................................
  SERVICE  : $SVC
  LOG FILE : $FILE
  SCANNED  : last $NEW_LINES new lines
........................................

  Summary
- - - - - - - - - - - - - - - - - - - - -
  TOTAL    : $ERROR_COUNT
  CRITICAL : $CRITICAL_COUNT
  ERROR    : $ERROR_ONLY
  WARNING  : $WARNING_COUNT
  FAILED   : $FAILED_COUNT

  Breakdown
- - - - - - - - - - - - - - - - - - - - -
+------------+----------------------------------------------------------------+
| TYPE       | LOG LINE                                                       |
+------------+----------------------------------------------------------------+
$ERROR_TABLE
+------------+----------------------------------------------------------------+

  Full Error Lines
- - - - - - - - - - - - - - - - - - - - -
$RAW_ERRORS
"

    echo "$TOTAL_LINES" > "$STATE_FILE"
}

# ─── Main ────────────────────────────────────────────────
echo "Running unified monitor on $HOST at $TIMESTAMP"
echo "=================================="

DISCOVERED=()
while IFS= read -r SVC; do
    should_skip "$SVC" && continue
    DISCOVERED+=("$SVC")
done < <(discover_services)

echo "Discovered ${#DISCOVERED[@]} services — checking..."
echo "----------------------------------"

for SVC in "${DISCOVERED[@]}"; do
    LOG_FILE="${KNOWN_LOGS[$SVC]:-}"
    echo "[ $SVC ]"
    if check_service "$SVC" "$LOG_FILE"; then
        scan_log "$SVC" "$LOG_FILE"
    fi
done

echo "----------------------------------"
echo "All checks done. Building summary email..."

# ─── Build subject line ──────────────────────────────────
if [ ${#SERVICES_DOWN[@]} -gt 0 ] && [ ${#SERVICES_WITH_ERRORS[@]} -gt 0 ]; then
    SUBJECT="[CRITICAL] ${#SERVICES_DOWN[@]} DOWN + ${#SERVICES_WITH_ERRORS[@]} errors on $HOST"
elif [ ${#SERVICES_DOWN[@]} -gt 0 ]; then
    SUBJECT="[CRITICAL] ${#SERVICES_DOWN[@]} service(s) DOWN on $HOST"
elif [ ${#SERVICES_WITH_ERRORS[@]} -gt 0 ]; then
    SUBJECT="[ALERT] ${#SERVICES_WITH_ERRORS[@]} service(s) with log errors on $HOST"
else
    SUBJECT="[OK] All services healthy on $HOST"
fi

# ─── Build status overview ───────────────────────────────
STATUS_TABLE=""
for SVC in "${SERVICES_OK[@]}";   do STATUS_TABLE+="  [  OK  ]  $SVC\n"; done
for SVC in "${SERVICES_DOWN[@]}"; do STATUS_TABLE+="  [ DOWN ]  $SVC\n"; done
for E   in "${SERVICES_WITH_ERRORS[@]}"; do STATUS_TABLE+="  [ WARN ]  $E\n"; done

# ─── Assemble full email ─────────────────────────────────
S="========================================"
s="----------------------------------------"

EMAIL_BODY="$S
  SERVER MONITOR REPORT
$S
  Host       : $HOST
  Time       : $TIMESTAMP
  Monitored  : ${#DISCOVERED[@]} services
  Healthy    : ${#SERVICES_OK[@]}
  Down       : ${#SERVICES_DOWN[@]}
  Log Errors : ${#SERVICES_WITH_ERRORS[@]}
$S

$s
  STATUS OVERVIEW
$s
$(printf "$STATUS_TABLE")"

if [ -n "$BODY_DOWN" ]; then
EMAIL_BODY+="

$S
  DOWNED SERVICES — DETAILS
$S
$BODY_DOWN"
fi

if [ -n "$BODY_ERRORS" ]; then
EMAIL_BODY+="
$S
  LOG ERRORS — DETAILS
$S
$BODY_ERRORS"
fi

EMAIL_BODY+="
$S"

send_mail "$SUBJECT" "$EMAIL_BODY"
echo "Summary email sent: $SUBJECT"
echo "=================================="
echo "Monitor complete at $(date '+%Y-%m-%d %H:%M:%S')"