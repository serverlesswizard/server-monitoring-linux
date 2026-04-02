#!/bin/bash

# ─────────────────────────────────────────────────────────
#  DAILY DISK USAGE REPORT
#  Sends a full disk usage report email every day.
#  Recommended cron: 0 8 * * * /path/to/disk_report.sh
# ─────────────────────────────────────────────────────────

# ─── Run at lowest I/O and CPU priority ──────────────────
ionice -c 3 -p $$
renice -n 19 -p $$ > /dev/null 2>&1

ALERT_EMAIL="vishal.anand@xxxx.com"
LOG_FILE="/var/log/disk_report.log"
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

# ─── Disk Partition Table ─────────────────────────────────
DISK_TABLE=$(df -h -x tmpfs -x devtmpfs -x squashfs | awk '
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
}')

# ─── Inode Usage Table ────────────────────────────────────
INODE_TABLE=$(df -i -x tmpfs -x devtmpfs -x squashfs | awk '
BEGIN {
    sep = "+------------------------+-----------+-----------+-----------+-------+-------------------+"
    printf "%s\n", sep
    printf "| %-22s | %9s | %9s | %9s | %5s | %-17s |\n", \
        "FILESYSTEM", "INODES", "USED", "FREE", "USE%", "MOUNT"
    printf "%s\n", sep
}
NR>1 {
    printf "| %-22s | %9s | %9s | %9s | %5s | %-17s |\n", \
        substr($1,1,22), $2, $3, $4, $5, substr($6,1,17)
}
END {
    printf "+------------------------+-----------+-----------+-----------+-------+-------------------+\n"
}')

# ─── Top 10 Largest Directories ──────────────────────────
TOP_DIRS=$(ionice -c 3 du -h --max-depth=2 / 2>/dev/null | sort -rh | head -10 | awk '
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
}')

# ─── Build Report ─────────────────────────────────────────
REPORT="
========================================
  DAILY DISK USAGE REPORT
========================================
  Host      : $HOST
  Time      : $TIMESTAMP
========================================

----------------------------------------
  All Disk Partitions
----------------------------------------
$DISK_TABLE

----------------------------------------
  Inode Usage
----------------------------------------
$INODE_TABLE

----------------------------------------
  Top 10 Largest Directories
----------------------------------------
$TOP_DIRS

========================================"

send_mail "[DAILY REPORT] Disk Usage Report on $HOST" "$REPORT"
log "INFO" "Daily disk report sent"