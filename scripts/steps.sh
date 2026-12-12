#!/usr/bin/env bash
# Pipeline step implementations. Sourced by scripts/orchestrate.sh.
# A step normally returns 0 and communicates its outcome through STEP_RESULT:
#   0  success
#   10 skipped on purpose (no source rows / no file)
#   2  critical data-quality failure (caller aborts the run)
#   3  reconciliation failure (caller aborts the run)
# A non-zero shell return means an unexpected error; the caller / ERR trap aborts.

# Globals shared with the orchestrator.
RUN_ID=""
MODE="incremental"
RUN_DATE=""
DATE_EXPLICIT=0
TRIGGERED_BY="manual"
SKIP_POS=0
SKIP_PRUNE=0
KEEP_LANDING=0
DRY_RUN=0
STEP_ID=""
STEP_NAME=""
STEP_ROWS=0
STEP_MESSAGE=""
STEP_RESULT=0
ROWS_TOTAL=0
LOG_FILE=""

ROWS_CUSTOMER=0
ROWS_PRODUCT=0
ROWS_STORE=0
ROWS_ORDER=0
ROWS_ORDER_LINE=0
ROWS_POS=0
FACT_ROWS=0
FACT_NET=0

FILE_IDS=()
FILE_PATHS=()
FILE_LABELS=()
FILE_SOURCES=()
POS_SOURCE_FILES=()
POS_SOURCE_LABEL="pos_sales.dat"

LANDING_DIR="$NEXUS_ROOT/data/landing"
POS_DIR="$NEXUS_ROOT/data/pos"
ARCHIVE_BASE="$NEXUS_ROOT/data/archive"

landing_path() {
  case "$1" in
    CUSTOMER)   printf '%s/crm_customer.dat' "$LANDING_DIR" ;;
    PRODUCT)    printf '%s/erp_product.dat' "$LANDING_DIR" ;;
    STORE)      printf '%s/erp_store.dat' "$LANDING_DIR" ;;
    ORDER)      printf '%s/erp_order.dat' "$LANDING_DIR" ;;
    ORDER_LINE) printf '%s/erp_order_line.dat' "$LANDING_DIR" ;;
    POS)        printf '%s/pos_sales.dat' "$LANDING_DIR" ;;
    *) die "unknown landing entity $1" ;;
  esac
}

step_reset() {
  STEP_ROWS=0
  STEP_MESSAGE=""
  STEP_RESULT=0
}

