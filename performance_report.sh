#!/bin/bash

# ─────────────────────────────────────────────────────────
#  DAILY SYSTEM USAGE REPORT
#  Sends a full system resource report email every day.
#  Recommended cron: 0 8 * * * /path/to/report.sh
# ─────────────────────────────────────────────────────────

ALERT_EMAIL="vishal.anand@xxxx.com"
LOG_FILE="/var/log/system_report.log"
MAIL_RETRY=3
MAIL_RETRY_DELAY=5

HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

# ─── Logging ─────────────────────────────────────────────
log() {
    local LEVEL=$1
    local MSG=$2
    echo "[$TIMESTAMP] [$LEVEL] $MSG" | tee -a "$LOG_FILE"
}

# ─── Send Mail with Retry ─────────────────────────────────
send_mail() {
    local SUBJECT=$1
    local MESSAGE=$2
    local ATTEMPT=0
    local SUCCESS=0

    while [ $ATTEMPT -lt $MAIL_RETRY ]; do
        ATTEMPT=$((ATTEMPT + 1))
        msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
        if [ $? -eq 0 ]; then
            SUCCESS=1
            log "INFO" "Email sent successfully on attempt $ATTEMPT — Subject: $SUBJECT"
            break
        else
            log "WARN" "Email attempt $ATTEMPT failed — retrying in ${MAIL_RETRY_DELAY}s..."
            sleep $MAIL_RETRY_DELAY
        fi
    done

    if [ $SUCCESS -eq 0 ]; then
        log "ERROR" "All $MAIL_RETRY email attempts failed — Subject: $SUBJECT"
    fi
}

# ─── Collect Metrics ─────────────────────────────────────
CPU=$(top -bn1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)

MEM=$(free | grep Mem | awk '{print $3/$2 * 100.0}')
MEM_DISPLAY=$(printf "%.1f" "$MEM")

# ─── Memory Table ────────────────────────────────────────
MEM_TABLE=$(free -h | awk '
BEGIN {
    split("TYPE,TOTAL,USED,FREE,SHARED,BUFF/CACHE,AVAILABLE", headers, ",")
    sep = "+------------+----------+----------+----------+----------+------------+------------+"
    printf "%s\n", sep
    printf "| %-10s | %8s | %8s | %8s | %8s | %10s | %10s |\n", \
        headers[1], headers[2], headers[3], headers[4], headers[5], headers[6], headers[7]
    printf "%s\n", sep
}
NR==2 {
    printf "| %-10s | %8s | %8s | %8s | %8s | %10s | %10s |\n", \
        "RAM", $2, $3, $4, $5, $6, $7
}
NR==3 {
    printf "| %-10s | %8s | %8s | %8s | %8s | %10s | %10s |\n", \
        "SWAP", $2, $3, $4, "-", "-", "-"
}
END {
    printf "+------------+----------+----------+----------+----------+------------+------------+\n"
}')

# ─── Top 5 CPU Processes Table ────────────────────────────
CPU_TABLE=$(ps aux --sort=-%cpu | head -6 | awk '
BEGIN {
    sep = "+----------+-------+------+--------------------------------+"
    printf "%s\n", sep
    printf "| %-8s | %-5s | %-4s | %-30s |\n", "USER", "PID", "%CPU", "COMMAND"
    printf "%s\n", sep
}
NR>1 {
    cmd = substr($11, 1, 30)
    printf "| %-8s | %-5s | %-4s | %-30s |\n", substr($1,1,8), $2, $3, cmd
}
END {
    printf "+----------+-------+------+--------------------------------+\n"
}')

# ─── Top 5 Memory Processes Table ────────────────────────
MEM_PROC_TABLE=$(ps aux --sort=-%mem | head -6 | awk '
BEGIN {
    sep = "+----------+-------+------+--------------------------------+"
    printf "%s\n", sep
    printf "| %-8s | %-5s | %-4s | %-30s |\n", "USER", "PID", "%MEM", "COMMAND"
    printf "%s\n", sep
}
NR>1 {
    cmd = substr($11, 1, 30)
    printf "| %-8s | %-5s | %-4s | %-30s |\n", substr($1,1,8), $2, $4, cmd
}
END {
    printf "+----------+-------+------+--------------------------------+\n"
}')

# ─── Build Report ────────────────────────────────────────
REPORT="
========================================
  DAILY SYSTEM RESOURCE REPORT
========================================
  Host   : $HOST
  Time   : $TIMESTAMP
========================================

----------------------------------------
  Current Usage Summary
----------------------------------------
  CPU Usage    : $CPU%
  Memory Usage : $MEM_DISPLAY%
----------------------------------------

----------------------------------------
  Memory Details
----------------------------------------
$MEM_TABLE

----------------------------------------
  Top 5 CPU Consuming Processes
----------------------------------------
$CPU_TABLE

----------------------------------------
  Top 5 Memory Consuming Processes
----------------------------------------
$MEM_PROC_TABLE

========================================"

send_mail "[DAILY REPORT] System Resource Usage on $HOST" "$REPORT"
log "INFO" "Daily report sent — CPU: $CPU% | Memory: $MEM_DISPLAY%"