#!/usr/bin/env bash
# Shared compose helpers for start.sh and stop.sh.

resolve_compose_cmd() {
  local root_dir="$1"
  if [[ -x "${root_dir}/backend/.venv/bin/podman-compose" ]]; then
    COMPOSE_CMD=("${root_dir}/backend/.venv/bin/podman-compose")
  elif command -v podman-compose >/dev/null 2>&1; then
    COMPOSE_CMD=("podman-compose")
  elif command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
    COMPOSE_CMD=("docker" "compose")
  elif command -v podman >/dev/null 2>&1 && podman compose version >/dev/null 2>&1; then
    COMPOSE_CMD=("podman" "compose")
  else
    echo "ERROR: No compose tool found (checked backend/.venv/bin/podman-compose, podman-compose, docker compose, podman compose)." >&2
    return 1
  fi
}

compose_down() {
  local wipe_volumes="${1:-0}"
  if [[ "${wipe_volumes}" == "1" ]]; then
    "${COMPOSE_CMD[@]}" down -t 3 -v --remove-orphans
  else
    "${COMPOSE_CMD[@]}" down -t 3 --remove-orphans
  fi
}