get_watermark() {
  local source="$1" entity="$2" value=""
  value=$(oracle_etl_query \
    "SELECT WATERMARK_VALUE FROM NEXUS_CTL.VW_WATERMARKS WHERE SOURCE_SYSTEM = '$source' AND ENTITY = '$entity';" \
    | head -n 1) || return 1
  if [[ ! "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}([[:space:]][0-9]{2}:[0-9]{2}:[0-9]{2})?$ ]]; then
    value=""
  fi
  printf '%s' "$value"
}

full_mode() {
  [[ "$MODE" == "full" ]]
}

value_or_empty() {
  printf '%s' "${1:-}"
}

# ---------------------------------------------------------------------------
# 1. PREFLIGHT
# ---------------------------------------------------------------------------
step_preflight() {
  set -e
  step_reset
  section "Preflight"

  require_env ORACLE_PWD NEXUS_ETL_PWD NEXUS_RO_PWD MYSQL_PASSWORD POSTGRES_PASSWORD
  validate_oracle_password NEXUS_ETL_PWD
  validate_oracle_password NEXUS_RO_PWD
  require_cmd docker sha256sum awk python3
  docker_ready || die "Docker is not reachable for this user (permission denied?)"
  assert_dbs_healthy
  ensure_runtime_dirs

  [[ -d "$LANDING_DIR" ]] || die "landing directory missing: $LANDING_DIR"
  # Oracle runs as uid 54321 and needs to create external-table log/bad files.
  chmod 0777 "$LANDING_DIR" 2>/dev/null || true
  local probe="$LANDING_DIR/.write_probe"
  : > "$probe" || die "cannot write to $LANDING_DIR"
  rm -f "$probe"

  local packages
  packages=$(oracle_etl_query \
    "SELECT COUNT(*) FROM ALL_OBJECTS
      WHERE OBJECT_TYPE = 'PACKAGE' AND STATUS = 'VALID'
        AND OBJECT_NAME IN ('PKG_ETL_AUDIT','PKG_DQ','PKG_DWH_LOAD','PKG_STG_ADMIN','PKG_STG_LOAD');") \
    || die "cannot query Oracle as NEXUS_ETL (did 'make db-install' finish?)"
  packages=$(printf '%s' "$packages" | awk 'NF {v=$1} END {print v}')
  [[ "$packages" =~ ^[0-9]+$ ]] || die "unexpected Oracle preflight answer: '$packages'"
  (( packages >= 5 )) || die "only $packages/5 NEXUS packages are valid; run 'make db-install' or 'make db-reinstall'"

  local date_rows
  date_rows=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_DW.DIM_DATE;") \
    || die "cannot read NEXUS_DW.DIM_DATE as NEXUS_ETL"
  date_rows=$(printf '%s' "$date_rows" | awk 'NF {v=$1} END {print v}')
  [[ "$date_rows" =~ ^[0-9]+$ ]] && (( date_rows > 3000 )) \
    || die "DIM_DATE looks empty ($date_rows rows); run 'make db-reinstall'"

  if full_mode; then
    local crm_rows erp_rows pos_files
    crm_rows=$(printf 'SELECT COUNT(*) FROM crm.customers;\n' | mysql_exec | head -n 1 || true)
    erp_rows=$(printf 'SELECT COUNT(*) FROM erp.orders;\n' | postgres_exec | head -n 1 || true)
    pos_files=$(find "$POS_DIR" -maxdepth 1 -name 'sales_pos_*.csv' | wc -l)
    [[ "${crm_rows:-0}" =~ ^[0-9]+$ ]] && (( crm_rows > 0 )) \
      || die "CRM source has no customers; run 'make seed'"
    [[ "${erp_rows:-0}" =~ ^[0-9]+$ ]] && (( erp_rows > 0 )) \
      || die "ERP source has no orders; run 'make seed'"
    (( pos_files > 0 )) || die "no POS files in $POS_DIR; run 'make seed'"
    log_info "source rows available: CRM=$crm_rows ERP orders=$erp_rows POS files=$pos_files"
  fi

  STEP_MESSAGE="packages=5 dim_date=$date_rows mode=$MODE"
  log_ok "preflight passed (run_id=$RUN_ID, mode=$MODE, date=$RUN_DATE)"
  return 0
}

# ---------------------------------------------------------------------------
# 2. PRUNE
# ---------------------------------------------------------------------------
step_prune_staging() {
  set -e
  step_reset
  if (( SKIP_PRUNE )); then
    STEP_MESSAGE="skipped by --skip-prune"
    STEP_RESULT=10
    log_warn "$STEP_MESSAGE"
    return 0
  fi
  oracle_etl_do "NEXUS_STG.PKG_STG_ADMIN.PRUNE_ALL(30);" >/dev/null
  STEP_MESSAGE="staging truncated, reject rows older than 30 days pruned"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 3. EXTRACT CRM (MySQL -> pipe file)
# ---------------------------------------------------------------------------
step_extract_crm() {
  set -e
  step_reset
  section "Extract CRM (MySQL)"

  local watermark="" where=""
  if ! full_mode; then
    watermark=$(get_watermark MYSQL CRM.CUSTOMERS)
    if [[ -n "$watermark" ]]; then
      where="WHERE updated_at >= STR_TO_DATE('$watermark', '%Y-%m-%d %H:%i:%s')"
      log_info "incremental watermark CRM.CUSTOMERS = $watermark"
    else
      log_warn "no CRM watermark yet, extracting the full table"
    fi
  fi

  local sql target tmp rows
  sql="SELECT CONCAT_WS('|',
         customer_id,
         IFNULL(doc_type, ''),
         IFNULL(doc_number, ''),
         IFNULL(first_name, ''),
         IFNULL(last_name, ''),
         IFNULL(email, ''),
         IFNULL(phone, ''),
         IFNULL(city, ''),
         IFNULL(region, ''),
         IFNULL(segment, ''),
         DATE_FORMAT(created_at, '%Y-%m-%d %H:%i:%s'),
         DATE_FORMAT(updated_at, '%Y-%m-%d %H:%i:%s'))
       FROM crm.customers
       $where
       ORDER BY customer_id;"
  target=$(landing_path CUSTOMER)
  tmp="$LANDING_DIR/.crm_customer.dat.tmp"
  printf '%s\n' "$sql" | mysql_exec > "$tmp"
  rows=$(file_rows "$tmp")
  if (( rows == 0 )); then
    rm -f "$tmp" "$target"
    ROWS_CUSTOMER=0
    STEP_MESSAGE="no customer rows changed since watermark"
    log_warn "$STEP_MESSAGE"
    return 0
  fi
  mv "$tmp" "$target"
  chmod 644 "$target"
  ROWS_CUSTOMER=$rows
  STEP_ROWS=$rows
  STEP_MESSAGE="$rows customer rows -> $(basename "$target")"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 4. EXTRACT ERP (PostgreSQL -> four pipe files)
# ---------------------------------------------------------------------------
write_pg_extract() {
  local target="$1" sql="$2" tmp rows
  tmp="$LANDING_DIR/.$(basename "$target").tmp"
  postgres_copy "$sql" > "$tmp"
  rows=$(file_rows "$tmp")
  if (( rows == 0 )); then
    rm -f "$tmp" "$target"
    printf '0'
    return 0
  fi
  mv "$tmp" "$target"
  chmod 644 "$target"
  printf '%s' "$rows"
}

step_extract_erp() {
  set -e
  step_reset
  section "Extract ERP (PostgreSQL)"

  local wm_product="" wm_store="" wm_order="" wm_line=""
  local w_product="" w_store="" w_order="" w_line=""
  if ! full_mode; then
    wm_product=$(get_watermark POSTGRES ERP.PRODUCTS)
    wm_store=$(get_watermark POSTGRES ERP.STORES)
    wm_order=$(get_watermark POSTGRES ERP.ORDERS)
    wm_line=$(get_watermark POSTGRES ERP.ORDER_LINES)
    [[ -n "$wm_product" ]] && w_product="WHERE updated_at >= TIMESTAMP '$wm_product'"
    [[ -n "$wm_store" ]]   && w_store="WHERE updated_at >= TIMESTAMP '$wm_store'"
    [[ -n "$wm_order" ]]   && w_order="WHERE o.updated_at >= TIMESTAMP '$wm_order'"
    if [[ -n "$wm_line" ]]; then
      w_line="WHERE ol.updated_at >= TIMESTAMP '$wm_line'"
      if [[ -n "$wm_order" ]]; then
        # A header change (for example PENDING -> PAID) must re-extract all of
        # its lines even when the lines themselves did not change, otherwise
        # the fact load cannot see the new state.
        w_line="$w_line OR ol.order_id IN (SELECT o2.order_id FROM erp.orders o2 WHERE o2.updated_at >= TIMESTAMP '$wm_order')"
        # And a line-only change must still bring its parent header.
        w_order="$w_order OR o.order_id IN (SELECT order_id FROM erp.order_lines WHERE updated_at >= TIMESTAMP '$wm_line')"
      else
        # No line watermark yet: extract every header that has a changed line.
        w_order="WHERE o.order_id IN (SELECT order_id FROM erp.order_lines WHERE updated_at >= TIMESTAMP '$wm_line')"
      fi
    fi
    log_info "incremental watermarks: products=${wm_product:-full} stores=${wm_store:-full} orders=${wm_order:-full} lines=${wm_line:-full}"
  fi

  local product_sql store_sql order_sql line_sql
  product_sql="COPY (
    SELECT product_id, sku, product_name, category, COALESCE(brand, ''),
           unit_price, unit_cost,
           CASE WHEN is_active THEN 'Y' ELSE 'N' END,
           to_char(created_at, 'YYYY-MM-DD HH24:MI:SS'),
           to_char(updated_at, 'YYYY-MM-DD HH24:MI:SS')
      FROM erp.products
      $w_product
     ORDER BY product_id
  ) TO STDOUT WITH (FORMAT text, DELIMITER '|', NULL '');"

  store_sql="COPY (
    SELECT store_id, store_code, store_name, city, region, channel,
           to_char(created_at, 'YYYY-MM-DD HH24:MI:SS'),
           to_char(updated_at, 'YYYY-MM-DD HH24:MI:SS')
      FROM erp.stores
      $w_store
     ORDER BY store_id
  ) TO STDOUT WITH (FORMAT text, DELIMITER '|', NULL '');"

  order_sql="COPY (
    SELECT o.order_id, o.customer_id, s.store_code,
           to_char(o.order_ts, 'YYYY-MM-DD HH24:MI:SS'),
           o.status, o.currency, o.gross_amount, o.discount_amount, o.net_amount,
           to_char(o.created_at, 'YYYY-MM-DD HH24:MI:SS'),
           to_char(o.updated_at, 'YYYY-MM-DD HH24:MI:SS')
      FROM erp.orders o
      JOIN erp.stores s ON s.store_id = o.store_id
      $w_order
     ORDER BY o.order_id
  ) TO STDOUT WITH (FORMAT text, DELIMITER '|', NULL '');"

  line_sql="COPY (
    SELECT order_line_id, order_id, product_id, quantity, unit_price,
           discount_amount, line_net,
           to_char(updated_at, 'YYYY-MM-DD HH24:MI:SS')
      FROM erp.order_lines ol
      $w_line
     ORDER BY order_line_id
  ) TO STDOUT WITH (FORMAT text, DELIMITER '|', NULL '');"

  ROWS_PRODUCT=$(write_pg_extract "$(landing_path PRODUCT)" "$product_sql")
  ROWS_STORE=$(write_pg_extract "$(landing_path STORE)" "$store_sql")
  ROWS_ORDER=$(write_pg_extract "$(landing_path ORDER)" "$order_sql")
  ROWS_ORDER_LINE=$(write_pg_extract "$(landing_path ORDER_LINE)" "$line_sql")

  local entity rows
  for entity in PRODUCT STORE ORDER ORDER_LINE; do
    case "$entity" in
      PRODUCT) rows=$ROWS_PRODUCT ;;
      STORE) rows=$ROWS_STORE ;;
      ORDER) rows=$ROWS_ORDER ;;
      ORDER_LINE) rows=$ROWS_ORDER_LINE ;;
    esac
    if (( rows == 0 )); then
      log_warn "$entity: no rows extracted"
    fi
  done

  STEP_ROWS=$((ROWS_PRODUCT + ROWS_STORE + ROWS_ORDER + ROWS_ORDER_LINE))
  STEP_MESSAGE="products=$ROWS_PRODUCT stores=$ROWS_STORE orders=$ROWS_ORDER lines=$ROWS_ORDER_LINE total=$STEP_ROWS"
  log_ok "ERP extraction: $STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 5. INGEST POS (legacy CSV -> one pipe file)
