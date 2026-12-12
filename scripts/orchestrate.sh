#!/usr/bin/env bash
# NEXUS daily pipeline orchestrator.
# Runs as the NEXUS_ETL database user and writes a full audit trail in Oracle.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"
# shellcheck source=steps.sh
source "$SCRIPT_DIR/steps.sh"

usage() {
  cat <<'EOF'
Usage: scripts/orchestrate.sh [options]

Options:
  --mode full|incremental   Pipeline mode (default: NEXUS_MODE or incremental)
  --date YYYY-MM-DD         POS date for incremental mode (default: today/POS_DATE)
  --skip-pos                Do not ingest/load the legacy POS feed
  --skip-prune              Do not truncate staging before the run
  --keep-landing            Keep .dat files in data/landing after the run
  --triggered-by NAME       Audit label (default: cli)
  --dry-run                 Print the plan without touching databases
  -h, --help                Show this help

Exit codes: 0 success, 1 failure, 2 critical DQ failure, 3 reconciliation failure.
EOF
}

MODE=$(printf '%s' "${NEXUS_MODE:-incremental}" | tr '[:upper:]' '[:lower:]')
DATE_ARG=""
while (( $# > 0 )); do
  case "$1" in
    --mode)
      [[ $# -ge 2 ]] || die "--mode requires a value"
      MODE=$(printf '%s' "$2" | tr '[:upper:]' '[:lower:]')
      shift 2
      ;;
    --date)
      [[ $# -ge 2 ]] || die "--date requires a value"
      DATE_ARG="$2"
      validate_date "$DATE_ARG"
      shift 2
      ;;
    --skip-pos) SKIP_POS=1; shift ;;
    --skip-prune) SKIP_PRUNE=1; shift ;;
    --keep-landing) KEEP_LANDING=1; shift ;;
    --dry-run) DRY_RUN=1; shift ;;
    --triggered-by)
      [[ $# -ge 2 ]] || die "--triggered-by requires a value"
      TRIGGERED_BY="$2"
      shift 2
      ;;
    -h|--help) usage; exit 0 ;;
    *) usage >&2; die "unknown argument: $1" ;;
  esac
done
[[ "$MODE" == "full" || "$MODE" == "incremental" ]] || die "mode must be full or incremental"
[[ -n "${TRIGGERED_BY:-}" ]] || TRIGGERED_BY="cli"

ensure_runtime_dirs
resolve_run_date
if [[ -n "$DATE_ARG" ]]; then
  if full_mode; then
    log_warn "--date is ignored in full mode (POS files up to yesterday are loaded)"
  else
    RUN_DATE="$DATE_ARG"
    DATE_EXPLICIT=1
  fi
fi

if (( DRY_RUN )); then
  dry_run_summary
  exit 0
fi

require_env_file
require_env ORACLE_PWD NEXUS_ETL_PWD NEXUS_RO_PWD MYSQL_PASSWORD POSTGRES_PASSWORD
require_cmd docker flock sha256sum
docker_ready || die "Docker is not reachable for this user"

LOG_FILE="$NEXUS_ROOT/logs/pipeline_$(date '+%Y%m%d_%H%M%S')_$$.log"
exec > >(tee -a "$LOG_FILE") 2>&1

# ---------------------------------------------------------------------------
# Run / step lifecycle
# ---------------------------------------------------------------------------
RUN_ID=""
STEP_ID=""
STEP_NAME=""
STEP_ROWS=0
STEP_MESSAGE=""
FACT_ROWS=0
FACT_NET=0
ROWS_TOTAL=0

end_step_db() {
  local status="$1" rows="$2" message="$3" sid="$4"
  oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.END_STEP($sid, '$status', $rows, '$(sql_escape "$message")');" >/dev/null
}

end_run_db() {
  local status="$1" rows="$2" message="$3" rid="$4"
  oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.END_RUN($rid, '$status', $rows, '$(sql_escape "$message")');" >/dev/null
}

