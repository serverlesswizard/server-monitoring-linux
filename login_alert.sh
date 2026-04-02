#!/bin/bash
# Login Alert — SSH login monitoring with device identification
# Features: ISP/org info, unknown IP alerts, office hours check,
#           login history comparison, session duration on logout
#
# Deploy: ln -s /root/monitoring-scripts/login-alert.sh /etc/profile.d/login-alert.sh
#
# SETUP: Add your team's VPN IPs to device-map.txt:
#   <VPN_IP>  <DEVICE_NAME>  <PERSON_NAME>
#   10.8.0.1  DESKTOP-HSVWGD  John

ALERT_EMAIL="vishal.anand@xxxx.com"
DEVICE_MAP="/root/monitoring-scripts/device-map.txt"
IP_HISTORY="/root/monitoring-scripts/state/known_ips.txt"
SESSION_LOG="/root/monitoring-scripts/state/sessions.log"
HOST="$(hostname) ($(hostname -I | awk '{print $1}'))"
TIMESTAMP=$(date "+%Y-%m-%d %H:%M:%S")

# ─── Office hours (24hr format) ──────────────────────────
OFFICE_START=9    # 9 AM
OFFICE_END=19     # 7 PM
# Working days: 1=Mon, 2=Tue, 3=Wed, 4=Thu, 5=Fri  6=Sat
WORK_DAYS="1 2 3 4 5 6"

mkdir -p /root/monitoring-scripts/state

send_alert() {
    local SUBJECT=$1
    local MESSAGE=$2
    msmtp "$ALERT_EMAIL" <<EOF
Subject: $SUBJECT
To: $ALERT_EMAIL

$MESSAGE
EOF
}

# ─── Get login user & IP ──────────────────────────────────
LOGIN_USER="${PAM_USER:-$(whoami)}"
SOURCE_IP=$(echo "$SSH_CLIENT" | awk '{print $1}')
[ -z "$SOURCE_IP" ] && SOURCE_IP=$(echo "$SSH_CONNECTION" | awk '{print $1}')
[ -z "$SOURCE_IP" ] && SOURCE_IP="${PAM_RHOST:-}"
[ -z "$SOURCE_IP" ] && SOURCE_IP="Local/Console"

# ════════════════════════════════════════════════════════════
#  SESSION DURATION — handle logout event
# ════════════════════════════════════════════════════════════
if [ "${PAM_TYPE}" = "close" ]; then

    SESSION_START=$(grep "^${LOGIN_USER}|${SOURCE_IP}|" "$SESSION_LOG" 2>/dev/null | tail -1 | cut -d'|' -f3)

    if [ -n "$SESSION_START" ]; then
        START_EPOCH=$(date -d "$SESSION_START" +%s 2>/dev/null)
        END_EPOCH=$(date +%s)
        DURATION=$((END_EPOCH - START_EPOCH))

        HOURS=$((DURATION / 3600))
        MINUTES=$(( (DURATION % 3600) / 60 ))
        SECONDS=$((DURATION % 60))

        if [ "$HOURS" -gt 0 ]; then
            DURATION_STR="${HOURS}h ${MINUTES}m ${SECONDS}s"
        else
            DURATION_STR="${MINUTES}m ${SECONDS}s"
        fi

        MESSAGE="
========================================
  SESSION ENDED
========================================
  Server      : $HOST
  User        : $LOGIN_USER
  Source IP   : $SOURCE_IP
  Login Time  : $SESSION_START
  Logout Time : $TIMESTAMP
  Duration    : $DURATION_STR
========================================"

        send_alert "[LOGOUT] $LOGIN_USER session ended — Duration: $DURATION_STR" "$MESSAGE"
        sed -i "/^${LOGIN_USER}|${SOURCE_IP}|/d" "$SESSION_LOG" 2>/dev/null
    fi

    exit 0
fi

# ─── Log session start time ───────────────────────────────
echo "${LOGIN_USER}|${SOURCE_IP}|${TIMESTAMP}" >> "$SESSION_LOG"

