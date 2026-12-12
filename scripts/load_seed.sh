#!/usr/bin/env bash
# Reload the generated source schemas from the committed seed SQL.
# Destructive on the SOURCE systems only (CRM customers, ERP tables).
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"

require_env_file
require_env MYSQL_PASSWORD POSTGRES_PASSWORD
require_cmd docker
docker_ready || die "Docker is not reachable for this user"
assert_dbs_healthy

section "Reload source seeds"
log_warn "this deletes and reinserts the CRM/ERP demo data; the Oracle warehouse is untouched"
mysql_file "$NEXUS_ROOT/docker/mysql/initdb/10_data.sql"
log_ok "CRM customers reloaded"
postgres_file "$NEXUS_ROOT/docker/postgres/initdb/10_data.sql"
log_ok "ERP stores/products/orders/order_lines reloaded"
log_info "next: make pipeline (full) or make incremental"
