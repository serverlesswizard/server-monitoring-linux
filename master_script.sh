#!/bin/bash
# Calls all scripts
SCRIPTS_DIR="/root/monitoring-scripts"

bash "$SCRIPTS_DIR/app_logs.sh"
bash "$SCRIPTS_DIR/db_alert.sh"
bash "$SCRIPTS_DIR/db_report.sh"
bash "$SCRIPTS_DIR/disk_alert.sh"
bash "$SCRIPTS_DIR/disk_report.sh"
bash "$SCRIPTS_DIR/performance_alert.sh"
bash "$SCRIPTS_DIR/performance_report.sh"
bash "$SCRIPTS_DIR/login_alert.sh"
bash "$SCRIPTS_DIR/security.sh"
bash "$SCRIPTS_DIR/service_monitor.sh"
bash "$SCRIPTS_DIR/web_server.sh"