# ════════════════════════════════════════════════════════════
#  DEVICE IDENTIFICATION
# ════════════════════════════════════════════════════════════

# ── Proper defaults — no "Unknown" shown in email ─────────
DEVICE_NAME="Not Identified"
PERSON_NAME="Not in device map"
DEVICE_SOURCE="Not in device-map.txt — add this IP to identify device"
SSH_CLIENT_APP="Not detected"
IS_KNOWN_IP="no"
IS_UNKNOWN_ALERT="no"
RDNS="N/A"
GEO_COUNTRY="N/A"
GEO_CITY="N/A"
GEO_ISP="N/A"
GEO_ORG="N/A"
FIRST_SEEN="no"
FIRST_SEEN_DATE="N/A"

if [ "$SOURCE_IP" != "Local/Console" ]; then

    # ─── 1. VPN Device Map ───────────────────────────────
    if [ -f "$DEVICE_MAP" ]; then
        MAP_ENTRY=$(grep "^${SOURCE_IP}[[:space:]]" "$DEVICE_MAP" 2>/dev/null | head -1)
        if [ -n "$MAP_ENTRY" ]; then
            DEVICE_NAME=$(echo "$MAP_ENTRY" | awk '{print $2}')
            PERSON_NAME=$(echo "$MAP_ENTRY" | awk '{print $3}')
            DEVICE_SOURCE="VPN Device Map ✓"
            IS_KNOWN_IP="yes"
        else
            DEVICE_SOURCE="⚠ IP not in device map"
            IS_UNKNOWN_ALERT="yes"
        fi
    fi

    # ─── 2. Reverse DNS fallback ──────────────────────────
    RDNS=$(dig +short +time=3 +tries=1 -x "$SOURCE_IP" 2>/dev/null | sed 's/\.$//' | head -1)
    [ -z "$RDNS" ] && RDNS=$(getent hosts "$SOURCE_IP" 2>/dev/null | awk '{print $2}' | head -1)
    [ -z "$RDNS" ] && RDNS="N/A"

    if [ "$DEVICE_NAME" = "Not Identified" ] && [ "$RDNS" != "N/A" ]; then
        DEVICE_NAME=$(echo "$RDNS" | cut -d'.' -f1)
        DEVICE_SOURCE="Reverse DNS (add to device-map.txt for reliability)"
    fi

    # ─── 3. SSH client app ────────────────────────────────
    # Sleep 1s to let journald write the login event before we read it
    sleep 1

    # Primary — journalctl client version string
    SSH_CLIENT_STR=$(journalctl -u ssh --no-pager -n 500 2>/dev/null \
        | grep "$SOURCE_IP" \
        | grep -iE "client version|preauth" \
        | grep -oiE "SSH-[0-9\.]+-[^ ]+" \
        | tail -1)

    # Fallback 1 — auth.log directly
    if [ -z "$SSH_CLIENT_STR" ]; then
        SSH_CLIENT_STR=$(grep "$SOURCE_IP" /var/log/auth.log 2>/dev/null \
            | grep -iE "client version" \
            | grep -oiE "SSH-[0-9\.]+-[^ ]+" \
            | tail -1)
    fi

    # Fallback 2 — journalctl Accepted line
    if [ -z "$SSH_CLIENT_STR" ]; then
        SSH_CLIENT_STR=$(journalctl -u ssh --no-pager -n 500 2>/dev/null \
            | grep "$SOURCE_IP" \
            | grep -i "Accepted" \
            | tail -1)
    fi

    if echo "$SSH_CLIENT_STR"   | grep -qi "putty";               then SSH_CLIENT_APP="PuTTY (Windows)"
    elif echo "$SSH_CLIENT_STR" | grep -qi "winscp";              then SSH_CLIENT_APP="WinSCP (Windows)"
    elif echo "$SSH_CLIENT_STR" | grep -qi "mobaxterm";           then SSH_CLIENT_APP="MobaXterm (Windows)"
    elif echo "$SSH_CLIENT_STR" | grep -qi "bitvise";             then SSH_CLIENT_APP="Bitvise SSH (Windows)"
    elif echo "$SSH_CLIENT_STR" | grep -qi "openssh for windows"; then SSH_CLIENT_APP="OpenSSH for Windows"
    elif echo "$SSH_CLIENT_STR" | grep -qi "openssh";             then SSH_CLIENT_APP="OpenSSH (Linux/Mac)"
    elif [ -n "$SSH_CLIENT_STR" ];                                then SSH_CLIENT_APP="$SSH_CLIENT_STR"
    else
        # Last resort — confirm at least it's an SSH session
        [ -n "$SSH_TTY" ] && SSH_CLIENT_APP="SSH Session (client version not captured)" \
                          || SSH_CLIENT_APP="Not detected"
    fi

    # ─── 4. Geolocation + ISP + Org ──────────────────────
    GEO_RAW=$(curl -s --max-time 5 "http://ip-api.com/json/${SOURCE_IP}?fields=country,city,isp,org,query" 2>/dev/null)
    GEO_COUNTRY=$(echo "$GEO_RAW" | grep -o '"country":"[^"]*"' | cut -d'"' -f4)
    GEO_CITY=$(echo "$GEO_RAW"    | grep -o '"city":"[^"]*"'    | cut -d'"' -f4)
    GEO_ISP=$(echo "$GEO_RAW"     | grep -o '"isp":"[^"]*"'     | cut -d'"' -f4)
    GEO_ORG=$(echo "$GEO_RAW"     | grep -o '"org":"[^"]*"'     | cut -d'"' -f4)

    [ -z "$GEO_COUNTRY" ] && GEO_COUNTRY="N/A"
    [ -z "$GEO_CITY" ]    && GEO_CITY="N/A"
    [ -z "$GEO_ISP" ]     && GEO_ISP="N/A"
    [ -z "$GEO_ORG" ]     && GEO_ORG="N/A"

    # ─── 5. IP history check ─────────────────────────────
    touch "$IP_HISTORY"
    FIRST_SEEN="yes"
    FIRST_SEEN_DATE=""

    if grep -q "^${SOURCE_IP}|" "$IP_HISTORY" 2>/dev/null; then
        FIRST_SEEN="no"
        FIRST_SEEN_DATE=$(grep "^${SOURCE_IP}|" "$IP_HISTORY" | cut -d'|' -f2 | head -1)
    else
        echo "${SOURCE_IP}|${TIMESTAMP}|${LOGIN_USER}" >> "$IP_HISTORY"
    fi
