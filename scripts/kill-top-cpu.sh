#!/bin/bash
# Kill top CPU consumers — Docker-aware, multi-process, loop-until-clear
# Triggered by monit when sustained CPU > 80%

LOG_TAG="monit cpu-killer"
PROTECTED="(PID|systemd|sshd|monit|earlyoom|dockerd|containerd|tailscaled|datadog-agent|bash|ps|awk|grep|head|kill-top-cpu)"
MAX_ROUNDS=3
KILL_COUNT=3
COOLDOWN=10
CPU_THRESHOLD=80

logger "$LOG_TAG: Triggered — starting sustained overload mitigation"

get_cpu_usage() {
    # Grab idle% from top, compute usage
    local idle
    idle=$(top -bn1 | awk '/Cpu\(s\)/ {print $8}' | tr -d '%,id')
    echo "100 - ${idle:-0}" | bc 2>/dev/null || echo "99"
}

get_container_for_pid() {
    # Returns container ID if PID lives inside a Docker container, empty otherwise
    local pid=$1
    local cgroup_file="/proc/$pid/cgroup"
    [ -f "$cgroup_file" ] || return
    local container_id
    container_id=$(grep -oP 'docker-\K[a-f0-9]{64}' "$cgroup_file" 2>/dev/null | head -1)
    if [ -z "$container_id" ]; then
        container_id=$(grep -oP '/docker/\K[a-f0-9]{64}' "$cgroup_file" 2>/dev/null | head -1)
    fi
    [ -n "$container_id" ] && echo "$container_id"
}

for round in $(seq 1 $MAX_ROUNDS); do
    CPU_NOW=$(get_cpu_usage)
    logger "$LOG_TAG: Round $round/$MAX_ROUNDS — CPU at ${CPU_NOW}%"

    if [ "${CPU_NOW%.*}" -lt "$CPU_THRESHOLD" ] 2>/dev/null; then
        logger "$LOG_TAG: CPU below ${CPU_THRESHOLD}% — standing down"
        exit 0
    fi

    # Get top N CPU consumers excluding protected processes
    TOP_LINES=$(ps -eo pid,comm,%cpu --sort=-%cpu | grep -v -E "$PROTECTED" | head -"$KILL_COUNT")

    if [ -z "$TOP_LINES" ]; then
        logger "$LOG_TAG: No killable processes found"
        break
    fi

    RESTARTED_CONTAINERS=""

    while IFS= read -r line; do
        PID=$(echo "$line" | awk '{print $1}')
        COMM=$(echo "$line" | awk '{print $2}')
        CPU_PCT=$(echo "$line" | awk '{print $3}')

        [ -z "$PID" ] && continue

        CONTAINER_ID=$(get_container_for_pid "$PID")

        if [ -n "$CONTAINER_ID" ]; then
            SHORT_ID="${CONTAINER_ID:0:12}"
            # Avoid restarting the same container twice in one round
            if echo "$RESTARTED_CONTAINERS" | grep -q "$SHORT_ID"; then
                continue
            fi
            CONTAINER_NAME=$(docker inspect --format '{{.Name}}' "$CONTAINER_ID" 2>/dev/null | sed 's|^/||')
            logger "$LOG_TAG: Restarting Docker container $CONTAINER_NAME ($SHORT_ID) — process '$COMM' PID=$PID at ${CPU_PCT}% CPU"
            docker restart --time 10 "$CONTAINER_ID" 2>/dev/null
            RESTARTED_CONTAINERS="$RESTARTED_CONTAINERS $SHORT_ID"
        else
            logger "$LOG_TAG: Killing process '$COMM' PID=$PID at ${CPU_PCT}% CPU (host process)"
            kill -9 "$PID" 2>/dev/null
        fi
    done <<< "$TOP_LINES"

    if [ "$round" -lt "$MAX_ROUNDS" ]; then
        logger "$LOG_TAG: Waiting ${COOLDOWN}s before re-check..."
        sleep "$COOLDOWN"
    fi
done

CPU_FINAL=$(get_cpu_usage)
logger "$LOG_TAG: Finished $MAX_ROUNDS rounds — CPU now at ${CPU_FINAL}%"
