#!/usr/bin/env bash
# Keepalive for critical services that may be explicitly stopped or hit StartLimitBurst.
# Runs via cron every 2 minutes.

TAG="keepalive-critical"

for unit in monit earlyoom; do
    if ! systemctl is-active --quiet "$unit"; then
        # Reset failure counter so systemd doesn't refuse to start due to StartLimitBurst
        systemctl reset-failed "$unit" 2>/dev/null
        systemctl start "$unit"
        logger -t "$TAG" "Restarted $unit (was not active)"
    fi
done
