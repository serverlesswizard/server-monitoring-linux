#!/bin/bash
# Web Server Monitor — Nginx access.log analysis
# Monitors: 4xx/5xx errors, traffic spikes, slow responses, IP hammering
# Optimized for Ubuntu

ALERT_EMAIL="vishal.anand@xxxxx.com"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")
STATE_DIR="/root/monitoring-scripts/state"
STATE_FILE="$STATE_DIR/nginx_access.lastline"

mkdir -p "$STATE_DIR"

# ─── Thresholds ───────────────────────────────────────────
THRESHOLD_5XX=10          # alert if more than 10 5xx errors in scan window
THRESHOLD_4XX=50          # alert if more than 50 4xx errors in scan window
THRESHOLD_IP=100          # alert if single IP makes more than 100 requests
NUM_LINES=1000            # max lines to scan per run

# ─── Log files ────────────────────────────────────────────
ACCESS_LOG="/var/log/nginx/access.log"
ERROR_LOG="/var/log/nginx/error.log"

send_alert() {
    local SUBJECT=$1
    local MESSAGE=$2
    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

echo "Running web server monitor on $HOST at $TIMESTAMP"
echo "----------------------------------"

# ─── Check Nginx service ──────────────────────────────────
if ! systemctl is-active --quiet nginx; then

    JOURNAL_LOGS=$(journalctl -u nginx -n 50 --no-pager 2>/dev/null)
    FILE_LOGS=$(tail -n 20 "$ERROR_LOG" 2>/dev/null || echo "Error log not found")

    MESSAGE="
========================================
  NGINX SERVICE DOWN ALERT
========================================
  Host    : $HOST
  Time    : $TIMESTAMP
  Service : nginx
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

    send_alert "[CRITICAL] Nginx is DOWN on $HOST" "$MESSAGE"
    echo "CRITICAL: Nginx is DOWN — alert sent"
    exit 1
fi

echo "OK: Nginx is running"

# ─── Check access log exists ──────────────────────────────
if [ ! -f "$ACCESS_LOG" ]; then
    echo "WARNING: Access log not found at $ACCESS_LOG"
    exit 0
fi

# ─── Get new lines since last check ──────────────────────
LAST_LINE=0
[ -f "$STATE_FILE" ] && LAST_LINE=$(cat "$STATE_FILE")
TOTAL_LINES=$(wc -l < "$ACCESS_LOG")

if [ "$TOTAL_LINES" -le "$LAST_LINE" ]; then
    echo "No new access log lines since last check"
    echo "$TOTAL_LINES" > "$STATE_FILE"
    exit 0
fi

NEW_LINES=$((TOTAL_LINES - LAST_LINE))
[ "$NEW_LINES" -gt "$NUM_LINES" ] && NEW_LINES=$NUM_LINES

RAW_LOGS=$(tail -n "$NEW_LINES" "$ACCESS_LOG")
echo "Scanning last $NEW_LINES new lines from access log..."

# ════════════════════════════════════════════════════════════
#   1. 5XX ERROR ANALYSIS
# ════════════════════════════════════════════════════════════

LOGS_5XX=$(echo "$RAW_LOGS" | awk '$9 ~ /^5[0-9][0-9]$/')
COUNT_5XX=$(echo "$LOGS_5XX" | grep -c . 2>/dev/null || echo 0)

if [ "$COUNT_5XX" -gt "$THRESHOLD_5XX" ]; then

    # Break down by status code
    BREAKDOWN_5XX=$(echo "$LOGS_5XX" | awk '{print $9}' | sort | uniq -c | sort -rn)

    # Top URLs causing 5xx
    TOP_URLS_5XX=$(echo "$LOGS_5XX" | awk '{print $7}' | sort | uniq -c | sort -rn | head -10)

    # Top IPs getting 5xx
    TOP_IPS_5XX=$(echo "$LOGS_5XX" | awk '{print $1}' | sort | uniq -c | sort -rn | head -10)

    # Sample of raw 5xx lines
    SAMPLE_5XX=$(echo "$LOGS_5XX" | tail -10)

    MESSAGE="
========================================
  5XX SERVER ERROR ALERT
========================================
  Host         : $HOST
  Time         : $TIMESTAMP
  Total 5xx    : $COUNT_5XX  (threshold: $THRESHOLD_5XX)
  Lines Scanned: $NEW_LINES
========================================

  STATUS CODE BREAKDOWN
  ---------------------
  CODE   COUNT   MEANING
$(echo "$BREAKDOWN_5XX" | awk '{
    code=$2
    if (code=="500") meaning="Internal Server Error"
    else if (code=="502") meaning="Bad Gateway"
    else if (code=="503") meaning="Service Unavailable"
    else if (code=="504") meaning="Gateway Timeout"
    else meaning="Server Error"
    printf "  %-6s %-7s %s\n", code, $1, meaning
}')

  TOP 10 URLS CAUSING 5xx
  ------------------------
  COUNT   URL
$(echo "$TOP_URLS_5XX" | awk '{printf "  %-7s %s\n", $1, $2}')

  TOP 10 IPs RECEIVING 5xx
  -------------------------
  COUNT   IP ADDRESS
$(echo "$TOP_IPS_5XX" | awk '{printf "  %-7s %s\n", $1, $2}')

  SAMPLE LOG LINES (last 10)
  ---------------------------
$SAMPLE_5XX

========================================"

    send_alert "[ALERT] High 5xx Errors on $HOST — $COUNT_5XX errors" "$MESSAGE"
    echo "ALERT: 5xx errors — $COUNT_5XX found (threshold: $THRESHOLD_5XX)"
else
    echo "OK: 5xx errors — $COUNT_5XX (threshold: $THRESHOLD_5XX)"
fi

# ════════════════════════════════════════════════════════════
#   2. 4XX ERROR ANALYSIS
# ════════════════════════════════════════════════════════════

LOGS_4XX=$(echo "$RAW_LOGS" | awk '$9 ~ /^4[0-9][0-9]$/')
COUNT_4XX=$(echo "$LOGS_4XX" | grep -c . 2>/dev/null || echo 0)

if [ "$COUNT_4XX" -gt "$THRESHOLD_4XX" ]; then

    BREAKDOWN_4XX=$(echo "$LOGS_4XX" | awk '{print $9}' | sort | uniq -c | sort -rn)

    # Top URLs causing 4xx — useful to spot scanning/probing
    TOP_URLS_4XX=$(echo "$LOGS_4XX" | awk '{print $7}' | sort | uniq -c | sort -rn | head -10)

    # Top IPs causing 4xx — likely scanners or bots
    TOP_IPS_4XX=$(echo "$LOGS_4XX" | awk '{print $1}' | sort | uniq -c | sort -rn | head -10)

    SAMPLE_4XX=$(echo "$LOGS_4XX" | tail -10)

    MESSAGE="
========================================
  4XX CLIENT ERROR ALERT
========================================
  Host         : $HOST
  Time         : $TIMESTAMP
  Total 4xx    : $COUNT_4XX  (threshold: $THRESHOLD_4XX)
  Lines Scanned: $NEW_LINES
========================================

  STATUS CODE BREAKDOWN
  ---------------------
  CODE   COUNT   MEANING
$(echo "$BREAKDOWN_4XX" | awk '{
    code=$2
    if (code=="400") meaning="Bad Request"
    else if (code=="401") meaning="Unauthorized"
    else if (code=="403") meaning="Forbidden"
    else if (code=="404") meaning="Not Found"
    else if (code=="405") meaning="Method Not Allowed"
    else if (code=="429") meaning="Too Many Requests"
    else meaning="Client Error"
    printf "  %-6s %-7s %s\n", code, $1, meaning
}')

  TOP 10 URLs BEING PROBED  (possible scanning/bots)
  ---------------------------------------------------
  COUNT   URL
$(echo "$TOP_URLS_4XX" | awk '{printf "  %-7s %s\n", $1, $2}')

  TOP 10 IPs CAUSING 4xx  (possible bots/scanners)
  --------------------------------------------------
  COUNT   IP ADDRESS
$(echo "$TOP_IPS_4XX" | awk '{printf "  %-7s %s\n", $1, $2}')

  SAMPLE LOG LINES (last 10)
  ---------------------------
$(echo "$SAMPLE_4XX" | awk '{
    split($4, dt, "[")
    printf "  %-20s %-16s %s %s\n", dt[2], $1, $9, $7
}')

========================================"

    send_alert "[ALERT] High 4xx Errors on $HOST — $COUNT_4XX errors" "$MESSAGE"
    echo "ALERT: 4xx errors — $COUNT_4XX found (threshold: $THRESHOLD_4XX)"
else
    echo "OK: 4xx errors — $COUNT_4XX (threshold: $THRESHOLD_4XX)"
fi

# ════════════════════════════════════════════════════════════
#   3. IP HAMMERING / BRUTE FORCE DETECTION
# ════════════════════════════════════════════════════════════

# Find IPs exceeding request threshold
HAMMERING_IPS=$(echo "$RAW_LOGS" | awk '{print $1}' | sort | uniq -c | sort -rn | awk -v threshold="$THRESHOLD_IP" '$1 > threshold')

if [ -n "$HAMMERING_IPS" ]; then

    # Get full request details for each hammering IP
    IP_DETAILS=""
    while read -r COUNT IP; do
        URL_BREAKDOWN=$(echo "$RAW_LOGS" | grep "^$IP " | awk '{print $9, $7}' | sort | uniq -c | sort -rn | head -5)
        IP_DETAILS="$IP_DETAILS
  IP: $IP — $COUNT requests
$URL_BREAKDOWN
"
    done <<< "$HAMMERING_IPS"

    MESSAGE="
========================================
  IP HAMMERING / DDoS ALERT
========================================
  Host         : $HOST
  Time         : $TIMESTAMP
  Threshold    : $THRESHOLD_IP requests per scan window
  Lines Scanned: $NEW_LINES
========================================

  IPs EXCEEDING REQUEST THRESHOLD
  --------------------------------
  COUNT    IP ADDRESS
$(echo "$HAMMERING_IPS" | awk '{printf "  %-8s %s\n", $1, $2}')

  REQUEST BREAKDOWN PER IP
  ------------------------
$IP_DETAILS

========================================"

    send_alert "[SECURITY] IP Hammering Detected on $HOST" "$MESSAGE"
    echo "SECURITY ALERT: IP hammering detected"
else
    echo "OK: No IP hammering detected (threshold: $THRESHOLD_IP requests)"
fi

# ════════════════════════════════════════════════════════════
#   5. TRAFFIC SPIKE DETECTION
# ════════════════════════════════════════════════════════════

# Compare current scan window request count vs average
TOTAL_REQUESTS=$(echo "$RAW_LOGS" | grep -c . 2>/dev/null || echo 0)

# Load previous request count for comparison
PREV_STATE_FILE="$STATE_DIR/nginx_prev_count.txt"
PREV_COUNT=0
[ -f "$PREV_STATE_FILE" ] && PREV_COUNT=$(cat "$PREV_STATE_FILE")

# Calculate spike — alert if current is more than 3x previous
if [ "$PREV_COUNT" -gt 0 ]; then
    SPIKE=$(awk "BEGIN {print int($TOTAL_REQUESTS / $PREV_COUNT)}")
    if [ "$SPIKE" -ge 3 ]; then

        TOP_IPS=$(echo "$RAW_LOGS" | awk '{print $1}' | sort | uniq -c | sort -rn | head -10)
        TOP_URLS=$(echo "$RAW_LOGS" | awk '{print $7}' | sort | uniq -c | sort -rn | head -10)

        MESSAGE="
========================================
  TRAFFIC SPIKE ALERT
========================================
  Host             : $HOST
  Time             : $TIMESTAMP
  Current Requests : $TOTAL_REQUESTS
  Previous Window  : $PREV_COUNT
  Spike Factor     : ${SPIKE}x normal traffic
========================================

  TOP 10 IPs BY REQUEST COUNT
  ----------------------------
  COUNT    IP ADDRESS
$(echo "$TOP_IPS" | awk '{printf "  %-8s %s\n", $1, $2}')

  TOP 10 URLs BY REQUEST COUNT
  -----------------------------
  COUNT    URL
$(echo "$TOP_URLS" | awk '{printf "  %-8s %s\n", $1, $2}')

========================================"

        send_alert "[ALERT] Traffic Spike Detected on $HOST — ${SPIKE}x normal" "$MESSAGE"
        echo "ALERT: Traffic spike detected — ${SPIKE}x normal (current: $TOTAL_REQUESTS, previous: $PREV_COUNT)"
    else
        echo "OK: Traffic normal — $TOTAL_REQUESTS requests (previous: $PREV_COUNT)"
    fi
else
    echo "OK: Traffic baseline — $TOTAL_REQUESTS requests (establishing baseline)"
fi

# Save current request count for next comparison
echo "$TOTAL_REQUESTS" > "$PREV_STATE_FILE"

# ─── Save line count ──────────────────────────────────────
echo "$TOTAL_LINES" > "$STATE_FILE"

echo "----------------------------------"
echo "Web server monitor complete at $TIMESTAMP"