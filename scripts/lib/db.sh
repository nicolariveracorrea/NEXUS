#!/usr/bin/env bash
# Docker / database adapters. All client tools run inside their containers, so
# the host only needs Docker + Bash (no sqlplus, mysql or psql installation).

ORACLE_CONTAINER="nexus-oracle"
MYSQL_CONTAINER="nexus-mysql"
POSTGRES_CONTAINER="nexus-postgres"
DASHBOARD_CONTAINER="nexus-dashboard"
ORACLE_LOCAL_SERVICE="${ORACLE_SERVICE:-FREEPDB1}"

_sqlplus_settings() {
  cat <<'SQL'
SET DEFINE OFF
SET FEEDBACK OFF
SET HEADING OFF
SET PAGESIZE 0
SET LINESIZE 32767
SET TRIMOUT ON
SET SERVEROUTPUT OFF
SET VERIFY OFF
WHENEVER SQLERROR EXIT SQL.SQLCODE
SQL
}

# Read SQL from stdin and run it as SYSDBA in the pluggable database.
oracle_system_exec() {
  {
    _sqlplus_settings
    printf 'ALTER SESSION SET CONTAINER=%s;\n' "$ORACLE_LOCAL_SERVICE"
    cat
  } | docker exec -i "$ORACLE_CONTAINER" sqlplus -s -L / as sysdba
}

oracle_system_script() {
  local file="$1"
  [[ -f "$file" ]] || die "SQL file not found: $file"
  oracle_system_exec < "$file"
}

oracle_system_query() {
  local sql="$1"
  printf '%s\n' "$sql" | oracle_system_exec \
    | tr -d '\r' \
    | awk 'NF && $0 !~ /^(Connected\.|SQL>|ERROR)/ {print}'
}

# Read SQL from stdin and run it as NEXUS_ETL. The password travels over stdin,
# never in the docker exec argument list.
oracle_etl_exec() {
  {
    _sqlplus_settings
    printf 'CONNECT NEXUS_ETL/%s@localhost/%s\n' "$NEXUS_ETL_PWD" "$ORACLE_LOCAL_SERVICE"
    cat
  } | docker exec -i "$ORACLE_CONTAINER" sqlplus -s -L /nolog
}

oracle_etl_query() {
  local sql="$1"
  printf '%s\n' "$sql" | oracle_etl_exec \
    | tr -d '\r' \
    | awk 'NF && $0 !~ /^(Connected\.|SQL>|ERROR)/ {print}'
}

# Evaluate a PL/SQL expression that returns NUMBER and print only the number.
oracle_call_number() {
  local expression="$1"
  local block
  block=$(cat <<SQL
VAR result NUMBER
BEGIN
  :result := $expression;
END;
/
PRINT result
SQL
)
  local output
  output=$(printf '%s\n' "$block" | oracle_etl_exec) || return $?
  printf '%s\n' "$output" | tr -d '\r' \
    | awk '/^[[:space:]]*-?[0-9]+[[:space:]]*$/ {value=$1} END {print value}'
}

# Run a procedure or anonymous block. Output is passed through.
oracle_etl_do() {
  local plsql="$1"
  printf 'BEGIN\n%s\nEND;\n/\n' "$plsql" | oracle_etl_exec
}

# Run a SQL*Plus script stored in the mounted repo (/nexus/sql/...).
oracle_etl_script() {
  local container_path="$1"
  shift
  local args="$*"
  printf '@%s %s\n' "$container_path" "$args" | oracle_etl_exec
}

mysql_exec() {
  docker exec -i \
    -e MYSQL_PWD="${MYSQL_PASSWORD}" \
    "$MYSQL_CONTAINER" \
    mysql --batch --raw --skip-column-names \
      -u "${MYSQL_USER:-nexus}" "${MYSQL_DATABASE:-crm}"
}

mysql_file() {
  local file="$1"
  [[ -f "$file" ]] || die "SQL file not found: $file"
  mysql_exec < "$file"
}

postgres_exec() {
  docker exec -i \
    -e PGPASSWORD="${POSTGRES_PASSWORD}" \
    "$POSTGRES_CONTAINER" \
    psql -X -q -A -t -v ON_ERROR_STOP=1 \
      -U "${POSTGRES_USER:-nexus}" -d "${POSTGRES_DB:-erp}"
}

postgres_copy() {
  local sql="$1"
  docker exec -i \
    -e PGPASSWORD="${POSTGRES_PASSWORD}" \
    "$POSTGRES_CONTAINER" \
    psql -X -q -A -t -v ON_ERROR_STOP=1 \
      -U "${POSTGRES_USER:-nexus}" -d "${POSTGRES_DB:-erp}" -c "$sql"
}

postgres_file() {
  local file="$1"
  [[ -f "$file" ]] || die "SQL file not found: $file"
  postgres_exec < "$file"
}

container_state() {
  local name="$1"
  docker inspect -f '{{if .State.Health}}{{.State.Health.Status}}{{else}}{{.State.Status}}{{end}}' "$name" 2>/dev/null
}

wait_for_dbs() {
  local timeout="${WAIT_TIMEOUT:-600}"
  local start now elapsed status name
  start=$(date +%s)
  log_info "waiting for Oracle, MySQL and PostgreSQL (timeout ${timeout}s)"
  while true; do
    now=$(date +%s)
    elapsed=$((now - start))
    local all_ok=1
    local report=""
    for name in "$ORACLE_CONTAINER" "$MYSQL_CONTAINER" "$POSTGRES_CONTAINER"; do
      status=$(container_state "$name")
      [[ -n "$status" ]] || status="missing"
      report+="$name=$status "
      [[ "$status" == "healthy" ]] || all_ok=0
    done
    if [[ $all_ok -eq 1 ]]; then
      log_ok "all database containers are healthy"
      return 0
    fi
    if (( elapsed >= timeout )); then
      log_error "timeout waiting for databases: $report"
      for name in "$ORACLE_CONTAINER" "$MYSQL_CONTAINER" "$POSTGRES_CONTAINER"; do
        if [[ "$(container_state "$name")" == "unhealthy" ]]; then
          log_error "last 30 log lines from $name:"
          docker logs --tail 30 "$name" 2>&1 || true
        fi
      done
      return 1
    fi
    if (( elapsed > 0 && elapsed % 20 < 2 )); then
      log_info "still waiting: $report"
    fi
    sleep 2
  done
}

assert_dbs_healthy() {
  local name status
  for name in "$ORACLE_CONTAINER" "$MYSQL_CONTAINER" "$POSTGRES_CONTAINER"; do
    status=$(container_state "$name")
    [[ "$status" == "healthy" ]] || die "$name is not healthy (state=${status:-missing}); run 'make up && make wait'"
  done
}

latest_run_id() {
  oracle_etl_query "SELECT MAX(RUN_ID) FROM NEXUS_CTL.VW_RUNS;" | awk 'NF {value=$1} END {print value}'
}
