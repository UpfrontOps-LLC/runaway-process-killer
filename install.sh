#!/bin/bash
set -e

# Runaway Process Killer - Installation Script
# Protects against CPU and RAM runaway processes on Ubuntu servers.
#
# Layers installed:
#   - earlyoom            kills highest-mem process when free RAM < N%
#   - monit cpu-killer    kills/restarts top CPU consumer when system CPU > N% sustained
#   - monit runaway-proc  kills any single process whose lifetime CPU% and runtime exceed thresholds
#   - monit orphan-claude kills claude processes with no TTY or PPID=1
#   - keepalive cron      restarts monit/earlyoom every 2m if they are not active
#   - health timer        writes /var/www/runaway-killer-health/healthz.json every 30s
#                         for external monitors (GitHub Actions, Cloudflare Worker)

echo "============================================"
echo "Runaway Process Killer - Installation"
echo "============================================"
echo ""

if [ "$EUID" -ne 0 ]; then
    echo "Error: please run as root (sudo ./install.sh)"
    exit 1
fi

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

# Defaults can be overridden via env. Values land in /etc/default/runaway-killer.
CPU_CYCLES="${CPU_CYCLES:-3}"
SYS_CPU_THRESHOLD="${SYS_CPU_THRESHOLD:-80}"
RUNAWAY_CPU_PCT="${RUNAWAY_CPU_PCT:-80}"
RUNAWAY_ETIME_SECS="${RUNAWAY_ETIME_SECS:-3600}"
RAM_THRESHOLD="${RAM_THRESHOLD:-5}"
SWAP_THRESHOLD="${SWAP_THRESHOLD:-5}"

echo "Configuration:"
echo "  System CPU: kill after ${CPU_CYCLES} cycles of ${SYS_CPU_THRESHOLD}%+"
echo "  Per-process: kill if pcpu >= ${RUNAWAY_CPU_PCT}% AND etime >= ${RUNAWAY_ETIME_SECS}s"
echo "  RAM: kill when free < ${RAM_THRESHOLD}%"
echo "  Swap: kill when free < ${SWAP_THRESHOLD}%"
echo ""

# Packages
echo "[1/10] Installing packages..."
export DEBIAN_FRONTEND=noninteractive
dpkg --configure -a 2>/dev/null || true
apt-get update -qq
apt-get install -y -qq earlyoom monit

# Shared env file
echo "[2/10] Installing /etc/default/runaway-killer..."
cp "$SCRIPT_DIR/config/runaway-killer.env" /etc/default/runaway-killer
chmod 644 /etc/default/runaway-killer

# earlyoom
echo "[3/10] Configuring earlyoom..."
cat > /etc/default/earlyoom << EOF
# earlyoom configuration, managed by runaway-process-killer
EARLYOOM_ARGS="-m ${RAM_THRESHOLD} -s ${SWAP_THRESHOLD} --avoid '(^|/)(init|systemd|sshd)\$' -r 60"
EOF

# monit daemon interval + HTTP interface
echo "[4/10] Configuring monit daemon..."
if grep -q "^set daemon" /etc/monit/monitrc; then
    sed -i 's/^set daemon.*/set daemon 60/' /etc/monit/monitrc
else
    sed -i '1i set daemon 60' /etc/monit/monitrc
fi
if ! grep -q "^set httpd port 2812" /etc/monit/monitrc; then
    cat >> /etc/monit/monitrc << 'EOF'

# HTTP interface for monit status command
set httpd port 2812 and
    use address localhost
    allow localhost
    allow admin:monit
EOF
fi

# Kill scripts
echo "[5/10] Installing kill scripts..."
cp "$SCRIPT_DIR/scripts/kill-top-cpu.sh"       /usr/local/bin/kill-top-cpu.sh
cp "$SCRIPT_DIR/scripts/kill-runaway-proc.sh"  /usr/local/bin/kill-runaway-proc.sh
cp "$SCRIPT_DIR/scripts/kill-orphan-claude.sh" /usr/local/bin/kill-orphan-claude.sh
cp "$SCRIPT_DIR/scripts/keepalive-critical.sh" /usr/local/bin/keepalive-critical.sh
cp "$SCRIPT_DIR/scripts/runaway-killer-healthcheck.sh" /usr/local/bin/runaway-killer-healthcheck.sh
chmod +x /usr/local/bin/kill-top-cpu.sh \
         /usr/local/bin/kill-runaway-proc.sh \
         /usr/local/bin/kill-orphan-claude.sh \
         /usr/local/bin/keepalive-critical.sh \
         /usr/local/bin/runaway-killer-healthcheck.sh

# monit rules
echo "[6/10] Installing monit rules..."
cat > /etc/monit/conf.d/cpu-killer << EOF
check system \$HOST
  if cpu usage > ${SYS_CPU_THRESHOLD}% for ${CPU_CYCLES} cycles then exec "/usr/local/bin/kill-top-cpu.sh"
EOF
cp "$SCRIPT_DIR/config/runaway-proc-killer.conf"  /etc/monit/conf.d/runaway-proc-killer
cp "$SCRIPT_DIR/config/orphan-claude-killer.conf" /etc/monit/conf.d/orphan-claude-killer

# keepalive cron
echo "[7/10] Installing keepalive cron..."
( crontab -l 2>/dev/null | grep -v "keepalive-critical.sh" ; \
  echo "*/2 * * * * /usr/local/bin/keepalive-critical.sh" ) | crontab -

# Health timer
echo "[8/10] Installing health timer + endpoint dir..."
mkdir -p /var/www/runaway-killer-health
cp "$SCRIPT_DIR/config/runaway-killer-health.service" /etc/systemd/system/
cp "$SCRIPT_DIR/config/runaway-killer-health.timer"   /etc/systemd/system/
systemctl daemon-reload

# Enable + start services
echo "[9/10] Enabling and starting services..."
systemctl enable earlyoom monit runaway-killer-health.timer
systemctl restart earlyoom monit
systemctl restart runaway-killer-health.timer

# Verify
echo "[10/10] Verifying..."
sleep 2
echo ""
echo "============================================"
echo "Installation Complete"
echo "============================================"
echo ""
/usr/local/bin/runaway-killer-healthcheck.sh | python3 -m json.tool 2>/dev/null || /usr/local/bin/runaway-killer-healthcheck.sh
echo ""
echo "External monitoring (set up separately):"
echo "  GitHub Actions:    .github/workflows/healthcheck.yml (needs HEALTH_URL secret)"
echo "  Cloudflare Worker: cloudflare-worker/ (see its README)"
echo ""
echo "Status: sudo /usr/local/bin/runaway-killer-healthcheck.sh"
echo "Logs:   journalctl --since '1 hour ago' | grep -E 'cpu-killer|earlyoom|orphan-claude|runaway-proc'"
