#!/bin/bash
set -e

# Runaway Process Killer - Uninstallation Script

echo "============================================"
echo "Runaway Process Killer - Uninstallation"
echo "============================================"
echo ""

if [ "$EUID" -ne 0 ]; then
    echo "Error: please run as root (sudo ./uninstall.sh)"
    exit 1
fi

read -p "This will remove earlyoom and monit. Continue? [y/N] " -n 1 -r
echo ""
if [[ ! $REPLY =~ ^[Yy]$ ]]; then
    echo "Aborted."
    exit 0
fi

echo "[1/6] Stopping services..."
systemctl stop runaway-killer-health.timer 2>/dev/null || true
systemctl stop earlyoom monit 2>/dev/null || true

echo "[2/6] Disabling services..."
systemctl disable runaway-killer-health.timer 2>/dev/null || true
systemctl disable earlyoom monit 2>/dev/null || true

echo "[3/6] Removing keepalive cron..."
crontab -l 2>/dev/null | grep -v "keepalive-critical.sh" | crontab - || true

echo "[4/6] Removing systemd units..."
rm -f /etc/systemd/system/runaway-killer-health.service
rm -f /etc/systemd/system/runaway-killer-health.timer
systemctl daemon-reload

echo "[5/6] Removing scripts and configs..."
rm -f /usr/local/bin/kill-top-cpu.sh
rm -f /usr/local/bin/kill-runaway-proc.sh
rm -f /usr/local/bin/kill-orphan-claude.sh
rm -f /usr/local/bin/keepalive-critical.sh
rm -f /usr/local/bin/runaway-killer-healthcheck.sh
rm -f /etc/monit/conf.d/cpu-killer
rm -f /etc/monit/conf.d/runaway-proc-killer
rm -f /etc/monit/conf.d/orphan-claude-killer
rm -f /etc/default/runaway-killer
rm -rf /var/www/runaway-killer-health

echo "[6/6] Removing packages..."
apt-get remove -y earlyoom monit

echo ""
echo "============================================"
echo "Uninstallation Complete"
echo "============================================"
echo ""
echo "Note: /etc/default/earlyoom and /etc/monit/monitrc may still exist."
echo "Remove manually if needed:"
echo "  sudo rm -f /etc/default/earlyoom"
echo "  sudo apt purge monit"
echo ""