# ---------------------------------------------------------------------------
validate_pos_file() {
  local file="$1" expected_date="$2"
  local errors
  errors=$(mktemp)
  if ! awk -F'|' -v d="$expected_date" -v n="$(basename "$file")" '
    NF != 9 { print n ": line " NR ": expected 9 fields, got " NF; bad=1; next }
    $1 != d { print n ": line " NR ": date " $1 " != " d; bad=1 }
    $2 == "" || $3 == "" { print n ": line " NR ": empty store/sku"; bad=1 }
    $4 !~ /^[0-9]+$/ { print n ": line " NR ": invalid quantity " $4; bad=1 }
    $5 !~ /^-?[0-9]+(\.[0-9]+)?$/ { print n ": line " NR ": invalid gross " $5; bad=1 }
    $6 !~ /^-?[0-9]+(\.[0-9]+)?$/ { print n ": line " NR ": invalid discount " $6; bad=1 }
    $7 !~ /^-?[0-9]+(\.[0-9]+)?$/ { print n ": line " NR ": invalid net " $7; bad=1 }
    $8 !~ /^[A-Z]{3}$/ { print n ": line " NR ": invalid currency " $8; bad=1 }
    $9 !~ /^[0-9]+$/ { print n ": line " NR ": invalid txn_count " $9; bad=1 }
    $5 < 0 || $6 < 0 || $7 < 0 { print n ": line " NR ": negative amount"; bad=1 }
    ($5 - $6 - $7) > 0.009 || ($5 - $6 - $7) < -0.009 {
      print n ": line " NR ": net " $7 " != gross " $5 " - discount " $6; bad=1
    }
    END { exit bad ? 1 : 0 }
  ' "$file" >/dev/null 2>"$errors"; then
    log_error "invalid POS file: $file"
    head -n 10 "$errors" >&2
    rm -f "$errors"
    return 1
  fi
  rm -f "$errors"
  return 0
}

