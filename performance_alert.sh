#!/bin/bash

# ─────────────────────────────────────────────────────────
#  CPU & MEMORY ALERT SCRIPT
#  Sends alert email only when threshold is breached.
#  Recommended cron: */5 * * * * /path/to/alert.sh
# ─────────────────────────────────────────────────────────

ALERT_EMAIL="vishal.anand@xxxxx.com"
CPU_THRESHOLD=10
MEM_THRESHOLD=10
CPU_MAX_THRESHOLD=90
MEM_MAX_THRESHOLD=90
LOG_LINES=20
LOG_FILE="/var/log/system_alert.log"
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

# ─── Send Alert with Retry ────────────────────────────────
send_alert() {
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

# ─── Memory Table ────────────────────────────────────────
get_mem_table() {
    free -h | awk '
    BEGIN {
        sep = "+------------+----------+----------+----------+----------+------------+------------+"
        printf "%s\n", sep
        printf "| %-10s | %8s | %8s | %8s | %8s | %10s | %10s |\n", \
            "TYPE", "TOTAL", "USED", "FREE", "SHARED", "BUFF/CACHE", "AVAILABLE"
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
    }'
}

# ─── CPU Process Table ────────────────────────────────────
get_cpu_proc_table() {
    local LINES=$1
    ps aux --sort=-%cpu | head -$((LINES + 1)) | awk '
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
    }'
}

# ─── Memory Process Table ─────────────────────────────────
get_mem_proc_table() {
    local LINES=$1
    ps aux --sort=-%mem | head -$((LINES + 1)) | awk '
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
    }'
}

# ─── CPU Log Details ─────────────────────────────────────
get_cpu_logs() {
    CPU_PROC_TABLE=$(get_cpu_proc_table 10)
    CPU_LOGS=$(journalctl -p err --no-pager -n "$LOG_LINES" --since "1 hour ago" 2>/dev/null)

    echo "----------------------------------------
  Top 10 CPU Consuming Processes
----------------------------------------
$CPU_PROC_TABLE

----------------------------------------
  Recent System Error Logs (Last 1 Hour)
----------------------------------------
${CPU_LOGS:-No error logs found}"
}

# ─── Memory Log Details ───────────────────────────────────
get_mem_logs() {
    MEM_TABLE=$(get_mem_table)
    MEM_PROC_TABLE=$(get_mem_proc_table 10)
    OOM_LOGS=$(journalctl -p err --no-pager -n 20 --since "1 hour ago" 2>/dev/null | grep -i "oom\|out of memory\|killed process")

    echo "----------------------------------------
  Memory Details
----------------------------------------
$MEM_TABLE

----------------------------------------
  Top 10 Memory Consuming Processes
----------------------------------------
$MEM_PROC_TABLE

----------------------------------------
  OOM / Out of Memory Logs
----------------------------------------
${OOM_LOGS:-No OOM logs found}"
}

# ─── Collect Metrics ─────────────────────────────────────
CPU=$(top -bn1 | grep "Cpu(s)" | awk '{print $2}' | cut -d'%' -f1)
CPU_INT=${CPU%.*}

MEM=$(free | grep Mem | awk '{print $3/$2 * 100.0}')
MEM_INT=${MEM%.*}
MEM_DISPLAY=$(printf "%.1f" "$MEM")

# ─── CPU Alert ───────────────────────────────────────────
if [ "$CPU_INT" -gt "$CPU_THRESHOLD" ] && [ "$CPU_INT" -le "$CPU_MAX_THRESHOLD" ]; then

    LOGS=$(get_cpu_logs)

    MESSAGE="
========================================
  HIGH CPU ALERT
========================================
  Host      : $HOST
  CPU Usage : $CPU%
  Threshold : $CPU_THRESHOLD%
  Time      : $TIMESTAMP
========================================

$LOGS

========================================"

    send_alert "[ALERT] High CPU Usage on $HOST" "$MESSAGE"
    log "ALERT" "CPU Alert sent — Usage: $CPU%"

elif [ "$CPU_INT" -gt "$CPU_MAX_THRESHOLD" ]; then
    log "WARN" "CPU Critical (above $CPU_MAX_THRESHOLD%) — Alert suppressed. Usage: $CPU%"
else
    log "INFO" "CPU OK — Usage: $CPU%"
fi

# ─── Memory Alert ────────────────────────────────────────
if [ "$MEM_INT" -gt "$MEM_THRESHOLD" ] && [ "$MEM_INT" -le "$MEM_MAX_THRESHOLD" ]; then

    LOGS=$(get_mem_logs)

    MESSAGE="
========================================
  HIGH MEMORY ALERT
========================================
  Host         : $HOST
  Memory Usage : $MEM_DISPLAY%
  Threshold    : $MEM_THRESHOLD%
  Time         : $TIMESTAMP
========================================

$LOGS

========================================"

    send_alert "[ALERT] High Memory Usage on $HOST" "$MESSAGE"
    log "ALERT" "Memory Alert sent — Usage: $MEM_DISPLAY%"

elif [ "$MEM_INT" -gt "$MEM_MAX_THRESHOLD" ]; then
    log "WARN" "Memory Critical (above $MEM_MAX_THRESHOLD%) — Alert suppressed. Usage: $MEM_DISPLAY%"
else
    log "INFO" "Memory OK — Usage: $MEM_DISPLAY%"
fi