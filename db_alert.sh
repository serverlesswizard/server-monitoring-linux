#!/bin/bash
# Monitors MySQL and MongoDB — alerts ONLY when service is down or errors found
# No routine status report mails — only triggered alerts
# Optimized for Ubuntu

ALERT_EMAIL="vishal.anand@xxxxx.com"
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

    # ─── Fetch logs for the down alert ───────────────────
    JOURNAL_LOGS=$(journalctl -u mysql -n 50 --no-pager 2>/dev/null)
    FILE_LOGS=$(tail -n 20 "$MYSQL_LOG" 2>/dev/null || echo "Log file not found at $MYSQL_LOG")

    MESSAGE="
========================================
  MYSQL SERVICE DOWN ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Service : $MYSQL_SERVICE
  Status  : STOPPED / INACTIVE
========================================

----------------------------------------
  Last 50 Journal Logs
----------------------------------------
${JOURNAL_LOGS:-No journal logs found}

----------------------------------------
  Last 20 Lines from Error Log
----------------------------------------
$FILE_LOGS

========================================"

    send_alert "[CRITICAL] MySQL is DOWN on $HOST" "$MESSAGE"
    echo "[MySQL] CRITICAL: Service is DOWN — alert sent"

else
    echo "[MySQL] OK: Service is running"

    # ─── Scan logs only if service is up ─────────────────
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

            FAILED=$(echo "$RAW_LOGS" | grep -iE "Access denied|authentication failed|password.*failed")
            ERRORS=$(echo "$RAW_LOGS" | grep -iE "\[ERROR\]|\[Warning\]|critical|fatal|crash|aborted|innodb.*error")
            SLOW=$(echo "$RAW_LOGS"   | grep -iE "slow|timeout|lock wait")

            FAILED_COUNT=$(echo "$FAILED" | grep -c . 2>/dev/null || echo 0)
            ERROR_COUNT=$(echo "$ERRORS"  | grep -c . 2>/dev/null || echo 0)
            SLOW_COUNT=$(echo "$SLOW"     | grep -c . 2>/dev/null || echo 0)

            # ─── Only send mail if something is found ─────
            if [ -n "$FAILED" ] || [ -n "$ERRORS" ] || [ -n "$SLOW" ]; then
                MESSAGE="
========================================
  MYSQL ERROR ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Log     : $MYSQL_LOG
========================================

+------------+---------------------+------------+
  EVENT SUMMARY
+------------+---------------------+------------+
  FAILED LOGIN    ERRORS    SLOW QUERIES
+------------+---------------------+------------+
  $FAILED_COUNT              $ERROR_COUNT         $SLOW_COUNT
+------------+---------------------+------------+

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
                send_alert "[ALERT] MySQL Errors Detected on $HOST" "$MESSAGE"
                echo "[MySQL] Alert sent — Failed: $FAILED_COUNT | Errors: $ERROR_COUNT | Slow: $SLOW_COUNT"
            else
                echo "[MySQL] No issues found in last $NEW_LINES new lines"
            fi

            # ─── Separate failed login alert ──────────────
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
                echo "[MySQL] Security alert sent — $FAILED_COUNT failed attempts"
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

    # ─── Fetch logs for the down alert ───────────────────
    JOURNAL_LOGS=$(journalctl -u mongod -n 50 --no-pager 2>/dev/null)
    FILE_LOGS=$(tail -n 20 "$MONGO_LOG" 2>/dev/null || echo "Log file not found at $MONGO_LOG")

    MESSAGE="
========================================
  MONGODB SERVICE DOWN ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Service : $MONGO_SERVICE
  Status  : STOPPED / INACTIVE
========================================

----------------------------------------
  Last 50 Journal Logs
----------------------------------------
${JOURNAL_LOGS:-No journal logs found}

----------------------------------------
  Last 20 Lines from Log File
----------------------------------------
$FILE_LOGS

========================================"

    send_alert "[CRITICAL] MongoDB is DOWN on $HOST" "$MESSAGE"
    echo "[MongoDB] CRITICAL: Service is DOWN — alert sent"

else
    echo "[MongoDB] OK: Service is running"

    # ─── Scan logs only if service is up ─────────────────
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
            SLOW=$(echo "$RAW_LOGS"     | grep -iE "Slow query|planSummary.*ms|waitedMS")

            ERROR_COUNT=$(echo "$ERRORS"     | grep -c . 2>/dev/null || echo 0)
            WARNING_COUNT=$(echo "$WARNINGS" | grep -c . 2>/dev/null || echo 0)
            FAILED_COUNT=$(echo "$FAILED"    | grep -c . 2>/dev/null || echo 0)
            SLOW_COUNT=$(echo "$SLOW"        | grep -c . 2>/dev/null || echo 0)

            # ─── Only send mail if something is found ─────
            if [ -n "$ERRORS" ] || [ -n "$WARNINGS" ] || [ -n "$FAILED" ] || [ -n "$SLOW" ]; then
                MESSAGE="
========================================
  MONGODB ERROR ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Log     : $MONGO_LOG
========================================

+------------+---------------------+------------+------------+
  EVENT SUMMARY
+------------+---------------------+------------+------------+
  ERRORS    WARNINGS    FAILED AUTH    SLOW OPS
+------------+---------------------+------------+------------+
  $ERROR_COUNT          $WARNING_COUNT             $FAILED_COUNT           $SLOW_COUNT
+------------+---------------------+------------+------------+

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
                send_alert "[ALERT] MongoDB Errors Detected on $HOST" "$MESSAGE"
                echo "[MongoDB] Alert sent — Errors: $ERROR_COUNT | Warnings: $WARNING_COUNT | Failed: $FAILED_COUNT"
            else
                echo "[MongoDB] No issues found in last $NEW_LINES new lines"
            fi

            # ─── Separate failed auth alert ───────────────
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
                echo "[MongoDB] Security alert sent — $FAILED_COUNT failed attempts"
            fi
        fi

        echo "$TOTAL_LINES" > "$MONGO_STATE"
    fi
fi

echo "----------------------------------"
echo "DB monitor complete at $TIMESTAMP"