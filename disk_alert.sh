#!/bin/bash

# ─────────────────────────────────────────────────────────
#  DISK USAGE ALERT SCRIPT
#  Sends alert email only when threshold is breached.
#  Recommended cron: 0 */6 * * * /path/to/disk_alert.sh
# ─────────────────────────────────────────────────────────

# ─── Run at lowest I/O and CPU priority ──────────────────
ionice -c 3 -p $$
renice -n 19 -p $$ > /dev/null 2>&1

ALERT_EMAIL="vishal.anand@xxxxx.com"
THRESHOLD=15
MAX_THRESHOLD=90
LOG_FILE="/var/log/disk_alert.log"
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

# ─── Partition Detail Table ───────────────────────────────
get_partition_table() {
    local MOUNT=$1
    df -h "$MOUNT" | awk '
    BEGIN {
        sep = "+------------------------+--------+--------+--------+-------+-------------------+"
        printf "%s\n", sep
        printf "| %-22s | %6s | %6s | %6s | %5s | %-17s |\n", \
            "FILESYSTEM", "TOTAL", "USED", "AVAIL", "USE%", "MOUNT"
        printf "%s\n", sep
    }
    NR>1 {
        printf "| %-22s | %6s | %6s | %6s | %5s | %-17s |\n", \
            substr($1,1,22), $2, $3, $4, $5, substr($6,1,17)
    }
    END {
        printf "+------------------------+--------+--------+--------+-------+-------------------+\n"
    }'
}

# ─── Large Directories Table ──────────────────────────────
get_large_dirs_table() {
    local MOUNT=$1
    ionice -c 3 du -h --max-depth=2 "$MOUNT" 2>/dev/null | sort -rh | head -10 | awk '
    BEGIN {
        sep = "+----------+------------------------------------------------+"
        printf "%s\n", sep
        printf "| %-8s | %-46s |\n", "SIZE", "DIRECTORY"
        printf "%s\n", sep
    }
    {
        printf "| %-8s | %-46s |\n", $1, substr($2,1,46)
    }
    END {
        printf "+----------+------------------------------------------------+\n"
    }'
}

# ─── Large Files Table ────────────────────────────────────
get_large_files_table() {
    local MOUNT=$1
    ionice -c 3 find "$MOUNT" -xdev -type f -printf '%s\t%p\n' 2>/dev/null \
        | sort -rn | head -10 \
        | awk '
    BEGIN {
        sep = "+----------+------------------------------------------------+"
        printf "%s\n", sep
        printf "| %-8s | %-46s |\n", "SIZE", "FILE"
        printf "%s\n", sep
    }
    {
        size=$1
        path=substr($2,1,46)
        if (size >= 1073741824)      printf "| %7.1fG | %-46s |\n", size/1073741824, path
        else if (size >= 1048576)    printf "| %7.1fM | %-46s |\n", size/1048576, path
        else                         printf "| %7.1fK | %-46s |\n", size/1024, path
    }
    END {
        printf "+----------+------------------------------------------------+\n"
    }'
}

# ─── Check Each Partition ─────────────────────────────────
ALERT_TRIGGERED=0
ALERT_DETAILS=""

while read -r LINE; do
    USAGE=$(echo "$LINE" | awk '{print $5}' | tr -d '%')
    MOUNT=$(echo "$LINE" | awk '{print $6}')
    PARTITION=$(echo "$LINE" | awk '{print $1}')
    TOTAL=$(echo "$LINE" | awk '{print $2}')
    USED=$(echo "$LINE" | awk '{print $3}')
    AVAIL=$(echo "$LINE" | awk '{print $4}')

    if ! [[ "$USAGE" =~ ^[0-9]+$ ]]; then continue; fi

    if [ "$USAGE" -gt "$THRESHOLD" ] && [ "$USAGE" -le "$MAX_THRESHOLD" ]; then

        ALERT_TRIGGERED=1

        PART_TABLE=$(get_partition_table "$MOUNT")
        LARGE_DIRS=$(get_large_dirs_table "$MOUNT")
        LARGE_FILES=$(get_large_files_table "$MOUNT")

        ALERT_DETAILS="$ALERT_DETAILS
========================================
  PARTITION ALERT: $MOUNT
========================================
  Partition : $PARTITION
  Mount     : $MOUNT
  Usage     : $USAGE%
  Threshold : $THRESHOLD%
========================================

----------------------------------------
  Partition Details
----------------------------------------
$PART_TABLE

----------------------------------------
  Top 10 Largest Directories
----------------------------------------
$LARGE_DIRS

----------------------------------------
  Top 10 Largest Files
----------------------------------------
$LARGE_FILES
"
        log "ALERT" "Disk Alert — Mount: $MOUNT | Usage: $USAGE%"

    elif [ "$USAGE" -gt "$MAX_THRESHOLD" ]; then
        log "WARN" "Disk Critical (above $MAX_THRESHOLD%) on $MOUNT — Alert suppressed. Usage: $USAGE%"
    else
        log "INFO" "Disk OK — $MOUNT at $USAGE%"
    fi

done < <(df -h -x tmpfs -x devtmpfs -x squashfs | awk 'NR>1')

# ─── Send Single Alert for All Breached Partitions ───────
if [ "$ALERT_TRIGGERED" -eq 1 ]; then

    MESSAGE="
========================================
  HIGH DISK USAGE ALERT
========================================
  Host      : $HOST
  Time      : $TIMESTAMP
  Threshold : $THRESHOLD%
========================================

$ALERT_DETAILS

========================================"

    send_alert "[ALERT] High Disk Usage Detected on $HOST" "$MESSAGE"
    log "ALERT" "Disk alert mail sent"

else
    log "INFO" "All partitions OK — no alert triggered"
fi