fi

# ════════════════════════════════════════════════════════════
#  OFFICE HOURS CHECK
# ════════════════════════════════════════════════════════════
CURRENT_HOUR=$(date +%-H)
CURRENT_DAY=$(date +%u)

AFTER_HOURS="no"
AFTER_HOURS_NOTE=""

if ! echo "$WORK_DAYS" | grep -qw "$CURRENT_DAY"; then
    AFTER_HOURS="yes"
    AFTER_HOURS_NOTE="⚠ Weekend login ($(date +%A))"
elif [ "$CURRENT_HOUR" -lt "$OFFICE_START" ] || [ "$CURRENT_HOUR" -ge "$OFFICE_END" ]; then
    AFTER_HOURS="yes"
    AFTER_HOURS_NOTE="⚠ Outside office hours (office: ${OFFICE_START}:00 - ${OFFICE_END}:00)"
else
    AFTER_HOURS_NOTE="Within office hours"
fi

# ─── Active sessions & login history ─────────────────────
ACTIVE_SESSIONS=$(who)
SESSION_COUNT=$(who | wc -l)
LAST_LOGINS=$(last "$LOGIN_USER" 2>/dev/null | head -6)

# ════════════════════════════════════════════════════════════
#  UNKNOWN IP — DEDICATED ALERT
# ════════════════════════════════════════════════════════════
if [ "$IS_UNKNOWN_ALERT" = "yes" ]; then

    UNKNOWN_MESSAGE="
