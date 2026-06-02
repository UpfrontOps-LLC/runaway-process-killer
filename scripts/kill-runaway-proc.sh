#!/bin/bash
# kill-runaway-proc.sh
# Detects single-process CPU runaways that escape the system-wide threshold.
# A process at 100-200% CPU on a 4-core box only puts system CPU at 25-50%,
# so monit's "cpu usage > 80%" rule never fires. This script catches that
# class of runaway by looking at per-process lifetime-avg CPU and elapsed time.
#
# Sourced config: /etc/default/runaway-killer
# Triggered by:   monit conf.d/runaway-proc-killer (every 5 cycles)

set -u

CONFIG=/etc/default/runaway-killer
[ -r "$CONFIG" ] && . "$CONFIG"

: "${RUNAWAY_CPU_PCT:=80}"
: "${RUNAWAY_ETIME_SECS:=3600}"
: "${PROTECTED_COMMS:=systemd|sshd|monit|earlyoom|dockerd|containerd|tailscaled|caddy|nginx|bash|ps|awk|grep|head}"

LOG_TAG="runaway-proc-killer"
DRY_RUN="${DRY_RUN:-0}"

is_protected() {
    local comm=$1
    # Kernel threads have comm in brackets or start with k* and PPID 2.
    case "$comm" in
        kthread*|kworker*|ksoftirqd*|migration*|rcu_*|watchdog*|kcompactd*|kswapd*|kintegrityd*|kblockd*|khungtaskd*|oom_reaper) return 0 ;;
    esac
    echo "$comm" | grep -qE "^(${PROTECTED_COMMS})$"
}

# ps -eo pid=,ppid=,comm=,pcpu=,etimes=
# pcpu is lifetime average CPU%, etimes is elapsed seconds since process start.
mapfile -t LINES < <(ps -eo pid=,ppid=,comm=,pcpu=,etimes= --no-headers 2>/dev/null \
    | awk -v cpu="$RUNAWAY_CPU_PCT" -v et="$RUNAWAY_ETIME_SECS" '
        {
            # comm can contain spaces? ps comm truncates and replaces; safe to use $3.
            pid=$1; ppid=$2; comm=$3; pcpu=$4; etimes=$5;
            # Drop fractional part for integer compare.
            cpu_i=int(pcpu+0);
            if (cpu_i >= cpu && etimes+0 >= et) print pid, ppid, comm, pcpu, etimes;
        }')

KILLED=0
for line in "${LINES[@]}"; do
    [ -z "$line" ] && continue
    PID=$(echo "$line" | awk '{print $1}')
    PARENT=$(echo "$line" | awk '{print $2}')
    COMM=$(echo "$line" | awk '{print $3}')
    CPU=$(echo "$line" | awk '{print $4}')
    ETIME=$(echo "$line" | awk '{print $5}')

    # Skip kernel threads (PPID=2 on Linux)
    [ "$PARENT" = "2" ] && continue
    is_protected "$COMM" && continue

    # Best-effort cgroup lookup to mention container.
    CGROUP=""
    if [ -r "/proc/$PID/cgroup" ]; then
        CGROUP=$(grep -oE 'docker-[a-f0-9]{12}|kubepods[^[:space:]]*' "/proc/$PID/cgroup" 2>/dev/null | head -1)
    fi

    if [ "$DRY_RUN" = "1" ]; then
        logger -t "$LOG_TAG" "DRY_RUN would kill PID=$PID comm=$COMM cpu=${CPU}% etime=${ETIME}s cgroup=${CGROUP:-host}"
        echo "DRY_RUN PID=$PID comm=$COMM cpu=${CPU}% etime=${ETIME}s"
        continue
    fi

    logger -t "$LOG_TAG" "Killing runaway PID=$PID comm=$COMM cpu=${CPU}% etime=${ETIME}s cgroup=${CGROUP:-host}"
    # Graceful first, then force.
    kill -TERM "$PID" 2>/dev/null
    sleep 3
    if kill -0 "$PID" 2>/dev/null; then
        kill -KILL "$PID" 2>/dev/null
        logger -t "$LOG_TAG" "SIGTERM ignored, sent SIGKILL to PID=$PID"
    fi
    KILLED=$((KILLED + 1))
done

[ "$KILLED" -gt 0 ] && logger -t "$LOG_TAG" "Killed $KILLED runaway process(es)"
exit 0
