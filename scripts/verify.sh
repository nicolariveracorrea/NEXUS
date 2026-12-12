#!/usr/bin/env bash
# Re-run the reconciliation checks for a given (or the latest) pipeline run.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"

require_env_file
require_env ORACLE_PWD NEXUS_ETL_PWD NEXUS_RO_PWD MYSQL_PASSWORD POSTGRES_PASSWORD
require_cmd docker
docker_ready || die "Docker is not reachable for this user"
assert_dbs_healthy

RUN_ID="${1:-}"
if [[ -z "$RUN_ID" ]]; then
  RUN_ID=$(latest_run_id) || die "could not read the latest run"
fi
[[ "$RUN_ID" =~ ^[0-9]+$ ]] || die "invalid run id '$RUN_ID'"

section "Run $RUN_ID"
oracle_etl_query \
  "SELECT 'status=' || STATUS || ' mode=' || RUN_MODE || ' started=' || TO_CHAR(STARTED_AT,'YYYY-MM-DD HH24:MI:SS') ||
          ' rows=' || ROWS_LOADED
     FROM NEXUS_CTL.VW_RUNS WHERE RUN_ID = $RUN_ID;" || true

section "Reconciliation"
set +e
output=$(oracle_etl_script "/nexus/sql/oracle/verify/90_verify_run.sql" "$RUN_ID" 2>&1)
rc=$?
set -e
printf '%s\n' "$output"

if (( rc != 0 )) || ! printf '%s' "$output" | grep -q 'VERIFICATION PASSED'; then
  log_error "verification FAILED for run $RUN_ID"
  exit 3
fi
log_ok "verification PASSED for run $RUN_ID"