========================================
  !! UNKNOWN IP LOGIN ALERT !!
========================================
  Server      : $HOST
  Time        : $TIMESTAMP
  Login User  : $LOGIN_USER
========================================

  This IP is NOT in your device-map.txt
  This could be an unauthorized access!

----------------------------------------
  IP Details
----------------------------------------
  Source IP     : $SOURCE_IP
  Reverse DNS   : $RDNS
  Country       : $GEO_COUNTRY
  City          : $GEO_CITY
  ISP           : $GEO_ISP
  Organization  : $GEO_ORG

----------------------------------------
  First Seen
----------------------------------------
$(if [ "$FIRST_SEEN" = "yes" ]; then
    echo "  ⚠ FIRST TIME this IP has ever logged in"
else
    echo "  Previously seen on: $FIRST_SEEN_DATE"
fi)

----------------------------------------
  Action Required
----------------------------------------
  1. Verify if this is a known team member
  2. If unknown — block IP immediately:
     ufw deny from $SOURCE_IP to any
  3. Add to device-map.txt if legitimate:
     $SOURCE_IP  DEVICE-NAME  PersonName

----------------------------------------
  Active Sessions ($SESSION_COUNT total)
----------------------------------------
$ACTIVE_SESSIONS

========================================"

    send_alert "[UNKNOWN IP] Unrecognized login on $HOST from $SOURCE_IP — $GEO_CITY, $GEO_COUNTRY" "$UNKNOWN_MESSAGE"
fi

# ════════════════════════════════════════════════════════════
#  BUILD ALERT SUBJECT
# ════════════════════════════════════════════════════════════
SUBJECT_PREFIX="[LOGIN]"
[ "$IS_UNKNOWN_ALERT" = "yes" ] && SUBJECT_PREFIX="[UNKNOWN IP]"
[ "$AFTER_HOURS" = "yes" ]      && SUBJECT_PREFIX="[AFTER HOURS LOGIN]"
[ "$IS_UNKNOWN_ALERT" = "yes" ] && [ "$AFTER_HOURS" = "yes" ] && SUBJECT_PREFIX="[WARNING] Unknown IP + After Hours"

# ════════════════════════════════════════════════════════════
#  BUILD EMAIL
# ════════════════════════════════════════════════════════════
MESSAGE="
========================================
  SERVER LOGIN ALERT
========================================
  Server      : $HOST
  Time        : $TIMESTAMP
  Login User  : $LOGIN_USER
========================================

----------------------------------------
  Device Info
----------------------------------------
  Device Name   : $DEVICE_NAME
  Person        : $PERSON_NAME
  SSH Client    : $SSH_CLIENT_APP
  Identified By : $DEVICE_SOURCE

----------------------------------------
  Connection Details
----------------------------------------
  Source IP     : $SOURCE_IP
  Reverse DNS   : $RDNS
  Country       : $GEO_COUNTRY
  City          : $GEO_CITY
  ISP           : $GEO_ISP
  Organization  : $GEO_ORG

----------------------------------------
  Login Time Analysis
----------------------------------------
  Login Time    : $TIMESTAMP
  Office Hours  : $AFTER_HOURS_NOTE
  Day           : $(date +%A)

----------------------------------------
  IP History
----------------------------------------$(
if [ "$FIRST_SEEN" = "yes" ]; then
    echo "
  ⚠ FIRST TIME this IP has logged in
  First Seen  : $TIMESTAMP"
else
    echo "
  ✓ Known IP — first seen on $FIRST_SEEN_DATE"
fi
)

----------------------------------------
  Active Sessions on Server ($SESSION_COUNT total)
----------------------------------------
$ACTIVE_SESSIONS

----------------------------------------
  Last 5 Logins for '$LOGIN_USER'
----------------------------------------
$LAST_LOGINS

========================================"

send_alert "$SUBJECT_PREFIX $LOGIN_USER logged in from $DEVICE_NAME ($SOURCE_IP) — $GEO_CITY, $GEO_COUNTRY" "$MESSAGE"