step_ingest_pos() {
  set -e
  step_reset
  section "Ingest legacy POS"
  POS_SOURCE_FILES=()
  POS_SOURCE_LABEL="pos_sales.dat"
  if (( SKIP_POS )); then
    # Never let a stale landing file from an earlier run leak into this one.
    rm -f "$(landing_path POS)"
    STEP_MESSAGE="skipped by --skip-pos"
    STEP_RESULT=10
    log_warn "$STEP_MESSAGE"
    return 0
  fi

  local file_date cutoff target tmp rows=0 f base selected=()
  cutoff=$(date -d 'yesterday' +%F)

  if full_mode; then
    while IFS= read -r f; do
      base=$(basename "$f")
      file_date="${base#sales_pos_}"
      file_date="${file_date%.csv}"
      [[ "$file_date" < "$cutoff" || "$file_date" == "$cutoff" ]] && selected+=("$f")
    done < <(find "$POS_DIR" -maxdepth 1 -name 'sales_pos_*.csv' -type f | sort)
    if (( ${#selected[@]} == 0 )); then
      rm -f "$(landing_path POS)"
      STEP_MESSAGE="no POS files with date <= $cutoff"
      log_warn "$STEP_MESSAGE"
      STEP_RESULT=10; return 0
    fi
  else
    local candidate="$POS_DIR/sales_pos_${RUN_DATE}.csv"
    if [[ ! -f "$candidate" ]]; then
      rm -f "$(landing_path POS)"
      if (( DATE_EXPLICIT )); then
        STEP_MESSAGE="POS file not found for explicit date $RUN_DATE: $(basename "$candidate")"
        log_error "$STEP_MESSAGE"
        return 1
      fi
      STEP_MESSAGE="no POS file for $RUN_DATE, POS load skipped"
      log_warn "$STEP_MESSAGE"
      STEP_RESULT=10; return 0
    fi
    selected=("$candidate")
  fi

  target=$(landing_path POS)
  tmp="$LANDING_DIR/.pos_sales.dat.tmp"
  : > "$tmp"
  local f_date
  for f in "${selected[@]}"; do
    base=$(basename "$f")
    f_date="${base#sales_pos_}"
    f_date="${f_date%.csv}"
    validate_date "$f_date"
    validate_pos_file "$f" "$f_date" || { rm -f "$tmp"; return 1; }
    cat "$f" >> "$tmp"
    rows=$((rows + $(file_rows "$f")))
    POS_SOURCE_FILES+=("$f")
  done
  if (( rows == 0 )); then
    rm -f "$tmp" "$target"
    STEP_MESSAGE="selected POS files are empty"
    log_warn "$STEP_MESSAGE"
    STEP_RESULT=10; return 0
  fi
  mv "$tmp" "$target"
  chmod 644 "$target"
  if (( ${#POS_SOURCE_FILES[@]} == 1 )); then
    POS_SOURCE_LABEL=$(basename "${POS_SOURCE_FILES[0]}")
  else
    POS_SOURCE_LABEL="pos_sales.dat"
  fi
  ROWS_POS=$rows
  STEP_ROWS=$rows
  STEP_MESSAGE="${#POS_SOURCE_FILES[@]} file(s), $rows rows -> pos_sales.dat"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 6. REGISTER FILES
# ---------------------------------------------------------------------------
register_one() {
  local source="$1" label="$2" path="$3" rows="$4" id sha size
  [[ -f "$path" ]] || return 0
  sha=$(sha256_file "$path")
  size=$(file_size "$path")
  id=$(oracle_call_number \
    "NEXUS_CTL.PKG_ETL_AUDIT.REGISTER_FILE($RUN_ID, '$source', '$label', 'IN', '$sha', $size, $rows, 'NEW')") || return 1
  [[ "$id" =~ ^[0-9]+$ ]] || die "REGISTER_FILE returned '$id' for $label"
  FILE_IDS+=("$id")
  FILE_PATHS+=("$path")
  FILE_LABELS+=("$label")
  FILE_SOURCES+=("$source")
  printf '%s\n' "$id" >/dev/null
  return 0
}

step_register_files() {
  set -e
  step_reset
  section "Register source files"
  FILE_IDS=()
  FILE_PATHS=()
  FILE_LABELS=()
  FILE_SOURCES=()

  local entity target count=0
  for entity in CUSTOMER PRODUCT STORE ORDER ORDER_LINE POS; do
    target=$(landing_path "$entity")
    if [[ -f "$target" ]]; then
      local rows source label
      rows=$(file_rows "$target")
      case "$entity" in
        CUSTOMER) source="CRM"; label="landing/crm_customer.dat" ;;
        PRODUCT|STORE|ORDER|ORDER_LINE) source="ERP"; label="landing/$(basename "$target")" ;;
        POS) source="LEGACY_POS"; label="landing/pos_sales.dat" ;;
      esac
      register_one "$source" "$label" "$target" "$rows"
      count=$((count + 1))
      log_info "registered $label ($rows rows)"
    fi
  done

  local f
  for f in "${POS_SOURCE_FILES[@]:-}"; do
    [[ -n "$f" ]] || continue
    register_one "LEGACY_POS" "pos/$(basename "$f")" "$f" "$(file_rows "$f")"
    count=$((count + 1))
    log_info "registered pos/$(basename "$f")"
  done

  STEP_ROWS=$count
  STEP_MESSAGE="$count file(s) registered with sha256"
  if (( count == 0 )); then
    STEP_MESSAGE="no files to register"
    STEP_RESULT=10; return 0
  fi
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 7..12. STAGING LOADS
# ---------------------------------------------------------------------------
call_rows() {
  local expression="$1" value
  value=$(oracle_call_number "$expression") || return 1
  if [[ ! "$value" =~ ^[0-9]+$ ]]; then
    log_error "PL/SQL call returned non-numeric value: '$value'"
    return 1
  fi
  printf '%s' "$value"
}

load_staging_entity() {
  local entity="$1" expression="$2" target rows
  target=$(landing_path "$entity")
  if [[ ! -f "$target" ]]; then
    STEP_MESSAGE="no landing file for $entity, load skipped"
    STEP_RESULT=10; return 0
  fi
  rows=$(call_rows "$expression") || return 1
  STEP_ROWS=$rows
  STEP_MESSAGE="$rows rows loaded into staging"
  log_ok "$entity: $STEP_MESSAGE"
  return 0
}

step_load_customer() {
  set -e; step_reset
  load_staging_entity CUSTOMER "NEXUS_STG.PKG_STG_LOAD.LOAD_CUSTOMER($RUN_ID)"
}

step_load_product() {
  set -e; step_reset
  load_staging_entity PRODUCT "NEXUS_STG.PKG_STG_LOAD.LOAD_PRODUCT($RUN_ID)"
}

step_load_store() {
  set -e; step_reset
  load_staging_entity STORE "NEXUS_STG.PKG_STG_LOAD.LOAD_STORE($RUN_ID)"
}

step_load_order() {
  set -e; step_reset
  load_staging_entity ORDER "NEXUS_STG.PKG_STG_LOAD.LOAD_ORDER($RUN_ID)"
}

step_load_order_line() {
  set -e; step_reset
  load_staging_entity ORDER_LINE "NEXUS_STG.PKG_STG_LOAD.LOAD_ORDER_LINE($RUN_ID)"
}

step_load_pos() {
  set -e; step_reset
  load_staging_entity POS "NEXUS_STG.PKG_STG_LOAD.LOAD_POS($RUN_ID, '$(sql_escape "$POS_SOURCE_LABEL")')"
}

# ---------------------------------------------------------------------------
# 13. DATA QUALITY
# ---------------------------------------------------------------------------
step_dq_checks() {
  set -e
  step_reset
  section "Data quality"
  local critical rules checked failed sample
  critical=$(call_rows "NEXUS_STG.PKG_DQ.RUN_ALL($RUN_ID)") || return 1
  rules=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_CTL.VW_DQ_RESULTS WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  checked=$(oracle_etl_query "SELECT NVL(SUM(RECORDS_CHECKED),0) FROM NEXUS_CTL.VW_DQ_RESULTS WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  failed=$(oracle_etl_query "SELECT NVL(SUM(RECORDS_FAILED),0) FROM NEXUS_CTL.VW_DQ_RESULTS WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  STEP_ROWS="${checked:-0}"
  STEP_MESSAGE="${rules:-0} rules, ${failed:-0}/${checked:-0} records flagged, critical failures=$critical"

  oracle_etl_query "SELECT '  ' || RPAD(RULE_CODE, 36) || ' ' || RPAD(STATUS, 5) || ' ' || RECORDS_FAILED
                      FROM NEXUS_CTL.VW_DQ_RESULTS WHERE RUN_ID = $RUN_ID ORDER BY DQ_ID;" | while IFS= read -r line; do
    log_info "$line"
  done

  if (( critical > 0 )); then
    sample=$(oracle_etl_query "SELECT LISTAGG(RULE_CODE, ', ') WITHIN GROUP (ORDER BY RULE_CODE)
                                 FROM NEXUS_CTL.VW_DQ_RESULTS
                                WHERE RUN_ID = $RUN_ID AND SEVERITY = 'CRITICAL' AND STATUS = 'FAIL';" \
             | head -n 1)
    STEP_MESSAGE="$STEP_MESSAGE | failed: ${sample:-unknown}"
    log_error "critical DQ failures: ${sample:-unknown}"
    STEP_RESULT=2
    return 0
  fi
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 14..16. DIMENSIONS
# ---------------------------------------------------------------------------
step_load_dim_customer() {
  set -e; step_reset
  if (( ROWS_CUSTOMER == 0 )); then
    [[ -f "$(landing_path CUSTOMER)" ]] || { STEP_MESSAGE="no customer source rows"; STEP_RESULT=10; return 0; }
  fi
  local rows
  rows=$(call_rows "NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_CUSTOMER($RUN_ID)") || return 1
  STEP_ROWS=$rows; STEP_MESSAGE="$rows customer SCD2 version(s) inserted/expired"
  log_ok "$STEP_MESSAGE"
  return 0
}

step_load_dim_product() {
  set -e; step_reset
  if (( ROWS_PRODUCT == 0 )); then
    [[ -f "$(landing_path PRODUCT)" ]] || { STEP_MESSAGE="no product source rows"; STEP_RESULT=10; return 0; }
  fi
  local rows
  rows=$(call_rows "NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_PRODUCT($RUN_ID)") || return 1
  STEP_ROWS=$rows; STEP_MESSAGE="$rows product SCD2 version(s) inserted/expired"
  log_ok "$STEP_MESSAGE"
  return 0
}

step_load_dim_store() {
  set -e; step_reset
  if (( ROWS_STORE == 0 )); then
    [[ -f "$(landing_path STORE)" ]] || { STEP_MESSAGE="no store source rows"; STEP_RESULT=10; return 0; }
  fi
  local rows
  rows=$(call_rows "NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_STORE($RUN_ID)") || return 1
  STEP_ROWS=$rows; STEP_MESSAGE="$rows store row(s) merged (SCD1)"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 17. FACT
# ---------------------------------------------------------------------------
step_load_fact() {
  set -e
  step_reset
  section "Fact load"
  if [[ ! -f "$(landing_path ORDER)" && ! -f "$(landing_path POS)" ]]; then
    STEP_MESSAGE="no order or POS staging rows, fact load skipped"
    log_warn "$STEP_MESSAGE"
    STEP_RESULT=10; return 0
  fi
  FACT_ROWS=$(call_rows "NEXUS_DW.PKG_DWH_LOAD.LOAD_FACT_SALES($RUN_ID)") || return 1
  FACT_NET=$(oracle_etl_query "SELECT NVL(SUM(NET_AMOUNT),0) FROM NEXUS_DW.FCT_SALES WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  STEP_ROWS=$FACT_ROWS
  STEP_MESSAGE="$FACT_ROWS fact rows merged, net=${FACT_NET:-0} CLP"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 18. VERIFY
# ---------------------------------------------------------------------------
step_verify() {
  set -e
  step_reset
  section "Reconciliation"
  local output rc=0
  set +e
  output=$(oracle_etl_script "/nexus/sql/oracle/verify/90_verify_run.sql" "$RUN_ID" 2>&1)
  rc=$?
  set -e
  printf '%s\n' "$output"
  printf '%s\n' "$output" | while IFS= read -r line; do
    [[ -n "$line" ]] && log_info "$line"
  done
  FACT_ROWS=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_DW.FCT_SALES WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  FACT_NET=$(oracle_etl_query "SELECT NVL(SUM(NET_AMOUNT),0) FROM NEXUS_DW.FCT_SALES WHERE RUN_ID = $RUN_ID;" | awk 'NF {v=$1} END {print v}')
  STEP_ROWS="${FACT_ROWS:-0}"
  if (( rc != 0 )) || ! printf '%s' "$output" | grep -q 'VERIFICATION PASSED'; then
    STEP_MESSAGE="verification failed (sqlplus exit=$rc)"
    log_error "$STEP_MESSAGE"
    STEP_RESULT=3
    return 0
  fi
  STEP_MESSAGE="amounts and row counts reconciled; $FACT_ROWS rows, net=${FACT_NET:-0} CLP"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 19. WATERMARKS
# ---------------------------------------------------------------------------
set_one_watermark() {
  local source="$1" entity="$2" value="$3" current
  [[ -n "$value" ]] || return 0
  current=$(get_watermark "$source" "$entity") || current=""
  # Header-only re-extractions can carry older line timestamps. Never move a
  # watermark backwards; otherwise the next run would scan the same rows again.
  if [[ -n "$current" && ! "$value" > "$current" ]]; then
    log_info "watermark $source.$entity kept at $current (observed $value)"
    return 0
  fi
  oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK('$source', '$entity', '$(sql_escape "$value")', $RUN_ID);" >/dev/null
  log_info "watermark $source.$entity = $value"
}

step_update_watermarks() {
  set -e
  step_reset
  section "Watermarks"
  local value count=0

  if (( ROWS_CUSTOMER > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS') FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark MYSQL CRM.CUSTOMERS "$value"; count=$((count + 1)); fi
  fi
  if (( ROWS_PRODUCT > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS') FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark POSTGRES ERP.PRODUCTS "$value"; count=$((count + 1)); fi
  fi
  if (( ROWS_STORE > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS') FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark POSTGRES ERP.STORES "$value"; count=$((count + 1)); fi
  fi
  if (( ROWS_ORDER > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS') FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark POSTGRES ERP.ORDERS "$value"; count=$((count + 1)); fi
  fi
  if (( ROWS_ORDER_LINE > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS') FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark POSTGRES ERP.ORDER_LINES "$value"; count=$((count + 1)); fi
  fi
  if (( ROWS_POS > 0 )); then
    value=$(oracle_etl_query "SELECT TO_CHAR(MAX(SALE_DATE),'YYYY-MM-DD') FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = $RUN_ID;" | head -n 1) || true
    if [[ -n "$value" ]]; then set_one_watermark LEGACY_POS POS.SALES "$value"; count=$((count + 1)); fi
  fi

  STEP_ROWS=$count
  STEP_MESSAGE="$count watermark(s) advanced"
  log_ok "$STEP_MESSAGE"
  return 0
}

# ---------------------------------------------------------------------------
# 20. ARCHIVE
# ---------------------------------------------------------------------------
step_archive_files() {
  set -e
  step_reset
  section "Archive"
  local archive_dir="$ARCHIVE_BASE/$RUN_ID"
  ensure_dir "$archive_dir"
  local i id path label copied=0
  for i in "${!FILE_IDS[@]}"; do
    id="${FILE_IDS[$i]}"
    path="${FILE_PATHS[$i]}"
    label="${FILE_LABELS[$i]}"
    oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.UPDATE_FILE_STATUS($id, 'LOADED');" >/dev/null
    if [[ -f "$path" ]]; then
      cp -p "$path" "$archive_dir/$(basename "$path")"
      copied=$((copied + 1))
    else
      log_warn "file disappeared before archive: $path"
    fi
    oracle_etl_do "NEXUS_CTL.PKG_ETL_AUDIT.UPDATE_FILE_STATUS($id, 'ARCHIVED');" >/dev/null
  done

  {
    printf 'NEXUS run manifest\n'
    printf 'run_id=%s\n' "$RUN_ID"
    printf 'mode=%s\n' "$MODE"
    printf 'run_date=%s\n' "$RUN_DATE"
    printf 'finished_at=%s\n' "$(now_utc)"
    printf 'git_commit=%s\n' "$(git_commit)"
    printf 'customer_rows=%s\n' "$ROWS_CUSTOMER"
    printf 'product_rows=%s\n' "$ROWS_PRODUCT"
    printf 'store_rows=%s\n' "$ROWS_STORE"
    printf 'order_rows=%s\n' "$ROWS_ORDER"
    printf 'order_line_rows=%s\n' "$ROWS_ORDER_LINE"
    printf 'pos_rows=%s\n' "$ROWS_POS"
    printf 'fact_rows=%s\n' "$FACT_ROWS"
    printf 'fact_net_clp=%s\n' "$FACT_NET"
    printf 'files:\n'
    for i in "${!FILE_IDS[@]}"; do
      if [[ -f "${FILE_PATHS[$i]}" ]]; then
        printf '  %s  %s  file_id=%s\n' "$(sha256_file "${FILE_PATHS[$i]}")" "${FILE_LABELS[$i]}" "${FILE_IDS[$i]}"
      else
        printf '  %s  %s  file_id=%s\n' "MISSING" "${FILE_LABELS[$i]}" "${FILE_IDS[$i]}"
      fi
    done
  } > "$archive_dir/manifest.txt"

  # External-table access logs are evidence too; move them out of landing.
  local ext_log
  for ext_log in "$LANDING_DIR"/EXT_*.log "$LANDING_DIR"/EXT_*.bad; do
    [[ -f "$ext_log" ]] && cp -p "$ext_log" "$archive_dir/$(basename "$ext_log")"
    [[ -f "$ext_log" ]] && rm -f "$ext_log"
  done

  if (( ! KEEP_LANDING )); then
    rm -f "$LANDING_DIR"/*.dat
  fi

  STEP_ROWS=$copied
  STEP_MESSAGE="$copied file(s) archived in data/archive/$RUN_ID"
  log_ok "$STEP_MESSAGE"
  return 0
}

# Resolve which POS date an incremental run targets.
resolve_run_date() {
  if full_mode; then
    RUN_DATE=$(date +%F)
    DATE_EXPLICIT=0
    return 0
  fi
  if [[ -n "${POS_DATE:-}" ]]; then
    validate_date "$POS_DATE"
    RUN_DATE="$POS_DATE"
    DATE_EXPLICIT=1
  else
    RUN_DATE=$(date +%F)
    DATE_EXPLICIT=0
  fi
}

dry_run_summary() {
  section "Dry run"
  log_info "mode=$MODE date=$RUN_DATE skip_pos=$SKIP_POS skip_prune=$SKIP_PRUNE keep_landing=$KEEP_LANDING"
  if full_mode; then
    log_info "FULL: extract all CRM/ERP rows and load POS files up to $(date -d 'yesterday' +%F)"
  else
    log_info "INCREMENTAL: extract rows at/after stored watermarks and POS date $RUN_DATE"
  fi
  log_info "landing dir: $LANDING_DIR"
  log_info "POS dir: $POS_DIR ($(find "$POS_DIR" -maxdepth 1 -name 'sales_pos_*.csv' | wc -l) files)"
  log_info "no database writes were made"
}
