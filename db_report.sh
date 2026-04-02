#!/bin/bash
# Monitors MySQL and MongoDB — service status, logs, failed auth, errors
# Optimized for Ubuntu

ALERT_EMAIL="vishal.anand@xxxx.com"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")
NUM_LINES=50
STATE_DIR="/root/monitoring-scripts/state"

mkdir -p "$STATE_DIR"

send_alert() {
    local SUBJECT=$1
    local MESSAGE=$2


    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

echo "Running DB monitor on $HOST at $TIMESTAMP"
echo "----------------------------------"

# ══════════════════════════════════════════════════════════
#   MYSQL
# ══════════════════════════════════════════════════════════

MYSQL_SERVICE="mysql"
MYSQL_LOG="/var/log/mysql/error.log"
MYSQL_STATE="$STATE_DIR/mysql.lastline"

echo "[MySQL] Checking service..."

if ! systemctl is-active --quiet "$MYSQL_SERVICE"; then

    MESSAGE="
========================================
  MYSQL SERVICE DOWN ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Service : $MYSQL_SERVICE
  Status  : MySQL is NOT running

----------------------------------------
  Last 50 Journal Logs
----------------------------------------
$(journalctl -u mysql -n 50 --no-pager 2>/dev/null)

----------------------------------------
  Last 20 Lines from Error Log
----------------------------------------
$(tail -n 20 "$MYSQL_LOG" 2>/dev/null || echo "Log file not found at $MYSQL_LOG")

========================================"

    send_alert "[CRITICAL] MySQL Service is DOWN on $HOST" "$MESSAGE"
    echo "[MySQL] CRITICAL: Service is DOWN — alert sent"

else
    echo "[MySQL] OK: Service is running"

    # ─── MySQL Status Report ──────────────────────────────
    MYSQL_STATUS=$(systemctl status "$MYSQL_SERVICE" --no-pager | head -20)
    DB_SIZE=$(du -sh /var/lib/mysql 2>/dev/null | awk '{print $1}')
    DB_CONNECTIONS=$(mysqladmin status 2>/dev/null | grep -oE "Threads: [0-9]+" | head -1)
    SLOW_QUERIES=$(mysqladmin status 2>/dev/null | grep -oE "Slow queries: [0-9]+")
    DB_UPTIME=$(mysqladmin status 2>/dev/null | grep -oE "Uptime: [0-9]+")

    REPORT_MESSAGE="
[MYSQL STATUS REPORT]
========================================
  Host      : $HOST
  Time      : $TIMESTAMP
  Service   : $MYSQL_SERVICE
========================================

+----------------------+----------------------------------------+
  DB INFO
+----------------------+----------------------------------------+
  Status                : RUNNING
  Data Size             : ${DB_SIZE:-N/A}
  ${DB_CONNECTIONS:-Threads: N/A}
  ${SLOW_QUERIES:-Slow queries: N/A}
  ${DB_UPTIME:-Uptime: N/A}
+----------------------+----------------------------------------+

----------------------------------------
  Service Status
----------------------------------------
$MYSQL_STATUS

========================================"

    send_alert "[REPORT] MySQL Status Report on $HOST" "$REPORT_MESSAGE"
    echo "[MySQL] Status report sent"

    # ─── MySQL Log Scan ───────────────────────────────────
    if [ ! -f "$MYSQL_LOG" ]; then
        echo "[MySQL] WARNING: Log file not found at $MYSQL_LOG"
    else
        LAST_LINE=0
        [ -f "$MYSQL_STATE" ] && LAST_LINE=$(cat "$MYSQL_STATE")
        TOTAL_LINES=$(wc -l < "$MYSQL_LOG")

        if [ "$TOTAL_LINES" -le "$LAST_LINE" ]; then
            echo "[MySQL] No new log lines since last check"
        else
            NEW_LINES=$((TOTAL_LINES - LAST_LINE))
            [ "$NEW_LINES" -gt "$NUM_LINES" ] && NEW_LINES=$NUM_LINES
            RAW_LOGS=$(tail -n "$NEW_LINES" "$MYSQL_LOG")

            LOGIN=$(echo "$RAW_LOGS"  | grep -iE "Connect|connection")
            LOGOUT=$(echo "$RAW_LOGS" | grep -iE "Quit|disconnect")
            FAILED=$(echo "$RAW_LOGS" | grep -iE "Access denied|authentication failed|password.*failed")
            ERRORS=$(echo "$RAW_LOGS" | grep -iE "\[ERROR\]|\[Warning\]|critical|fatal|crash|aborted|innodb.*error")
            SLOW=$(echo "$RAW_LOGS"   | grep -iE "slow|timeout|lock wait")

            LOGIN_COUNT=$(echo "$LOGIN"   | grep -c . 2>/dev/null || echo 0)
            LOGOUT_COUNT=$(echo "$LOGOUT" | grep -c . 2>/dev/null || echo 0)
            FAILED_COUNT=$(echo "$FAILED" | grep -c . 2>/dev/null || echo 0)
            ERROR_COUNT=$(echo "$ERRORS"  | grep -c . 2>/dev/null || echo 0)
            SLOW_COUNT=$(echo "$SLOW"     | grep -c . 2>/dev/null || echo 0)

            if [ -n "$LOGIN" ] || [ -n "$LOGOUT" ] || [ -n "$FAILED" ] || [ -n "$ERRORS" ]; then
                MESSAGE="
========================================
  MYSQL ACTIVITY ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Log     : $MYSQL_LOG
========================================

+------------+------------+------------+------------+------------+
  EVENT SUMMARY
+------------+------------+------------+------------+------------+
  LOGINS      LOGOUTS      FAILED       ERRORS       SLOW
+------------+------------+------------+------------+------------+
  $LOGIN_COUNT           $LOGOUT_COUNT            $FAILED_COUNT           $ERROR_COUNT           $SLOW_COUNT
+------------+------------+------------+------------+------------+

----------------------------------------
  Connection Events
----------------------------------------
${LOGIN:-  No connection events found}

----------------------------------------
  Failed Login Attempts
----------------------------------------
${FAILED:-  No failed login attempts}

----------------------------------------
  Errors / Warnings
----------------------------------------
${ERRORS:-No errors found}

----------------------------------------
  Slow Query / Timeout / Lock Logs
----------------------------------------
${SLOW:-No slow queries found}

----------------------------------------
  Full New Log Lines (Last $NEW_LINES lines scanned)
----------------------------------------
$RAW_LOGS

========================================"
                send_alert "[ALERT] MySQL Activity Detected on $HOST" "$MESSAGE"
                echo "[MySQL] Activity alert sent — Logins: $LOGIN_COUNT | Failed: $FAILED_COUNT | Errors: $ERROR_COUNT"
            else
                echo "[MySQL] No notable events in last $NEW_LINES lines"
            fi

            # ─── MySQL Failed Login Alert ─────────────────
            if [ -n "$FAILED" ]; then
                FAILED_IPS=$(echo "$FAILED" | grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" | sort | uniq -c | sort -rn)
                MESSAGE="
========================================
  !! MYSQL FAILED LOGIN ALERT !!
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Total Failed Attempts : $FAILED_COUNT

----------------------------------------
  Attacking IPs
----------------------------------------
${FAILED_IPS:-  No IPs extracted}

----------------------------------------
  Failed Login Details
----------------------------------------
$FAILED

========================================"
                send_alert "[SECURITY] MySQL Failed Login Attempts on $HOST" "$MESSAGE"
                echo "[MySQL] Failed login alert sent — $FAILED_COUNT attempts"
            fi
        fi

        echo "$TOTAL_LINES" > "$MYSQL_STATE"
    fi
fi

echo "----------------------------------"

# ══════════════════════════════════════════════════════════
#   MONGODB
# ══════════════════════════════════════════════════════════

MONGO_SERVICE="mongod"
MONGO_LOG="/var/log/mongodb/mongod.log"
MONGO_STATE="$STATE_DIR/mongodb.lastline"

echo "[MongoDB] Checking service..."

if ! systemctl is-active --quiet "$MONGO_SERVICE"; then

    MESSAGE="
========================================
  MONGODB SERVICE DOWN ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Service : $MONGO_SERVICE
  Status  : MongoDB is NOT running

----------------------------------------
  Last 50 Journal Logs
----------------------------------------
$(journalctl -u mongod -n 50 --no-pager 2>/dev/null)

----------------------------------------
  Last 20 Lines from Log File
----------------------------------------
$(tail -n 20 "$MONGO_LOG" 2>/dev/null || echo "Log file not found at $MONGO_LOG")

========================================"

    send_alert "[CRITICAL] MongoDB Service is DOWN on $HOST" "$MESSAGE"
    echo "[MongoDB] CRITICAL: Service is DOWN — alert sent"

else
    echo "[MongoDB] OK: Service is running"

    # ─── MongoDB Status Report ────────────────────────────
    MONGO_STATUS=$(systemctl status "$MONGO_SERVICE" --no-pager | head -20)
    MONGO_SIZE=$(du -sh /var/lib/mongodb 2>/dev/null | awk '{print $1}')
    MONGO_STATS=$(mongosh --quiet --eval "
try {
    var s = db.serverStatus();
    print('Connections Current  : ' + s.connections.current);
    print('Connections Available: ' + s.connections.available);
    print('Active Operations    : ' + s.globalLock.activeClients.total);
    print('Uptime (seconds)     : ' + s.uptime);
    print('Memory Used (MB)     : ' + Math.round(s.mem.resident));
    print('Op Counters Insert   : ' + s.opcounters.insert);
    print('Op Counters Query    : ' + s.opcounters.query);
    print('Op Counters Update   : ' + s.opcounters.update);
    print('Op Counters Delete   : ' + s.opcounters.delete);
} catch(e) { print('Stats unavailable: ' + e); }
" admin 2>/dev/null || echo "mongosh not available or auth required")

    REPORT_MESSAGE="
[MONGODB STATUS REPORT]
========================================
  Host      : $HOST
  Time      : $TIMESTAMP
  Service   : $MONGO_SERVICE
========================================

+----------------------+----------------------------------------+
  MONGODB INFO
+----------------------+----------------------------------------+
  Status                : RUNNING
  Data Size             : ${MONGO_SIZE:-N/A}
+----------------------+----------------------------------------+

----------------------------------------
  Server Stats
----------------------------------------
${MONGO_STATS:-Stats unavailable}

----------------------------------------
  Service Status
----------------------------------------
$MONGO_STATUS

========================================"

    send_alert "[REPORT] MongoDB Status Report on $HOST" "$REPORT_MESSAGE"
    echo "[MongoDB] Status report sent"

    # ─── MongoDB Log Scan ─────────────────────────────────
    if [ ! -f "$MONGO_LOG" ]; then
        echo "[MongoDB] WARNING: Log file not found at $MONGO_LOG"
    else
        LAST_LINE=0
        [ -f "$MONGO_STATE" ] && LAST_LINE=$(cat "$MONGO_STATE")
        TOTAL_LINES=$(wc -l < "$MONGO_LOG")

        if [ "$TOTAL_LINES" -le "$LAST_LINE" ]; then
            echo "[MongoDB] No new log lines since last check"
        else
            NEW_LINES=$((TOTAL_LINES - LAST_LINE))
            [ "$NEW_LINES" -gt "$NUM_LINES" ] && NEW_LINES=$NUM_LINES
            RAW_LOGS=$(tail -n "$NEW_LINES" "$MONGO_LOG")

            ERRORS=$(echo "$RAW_LOGS"   | grep -E '"s"\s*:\s*"[FE]"')
            WARNINGS=$(echo "$RAW_LOGS" | grep -E '"s"\s*:\s*"W"')
            FAILED=$(echo "$RAW_LOGS"   | grep -iE "authentication failed|SCRAM.*failed|Unauthorized|AuthenticationFailed|bad auth")
            CONNECT=$(echo "$RAW_LOGS"  | grep -iE '"c"\s*:\s*"NETWORK"' | grep -iE "connection accepted|new connection")
            SLOW=$(echo "$RAW_LOGS"     | grep -iE "Slow query|planSummary.*ms|waitedMS")

            ERROR_COUNT=$(echo "$ERRORS"     | grep -c . 2>/dev/null || echo 0)
            WARNING_COUNT=$(echo "$WARNINGS" | grep -c . 2>/dev/null || echo 0)
            FAILED_COUNT=$(echo "$FAILED"    | grep -c . 2>/dev/null || echo 0)
            CONNECT_COUNT=$(echo "$CONNECT"  | grep -c . 2>/dev/null || echo 0)
            SLOW_COUNT=$(echo "$SLOW"        | grep -c . 2>/dev/null || echo 0)

            if [ -n "$ERRORS" ] || [ -n "$WARNINGS" ] || [ -n "$FAILED" ] || [ -n "$SLOW" ]; then
                MESSAGE="
========================================
  MONGODB ACTIVITY ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Log     : $MONGO_LOG
========================================

+------------+------------+------------+------------+------------+
  EVENT SUMMARY
+------------+------------+------------+------------+------------+
  ERRORS      WARNINGS     FAILED AUTH  CONNECTIONS  SLOW OPS
+------------+------------+------------+------------+------------+
  $ERROR_COUNT           $WARNING_COUNT            $FAILED_COUNT           $CONNECT_COUNT           $SLOW_COUNT
+------------+------------+------------+------------+------------+

----------------------------------------
  Errors (Fatal / Error level)
----------------------------------------
${ERRORS:-No errors found}

----------------------------------------
  Warnings
----------------------------------------
${WARNINGS:-No warnings found}

----------------------------------------
  Failed Auth Attempts
----------------------------------------
${FAILED:-No failed auth attempts}

----------------------------------------
  Slow Operations
----------------------------------------
${SLOW:-No slow operations found}

----------------------------------------
  Full New Log Lines (Last $NEW_LINES lines scanned)
----------------------------------------
$RAW_LOGS

========================================"
                send_alert "[ALERT] MongoDB Activity Detected on $HOST" "$MESSAGE"
                echo "[MongoDB] Activity alert sent — Errors: $ERROR_COUNT | Warnings: $WARNING_COUNT | Failed Auth: $FAILED_COUNT"
            else
                echo "[MongoDB] No notable events in last $NEW_LINES lines"
            fi

            # ─── MongoDB Failed Auth Alert ────────────────
            if [ -n "$FAILED" ]; then
                FAILED_IPS=$(echo "$FAILED" | grep -oE "[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+" | sort | uniq -c | sort -rn)
                MESSAGE="
========================================
  !! MONGODB FAILED AUTH ALERT !!
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Total Failed Attempts : $FAILED_COUNT

----------------------------------------
  Attacking IPs
----------------------------------------
${FAILED_IPS:-  No IPs extracted}

----------------------------------------
  Failed Auth Details
----------------------------------------
$FAILED

========================================"
                send_alert "[SECURITY] MongoDB Failed Auth Attempts on $HOST" "$MESSAGE"
                echo "[MongoDB] Failed auth alert sent — $FAILED_COUNT attempts"
            fi
        fi

        echo "$TOTAL_LINES" > "$MONGO_STATE"
    fi
fi

echo "----------------------------------"
echo "DB monitor complete at $TIMESTAMP"