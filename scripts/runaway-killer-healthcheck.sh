#!/bin/bash
# runaway-killer-healthcheck.sh
# Emits a JSON status payload and exits 0 if all guards are healthy, 1 otherwise.
# Designed for:
#   - local sanity ('runaway-killer-healthcheck')
#   - HTTP health endpoint (called by Caddy via exec / xcaddy reverse-proxy, or
#     by a tiny socat/python http listener; see install.sh)
#   - external monitors (GitHub Actions, Cloudflare Worker)

set -u

CONFIG=/etc/default/runaway-killer
[ -r "$CONFIG" ] && . "$CONFIG"

OK=1
declare -A STATUS

check_service() {
    local svc=$1
    if systemctl is-active --quiet "$svc"; then
        STATUS[$svc]="active"
    else
        STATUS[$svc]="inactive"
        OK=0
    fi
}

check_file() {
    local key=$1 path=$2
    if [ -x "$path" ]; then
        STATUS[$key]="present"
    else
        STATUS[$key]="missing"
        OK=0
    fi
}

check_monit_rule() {
    local rule=$1 path=$2
    if [ -r "$path" ]; then
        STATUS[$rule]="present"
    else
        STATUS[$rule]="missing"
        OK=0
    fi
}

check_service earlyoom
check_service monit
check_file kill_top_cpu       /usr/local/bin/kill-top-cpu.sh
check_file kill_runaway_proc  /usr/local/bin/kill-runaway-proc.sh
check_file kill_orphan_claude /usr/local/bin/kill-orphan-claude.sh
check_file keepalive          /usr/local/bin/keepalive-critical.sh
check_monit_rule cpu_killer           /etc/monit/conf.d/cpu-killer
check_monit_rule runaway_proc_killer  /etc/monit/conf.d/runaway-proc-killer
check_monit_rule orphan_claude_killer /etc/monit/conf.d/orphan-claude-killer

# Check keepalive cron is present
if crontab -l 2>/dev/null | grep -qF "keepalive-critical.sh"; then
    STATUS[keepalive_cron]="present"
else
    STATUS[keepalive_cron]="missing"
    OK=0
fi

# Resource snapshot (informational, doesn't affect OK status)
LOAD_1=$(awk '{print $1}' /proc/loadavg 2>/dev/null)
LOAD_5=$(awk '{print $2}' /proc/loadavg 2>/dev/null)
LOAD_15=$(awk '{print $3}' /proc/loadavg 2>/dev/null)
MEM_AVAIL_PCT=$(awk '/MemAvailable/ {a=$2} /MemTotal/ {t=$2} END {if (t>0) printf "%.1f", a/t*100; else print "0"}' /proc/meminfo)
SWAP_FREE_PCT=$(awk '/SwapTotal/ {t=$2} /SwapFree/ {f=$2} END {if (t>0) printf "%.1f", f/t*100; else print "100"}' /proc/meminfo)

# Build JSON
printf '{'
printf '"ok":%s,' "$([ $OK -eq 1 ] && echo true || echo false)"
printf '"host":"%s",' "$(hostname)"
printf '"ts":"%s",' "$(date -u +%Y-%m-%dT%H:%M:%SZ)"
printf '"load":{"1m":%s,"5m":%s,"15m":%s},' "${LOAD_1:-0}" "${LOAD_5:-0}" "${LOAD_15:-0}"
printf '"mem_avail_pct":%s,' "${MEM_AVAIL_PCT:-0}"
printf '"swap_free_pct":%s,' "${SWAP_FREE_PCT:-100}"
printf '"checks":{'
first=1
for k in "${!STATUS[@]}"; do
    [ $first -eq 0 ] && printf ','
    printf '"%s":"%s"' "$k" "${STATUS[$k]}"
    first=0
done
printf '}'
printf '}\n'

exit $([ $OK -eq 1 ] && echo 0 || echo 1)