log_db_error() {
  local severity="$1" code="$2" message="$3" rid="$4" sid="$5"
  local step_expr="NULL"
  [[ "$sid" =~ ^[0-9]+$ ]] && step_expr="$sid"
  oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.LOG_ERROR($rid, $step_expr, '$severity', '$code', '$(sql_escape "$message")');" >/dev/null
}

abort_run() {
  local code="$1" status="$2" message="$3"
  trap - ERR INT TERM
  set +e
  if [[ -n "$RUN_ID" ]]; then
    if [[ -n "$STEP_ID" ]]; then
      log_db_error "CRITICAL" "STEP_FAILED" "$message" "$RUN_ID" "$STEP_ID" || true
      end_step_db "FAILED" "0" "$message" "$STEP_ID" || true
      STEP_ID=""
    fi
    end_run_db "$status" "0" "$message" "$RUN_ID" || true
  fi
  log_error "$message"
  log_error "audit run_id=${RUN_ID:-none} logs=$LOG_FILE"
  exit "$code"
}

on_error() {
  local rc=$?
  abort_run "$rc" "FAILED" "unexpected command failure (rc=$rc) in ${STEP_NAME:-startup}"
}

on_signal() {
  abort_run 130 "ABORTED" "interrupted by signal in ${STEP_NAME:-startup}"
}

# `die` is used by shared helpers; once a run exists it must close the audit row.
die() {
  log_error "$*"
  abort_run 1 "FAILED" "$*"
}

trap on_error ERR
trap on_signal INT TERM

# ---------------------------------------------------------------------------
# Lock + audit run
# ---------------------------------------------------------------------------
LOCK_FILE="$NEXUS_ROOT/data/.pipeline.lock"
exec 9>"$LOCK_FILE"
if ! flock -n 9; then
  die "another NEXUS pipeline is already running (lock: $LOCK_FILE)"
fi

section "NEXUS pipeline"
HOST_NAME="${HOSTNAME:-$(uname -n 2>/dev/null || echo unknown)}"
log_info "mode=$MODE date=$RUN_DATE trigger=$TRIGGERED_BY git=$(git_commit) log=$LOG_FILE"

STARTED_RUN=$(oracle_call_number \
  "NEXUS_CTL.PKG_ETL_AUDIT.START_RUN('NEXUS_DAILY', '${MODE^^}', '$(sql_escape "$TRIGGERED_BY")', '$(sql_escape "$HOST_NAME")', '$$', '$(git_commit)')") \
  || die "could not create the audit run; is 'make db-install' complete?"
[[ "$STARTED_RUN" =~ ^[0-9]+$ ]] || die "START_RUN returned '$STARTED_RUN'"
RUN_ID="$STARTED_RUN"
log_info "audit run_id=$RUN_ID"

begin_step() {
  local name="$1" order="$2"
  STEP_NAME="$name"
  STEP_ROWS=0
  STEP_MESSAGE=""
  STEP_RESULT=0
  STEP_ID=$(oracle_call_number "NEXUS_CTL.PKG_ETL_AUDIT.START_STEP($RUN_ID, '$name', $order)") \
    || abort_run 1 "FAILED" "could not start step $name"
  [[ "$STEP_ID" =~ ^[0-9]+$ ]] || abort_run 1 "FAILED" "START_STEP returned '$STEP_ID' for $name"
  printf '\n%s[%02d] %s%s\n' "$C_BOLD" "$order" "$name" "$C_RESET"
}

