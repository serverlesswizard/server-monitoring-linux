#!/bin/bash

ALERT_EMAIL="vishal.anand@xxxxx.com"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

# ─── Log file ─────────────────────────────────────────────
if [ -f "/var/log/auth.log" ] && [ -s "/var/log/auth.log" ]; then
    LOG_FILE="/var/log/auth.log"
    USE_JOURNALD=false
elif journalctl -u ssh --no-pager -n 1 &>/dev/null; then
    LOG_FILE=""
    USE_JOURNALD=true
else
    LOG_FILE="/var/log/auth.log"
    USE_JOURNALD=false
fi

echo "Using log: ${LOG_FILE:-journald}"

# ─── Helper: grep auth logs with optional time window ─────
auth_grep() {
    local PATTERN=$1
    local LINES=${2:-9999999}
    local MINUTES=${3:-0}

    if [ "$USE_JOURNALD" = true ]; then
        if [ "$MINUTES" -gt 0 ]; then
            journalctl -u ssh --no-pager --since "$MINUTES minutes ago" 2>/dev/null | grep "$PATTERN" | tail -n "$LINES"
        else
            journalctl -u ssh --no-pager -n 50000 2>/dev/null | grep "$PATTERN" | tail -n "$LINES"
        fi
    else
        if [ "$MINUTES" -gt 0 ]; then
            local SINCE
            SINCE=$(date -d "$MINUTES minutes ago" "+%b %e %H:%M" 2>/dev/null | sed 's/  / /')
            awk -v since="$SINCE" '{
                ts = substr($0, 1, 15)
                if (ts >= since) print
            }' "$LOG_FILE" 2>/dev/null | grep "$PATTERN" | tail -n "$LINES"
        else
            grep "$PATTERN" "$LOG_FILE" 2>/dev/null | tail -n "$LINES"
        fi
    fi
}

# ─── Send alert ───────────────────────────────────────────
send_alert() {
    local SUBJECT=$1
    local MESSAGE=$2
    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

# ─── Extract source IP from auth.log line ─────────────────
extract_ips() {
    grep -oP '(?<=from )[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+'
}

# ════════════════════════════════════════════════════════════
#  1. FAILED SSH LOGINS
# ════════════════════════════════════════════════════════════
FAILED_SSH=$(auth_grep "Failed password" 20)
FAILED_SSH_RECENT=$(auth_grep "Failed password" 9999999 60)

if [ -n "$FAILED_SSH" ]; then

    FAILED_COUNT=$(auth_grep "Failed password" | wc -l)
    FAILED_COUNT_RECENT=$(echo "$FAILED_SSH_RECENT" | grep -c "Failed password" 2>/dev/null || echo 0)

    FAILED_IPS=$(auth_grep "Failed password" | \
        extract_ips | \
        sort | uniq -c | sort -rn | head -10)

    FAILED_IPS_RECENT=$(echo "$FAILED_SSH_RECENT" | \
        extract_ips | \
        sort | uniq -c | sort -rn | head -10)

    MESSAGE="
========================================
  FAILED SSH LOGIN ALERT
========================================
Host          : $HOST
Time          : $TIMESTAMP
Total Attempts: $FAILED_COUNT (all time)
Recent (1hr)  : $FAILED_COUNT_RECENT
Log Source    : ${LOG_FILE:-journald}

----------------------------------------
  Top Attacking IPs (Last 1 Hour)
----------------------------------------
${FAILED_IPS_RECENT:-None in last hour}

----------------------------------------
  Top Attacking IPs (All Time)
----------------------------------------
$FAILED_IPS

----------------------------------------
  Last 20 Failed Attempts
----------------------------------------
$FAILED_SSH

========================================"

    send_alert "[SECURITY] Failed SSH Logins on $HOST" "$MESSAGE"
    echo "Alert sent: Failed SSH logins"
else
    echo "OK: No failed SSH logins found"
fi

# ════════════════════════════════════════════════════════════
#  2. ROOT LOGIN DETECTION
# ════════════════════════════════════════════════════════════
ROOT_LOGIN=$(auth_grep "session opened for user root" 5)
ROOT_SSH=$(auth_grep "Accepted.*root" 5)

if [ -n "$ROOT_LOGIN" ] || [ -n "$ROOT_SSH" ]; then

    MESSAGE="
========================================
  ROOT LOGIN ALERT
========================================
Host     : $HOST
Time     : $TIMESTAMP

----------------------------------------
  Root Session Opens
----------------------------------------
${ROOT_LOGIN:-None detected}

----------------------------------------
  Root SSH Accepted Logins
----------------------------------------
${ROOT_SSH:-None detected}

========================================"

    send_alert "[SECURITY] Root Login Detected on $HOST" "$MESSAGE"
    echo "Alert sent: Root login detected"
else
    echo "OK: No root logins detected"
fi

# ════════════════════════════════════════════════════════════
#  3. SUDO USAGE
# ════════════════════════════════════════════════════════════
if [ "$USE_JOURNALD" = true ]; then
    SUDO_USAGE=$(journalctl --no-pager -n 10 2>/dev/null | grep "sudo" | tail -n 10)
    SUDO_USERS=$(journalctl --no-pager -n 50000 2>/dev/null | grep "sudo" | grep "COMMAND" | \
        awk '{print $6}' | sort | uniq -c | sort -rn)
else
    SUDO_USAGE=$(grep "sudo" "$LOG_FILE" 2>/dev/null | tail -n 10)
    SUDO_USERS=$(grep "sudo" "$LOG_FILE" 2>/dev/null | grep "COMMAND" | \
        awk '{print $6}' | sort | uniq -c | sort -rn)
fi

if [ -n "$SUDO_USAGE" ]; then

    MESSAGE="
========================================
  SUDO USAGE ALERT
========================================
Host     : $HOST
Time     : $TIMESTAMP

----------------------------------------
  Sudo Users Summary
----------------------------------------
${SUDO_USERS:-No user summary available}

----------------------------------------
  Last 10 Sudo Commands
----------------------------------------
$SUDO_USAGE

========================================"

    send_alert "[SECURITY] Sudo Usage Detected on $HOST" "$MESSAGE"
    echo "Alert sent: Sudo usage detected"
else
    echo "OK: No sudo usage detected"
fi

echo "Security check complete on $HOST at $TIMESTAMP"