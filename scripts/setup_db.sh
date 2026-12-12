#!/usr/bin/env bash
# Install (or reinstall) the Oracle schemas, tables, packages and seed rows.
# Safe to call repeatedly: it skips a complete installation unless --force.
set -Eeuo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=lib/common.sh
source "$SCRIPT_DIR/lib/common.sh"
# shellcheck source=lib/db.sh
source "$SCRIPT_DIR/lib/db.sh"

FORCE=0
while (( $# > 0 )); do
  case "$1" in
    --force) FORCE=1; shift ;;
    -h|--help) printf 'Usage: scripts/setup_db.sh [--force]\n'; exit 0 ;;
    *) die "unknown argument: $1" ;;
  esac
done

require_env_file
require_env ORACLE_PWD NEXUS_ETL_PWD NEXUS_RO_PWD
validate_oracle_password NEXUS_ETL_PWD
validate_oracle_password NEXUS_RO_PWD
require_cmd docker python3
docker_ready || die "Docker is not reachable for this user"
assert_dbs_healthy

SQL_DIR="$NEXUS_ROOT/sql/oracle"
RENDERED="$NEXUS_ROOT/data/.rendered/01_users.sql"
ensure_dir "$(dirname "$RENDERED")"

user_count() {
  local value
  value=$(oracle_system_query \
    "SELECT COUNT(*) FROM ALL_USERS
      WHERE USERNAME IN ('NEXUS_CTL','NEXUS_STG','NEXUS_DW','NEXUS_ETL','NEXUS_RO');" \
    | awk 'NF {v=$1} END {print v}')
  [[ "$value" =~ ^[0-9]+$ ]] || die "could not read Oracle user count (got '$value')"
  printf '%s' "$value"
}

object_count() {
  local value
  value=$(oracle_system_query \
    "SELECT COUNT(*) FROM ALL_OBJECTS
      WHERE OWNER IN ('NEXUS_CTL','NEXUS_STG','NEXUS_DW')
        AND OBJECT_TYPE = 'PACKAGE' AND STATUS = 'VALID'
        AND OBJECT_NAME IN ('PKG_ETL_AUDIT','PKG_DQ','PKG_DWH_LOAD','PKG_STG_ADMIN','PKG_STG_LOAD');" \
    | awk 'NF {v=$1} END {print v}')
  [[ "$value" =~ ^[0-9]+$ ]] || die "could not read Oracle package count (got '$value')"
  printf '%s' "$value"
}

install_file() {
  local file="$1"
  log_info "installing $(realpath --relative-to="$NEXUS_ROOT" "$file")"
  if ! oracle_system_script "$file"; then
    die "installation failed at $file"
  fi
}

validation() {
  section "Validation"
  local users packages invalid dim_rows etl_dim
  users=$(user_count)
  packages=$(object_count)
  invalid=$(oracle_system_query \
    "SELECT COUNT(*) FROM ALL_OBJECTS
      WHERE OWNER IN ('NEXUS_CTL','NEXUS_STG','NEXUS_DW') AND STATUS = 'INVALID';" \
    | awk 'NF {v=$1} END {print v}')
  dim_rows=$(oracle_system_query "SELECT COUNT(*) FROM NEXUS_DW.DIM_DATE;" \
    | awk 'NF {v=$1} END {print v}')

  [[ "$users" == "5" ]] || die "expected 5 NEXUS users, found $users"
  [[ "$packages" == "5" ]] || die "expected 5 valid packages, found $packages"
  [[ "$invalid" == "0" ]] || {
    oracle_system_query \
      "SELECT OWNER || '.' || OBJECT_NAME || ' (' || OBJECT_TYPE || ')' 
         FROM ALL_OBJECTS
        WHERE OWNER IN ('NEXUS_CTL','NEXUS_STG','NEXUS_DW') AND STATUS = 'INVALID';" || true
    die "$invalid invalid Oracle object(s) after install"
  }
  [[ "$dim_rows" =~ ^[0-9]+$ ]] && (( dim_rows > 3000 )) \
    || die "DIM_DATE has only $dim_rows rows"

  etl_dim=$(oracle_etl_query "SELECT COUNT(*) FROM NEXUS_DW.DIM_DATE;" \
    | awk 'NF {v=$1} END {print v}') \
    || die "NEXUS_ETL cannot query the warehouse after install"
  [[ "$etl_dim" == "$dim_rows" ]] || die "NEXUS_ETL sees $etl_dim date rows, expected $dim_rows"

  log_ok "users=$users packages=$packages invalid=$invalid dim_date=$dim_rows"
  log_ok "Oracle install complete"
}

section "Oracle installation"
log_info "container=$ORACLE_CONTAINER service=$ORACLE_LOCAL_SERVICE"

CURRENT_USERS=$(user_count)
if (( FORCE )); then
  log_warn "--force: dropping NEXUS schemas and all their data"
  oracle_system_script "$SQL_DIR/setup/00_drop.sql"
  CURRENT_USERS=0
elif (( CURRENT_USERS == 5 )); then
  CURRENT_PACKAGES=$(object_count)
  CURRENT_DIM=$(oracle_system_query "SELECT COUNT(*) FROM NEXUS_DW.DIM_DATE;" 2>/dev/null \
    | awk 'NF {v=$1} END {print v}' || true)
  if [[ "$CURRENT_PACKAGES" == "5" && "${CURRENT_DIM:-0}" =~ ^[0-9]+$ ]] && (( CURRENT_DIM > 3000 )); then
    log_ok "NEXUS Oracle installation already present; nothing to do (use --force to rebuild)"
    validation
    exit 0
  fi
  die "NEXUS users exist but the install is incomplete; rerun with --force"
elif (( CURRENT_USERS != 0 )); then
  die "$CURRENT_USERS/5 NEXUS users exist (partial install); rerun with --force"
fi

render_template "$SQL_DIR/setup/01_users.sql.tpl" "$RENDERED" \
  "__ETL_PWD__" "$NEXUS_ETL_PWD" \
  "__RO_PWD__" "$NEXUS_RO_PWD"
chmod 600 "$RENDERED"

install_file "$SQL_DIR/setup/02_tablespace.sql"
install_file "$RENDERED"
install_file "$SQL_DIR/setup/05_directory.sql"
install_file "$SQL_DIR/setup/10_ctl_ddl.sql"
install_file "$SQL_DIR/setup/11_stg_ddl.sql"
install_file "$SQL_DIR/setup/11b_ext_tables.sql"
install_file "$SQL_DIR/setup/12_dw_ddl.sql"
install_file "$SQL_DIR/packages/20_pkg_etl_audit.sql"
install_file "$SQL_DIR/setup/29_pre_grants.sql"
install_file "$SQL_DIR/packages/21_pkg_dq.sql"
install_file "$SQL_DIR/packages/22_pkg_dw_load.sql"
install_file "$SQL_DIR/packages/23_pkg_stg_admin.sql"
install_file "$SQL_DIR/packages/24_pkg_stg_load.sql"
install_file "$SQL_DIR/setup/30_grants.sql"
install_file "$SQL_DIR/setup/40_seed_dim_date.sql"
install_file "$SQL_DIR/setup/41_unknown_members.sql"

validation
