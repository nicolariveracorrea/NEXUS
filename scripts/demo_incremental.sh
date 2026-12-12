#!/usr/bin/env bash
# Demonstrate the incremental path:
#   1. update 25 CRM customers and a set of ERP rows (updated_at = NOW())
#   2. generate today's legacy POS file
#   3. run the pipeline in incremental mode
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"

require_env_file
require_env ORACLE_PWD NEXUS_ETL_PWD NEXUS_RO_PWD MYSQL_PASSWORD POSTGRES_PASSWORD
require_cmd docker python3
docker_ready || die "Docker is not reachable for this user"
assert_dbs_healthy

runs=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_CTL.VW_RUNS WHERE STATUS = 'SUCCESS';" | awk 'NF {v=$1} END {print v}') \
  || die "Oracle control schema is not reachable; run 'make pipeline' first"
[[ "$runs" =~ ^[0-9]+$ ]] && (( runs > 0 )) \
  || die "no successful NEXUS run found; run 'make pipeline' once before the incremental demo"

TODAY=$(date +%F)
section "Apply incremental source changes"
mysql_file "$NEXUS_ROOT/data/incremental/crm_updates.sql"
log_ok "CRM: 25 customers updated"
postgres_file "$NEXUS_ROOT/data/incremental/erp_updates.sql"
log_ok "ERP: products/store/new paid orders updated"

section "Generate legacy POS for $TODAY"
python3 "$NEXUS_ROOT/data/generator/generate.py" --pos-only --pos-date "$TODAY"
log_ok "POS file data/pos/sales_pos_$TODAY.csv refreshed"

section "Incremental pipeline"
exec "$SCRIPT_DIR/orchestrate.sh" --mode incremental --date "$TODAY" --triggered-by demo-incremental