run_step() {
  local name="$1" order="$2" fn="$3" rc=0 result=0
  begin_step "$name" "$order"
  set +e
  "$fn"
  rc=$?
  set -e
  if (( rc != 0 )); then
    end_step_db "FAILED" "0" "${STEP_MESSAGE:-step failed rc=$rc}" "$STEP_ID" || true
    STEP_ID=""
    abort_run "$rc" "FAILED" "$name failed (rc=$rc): ${STEP_MESSAGE:-see log}"
  fi

  result=$STEP_RESULT
  case "$result" in
    0)
      [[ "$STEP_ROWS" =~ ^[0-9]+$ ]] || STEP_ROWS=0
      end_step_db "SUCCESS" "$STEP_ROWS" "${STEP_MESSAGE:-ok}" "$STEP_ID" \
        || abort_run 1 "FAILED" "could not close step $name"
      STEP_ID=""
      ;;
    10)
      end_step_db "SKIPPED" "0" "${STEP_MESSAGE:-skipped}" "$STEP_ID" \
        || abort_run 1 "FAILED" "could not close step $name"
      STEP_ID=""
      log_warn "$name skipped: ${STEP_MESSAGE:-no work}"
      ;;
    2)
      end_step_db "FAILED" "0" "${STEP_MESSAGE:-critical DQ failure}" "$STEP_ID" || true
      STEP_ID=""
      abort_run 2 "FAILED" "critical data-quality failure: ${STEP_MESSAGE:-see DQ_RESULT}"
      ;;
    3)
      end_step_db "FAILED" "0" "${STEP_MESSAGE:-reconciliation failure}" "$STEP_ID" || true
      STEP_ID=""
      abort_run 3 "FAILED" "reconciliation failure: ${STEP_MESSAGE:-see verification output}"
      ;;
    *)
      end_step_db "FAILED" "0" "${STEP_MESSAGE:-unexpected step result=$result}" "$STEP_ID" || true
      STEP_ID=""
      abort_run 1 "FAILED" "$name returned unexpected result=$result"
      ;;
  esac
}

# ---------------------------------------------------------------------------
# Execution
# ---------------------------------------------------------------------------
run_step "PREFLIGHT"              1  step_preflight
run_step "PRUNE_STAGING"          2  step_prune_staging
run_step "EXTRACT_CRM"            3  step_extract_crm
run_step "EXTRACT_ERP"            4  step_extract_erp
run_step "INGEST_POS"             5  step_ingest_pos
run_step "REGISTER_FILES"         6  step_register_files
run_step "LOAD_STG_CUSTOMER"      7  step_load_customer
run_step "LOAD_STG_PRODUCT"       8  step_load_product
run_step "LOAD_STG_STORE"         9  step_load_store
run_step "LOAD_STG_ORDER"        10  step_load_order
run_step "LOAD_STG_ORDER_LINE"   11  step_load_order_line
run_step "LOAD_STG_POS"          12  step_load_pos
run_step "DQ_CHECKS"             13  step_dq_checks
run_step "LOAD_DIM_CUSTOMER"     14  step_load_dim_customer
run_step "LOAD_DIM_PRODUCT"      15  step_load_dim_product
run_step "LOAD_DIM_STORE"        16  step_load_dim_store
run_step "LOAD_FACT_SALES"       17  step_load_fact
run_step "VERIFY_RECONCILIATION" 18  step_verify
run_step "UPDATE_WATERMARKS"     19  step_update_watermarks
run_step "ARCHIVE_FILES"         20  step_archive_files

FACT_ROWS=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_DW.FCT_SALES WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}') \
  || abort_run 1 "FAILED" "could not read final fact count"
[[ "$FACT_ROWS" =~ ^[0-9]+$ ]] || FACT_ROWS=0
ROWS_TOTAL="$FACT_ROWS"

end_run_db "SUCCESS" "$ROWS_TOTAL" "pipeline completed: $ROWS_TOTAL fact rows" "$RUN_ID" \
  || abort_run 1 "FAILED" "pipeline finished but END_RUN could not be written"

section "Completed"
log_ok "run_id=$RUN_ID mode=$MODE fact_rows=$ROWS_TOTAL net=${FACT_NET:-0} CLP"
log_info "log: $LOG_FILE"
log_info "verify later: scripts/verify.sh $RUN_ID"
log_info "dashboard: http://localhost:${DASHBOARD_PORT:-8090}"
