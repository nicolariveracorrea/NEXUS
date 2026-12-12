#!/usr/bin/env bash
# Fast static checks that do not need a running database.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"

section "Bash syntax"
mapfile -t shell_files < <(
  find "$NEXUS_ROOT/scripts" "$NEXUS_ROOT/datastage/scripts" "$NEXUS_ROOT/odi/scripts" \
    -type f -name '*.sh' 2>/dev/null | sort
)
for file in "${shell_files[@]}"; do
  bash -n "$file"
  printf '  ok %s\n' "${file#"$NEXUS_ROOT"/}"
done

section "Python compile"
python3 -m py_compile "$NEXUS_ROOT/data/generator/generate.py"
printf '  ok data/generator/generate.py\n'

section "JSON files"
if command -v node >/dev/null 2>&1; then
  while IFS= read -r file; do
    node -e 'JSON.parse(require("fs").readFileSync(process.argv[1], "utf8"))' "$file"
    printf '  ok %s\n' "${file#"$NEXUS_ROOT"/}"
  done < <(find "$NEXUS_ROOT" \
    \( -path '*/node_modules' -o -path "$NEXUS_ROOT/.git" -o -path "$NEXUS_ROOT/.data" \
       -o -path "$NEXUS_ROOT/logs" -o -path "$NEXUS_ROOT/data/archive" \
       -o -path "$NEXUS_ROOT/data/landing" -o -path "$NEXUS_ROOT/data/.rendered" \) -prune \
    -o -type f -name '*.json' -print | sort)
else
  log_warn "node not found, skipping JSON parse"
fi

section "docker compose"
if command -v docker >/dev/null 2>&1 && docker compose version >/dev/null 2>&1; then
  env_file="$NEXUS_ROOT/.env"
  if [[ ! -f "$env_file" ]]; then
    env_file="$NEXUS_ROOT/.env.example"
  fi
  if docker compose --project-directory "$NEXUS_ROOT" --env-file "$env_file" \
      -f "$NEXUS_ROOT/docker-compose.yml" config >/dev/null; then
    log_ok "docker-compose.yml is valid"
  else
    log_error "docker compose config failed"
    exit 1
  fi
else
  log_warn "docker compose not available, skipping compose validation"
fi

log_ok "static checks passed"
