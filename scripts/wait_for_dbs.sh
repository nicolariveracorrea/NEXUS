#!/usr/bin/env bash
# Wait until all three database healthchecks are green.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"

require_env_file
require_cmd docker
docker_ready || die "Docker is not reachable for this user"

if ! docker inspect "$ORACLE_CONTAINER" >/dev/null 2>&1; then
  die "containers are not created; run 'make up' first"
fi

wait_for_dbs || die "databases did not become healthy"
log_info "Oracle service: $ORACLE_LOCAL_SERVICE"
