#!/usr/bin/env bash
# Shared helpers for the NEXUS local lab. Sourced, never executed directly.

NEXUS_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
export NEXUS_ROOT

# Load the local environment exactly once.
if [[ -f "$NEXUS_ROOT/.env" ]]; then
  set -a
  # shellcheck disable=SC1091
  source "$NEXUS_ROOT/.env"
  set +a
fi

if [[ -t 1 ]]; then
  C_RESET=$'\033[0m'
  C_BOLD=$'\033[1m'
  C_BLUE=$'\033[34m'
  C_GREEN=$'\033[32m'
  C_YELLOW=$'\033[33m'
  C_RED=$'\033[31m'
else
  C_RESET="" C_BOLD="" C_BLUE="" C_GREEN="" C_YELLOW="" C_RED=""
fi

log_line() {
  local level="$1" color="$2"
  shift 2
  printf '%s %s[%-5s]%s %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$color" "$level" "$C_RESET" "$*"
}

log_info()  { log_line INFO  "$C_BLUE"   "$@"; }
log_ok()    { log_line OK    "$C_GREEN"  "$@"; }
log_warn()  { log_line WARN  "$C_YELLOW" "$@"; }
log_error() { log_line ERROR "$C_RED"    "$@" >&2; }

die() {
  log_error "$*"
  exit 1
}

section() {
  printf '\n%s== %s ==%s\n' "$C_BOLD" "$*" "$C_RESET"
}

require_cmd() {
  local cmd
  for cmd in "$@"; do
    command -v "$cmd" >/dev/null 2>&1 || die "required command not found: $cmd"
  done
}

require_env() {
  local name
  for name in "$@"; do
    if [[ -z "${!name:-}" ]]; then
      die "missing required variable $name (copy .env.example to .env and edit it)"
    fi
  done
}

require_env_file() {
  [[ -f "$NEXUS_ROOT/.env" ]] || die "missing .env; run 'make bootstrap' or copy .env.example to .env"
}

validate_date() {
  local value="$1"
  [[ "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || die "invalid date '$value' (expected YYYY-MM-DD)"
  date -d "$value" +%F >/dev/null 2>&1 || die "invalid calendar date '$value'"
  [[ "$(date -d "$value" +%F)" == "$value" ]] || die "invalid calendar date '$value'"
}

validate_oracle_password() {
  local name="$1" value="${!1:-}"
  [[ "$value" =~ ^[A-Za-z0-9]+$ ]] \
    || die "$name must be alphanumeric (Oracle sqlplus CONNECT limitation in this lab)"
}

sql_escape() {
  printf '%s' "$1" | sed "s/'/''/g"
}

sha256_file() {
  sha256sum "$1" | awk '{print $1}'
}

file_size() {
  stat -c '%s' "$1"
}

file_rows() {
  awk 'END {print NR}' "$1"
}

dc() {
  docker compose \
    --project-directory "$NEXUS_ROOT" \
    --env-file "$NEXUS_ROOT/.env" \
    -f "$NEXUS_ROOT/docker-compose.yml" \
    "$@"
}

docker_ready() {
  docker info >/dev/null 2>&1
}

git_commit() {
  git -C "$NEXUS_ROOT" rev-parse --short HEAD 2>/dev/null || printf 'unknown'
}

now_utc() {
  date -u '+%Y-%m-%d %H:%M:%S'
}

ensure_dir() {
  mkdir -p "$1"
}

ensure_runtime_dirs() {
  ensure_dir "$NEXUS_ROOT/logs"
  ensure_dir "$NEXUS_ROOT/data/archive"
  ensure_dir "$NEXUS_ROOT/data/landing"
  ensure_dir "$NEXUS_ROOT/data/pos"
  # Oracle's external-table access driver writes .log/.bad files here.
  # This is a local dev directory, never exposed to the network.
  chmod 0777 "$NEXUS_ROOT/data/landing"
}

render_template() {
  local template="$1" output="$2"
  shift 2
  require_cmd python3
  python3 - "$template" "$output" "$@" <<'PY'
import pathlib
import sys

template = pathlib.Path(sys.argv[1])
output = pathlib.Path(sys.argv[2])
text = template.read_text(encoding="utf-8")
pairs = sys.argv[3:]
if len(pairs) % 2 != 0:
    raise SystemExit("render_template expects key/value pairs")
for index in range(0, len(pairs), 2):
    text = text.replace(pairs[index], pairs[index + 1])
if "__" in text:
    leftover = sorted({part for part in text.split() if part.startswith("__") and part.endswith("__")})
    if leftover:
        raise SystemExit(f"unrendered placeholders: {', '.join(leftover)}")
output.parent.mkdir(parents=True, exist_ok=True)
output.write_text(text, encoding="utf-8")
PY
}
