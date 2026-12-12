#!/usr/bin/env bash
# =============================================================================
# NEXUS · ejecuta JSQ_NEXUS_DAILY con dsjob (IBM InfoSphere DataStage 11.7+)
#
# Este script NO se conecta a Oracle/MySQL/PostgreSQL y NO crea el ETL_RUN.
# Recibe un RUN_ID ya creado y lo pasa como parámetro a la secuencia.
# No contiene credenciales: use DS_AUTHFILE o el credential cache de dsjob.
#
# Estado: revisado con `bash -n`; no ejecutado contra un servidor DataStage.
# =============================================================================
set -Eeuo pipefail
umask 027

readonly SCRIPT_NAME="$(basename "${BASH_SOURCE[0]}")"
readonly SCRIPT_VERSION="1.0.0"
readonly DEFAULT_JOB="JSQ_NEXUS_DAILY"

# ---------------------------------------------------------------------------
# Salida / errores
# ---------------------------------------------------------------------------
die() {
  printf 'ERROR: %s\n' "$*" >&2
  exit 1
}

fail() {
  local code="$1"
  shift
  printf 'ERROR: %s\n' "$*" >&2
  exit "$code"
}

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

usage() {
  cat <<'EOF'
Uso: dsjob_run_nexus.sh --run-id N --mode FULL|INCREMENTAL --run-date YYYY-MM-DD [opciones]

Ejecuta la secuencia JSQ_NEXUS_DAILY de DataStage con dsjob. El RUN_ID debe
existir previamente en NEXUS_CTL.ETL_RUN (PKG_ETL_AUDIT.START_RUN). El script
no crea la corrida ni se conecta a las bases.

Obligatorios:
  --run-id N                 ETL_RUN.RUN_ID (entero > 0)
  --mode FULL|INCREMENTAL    Modo de la corrida
  --run-date YYYY-MM-DD      Fecha lógica (POS incremental)

Conexión (una de las dos formas):
  DS_AUTHFILE=/ruta/authfile          Archivo de autenticación de dsjob.
                                      No se lee ni se imprime su contenido.
  DS_DOMAIN=host:puerto               Dominio de Information Server (modo dominio)
  DS_SERVER=engine                    Servidor DataStage (modo dominio)
  DS_USER=usuario                     Usuario DataStage (modo dominio)
                                      Sin password en argumentos: dsjob usará
                                      su credential cache o lo pedirá de forma
                                      interactiva.

Opcionales:
  --project NOMBRE           Proyecto DataStage (default: DS_PROJECT)
  --job NOMBRE               Job/seq a ejecutar (default: JSQ_NEXUS_DAILY)
  --domain VALOR             Sobrescribe DS_DOMAIN
  --server VALOR             Sobrescribe DS_SERVER
  --user VALOR               Sobrescribe DS_USER
  --authfile RUTA            Sobrescribe DS_AUTHFILE
  --wm-crm TS                Watermark MYSQL/CRM.CUSTOMERS ('YYYY-MM-DD HH:MM:SS')
  --wm-product TS            Watermark POSTGRES/ERP.PRODUCTS
  --wm-store TS              Watermark POSTGRES/ERP.STORES
  --wm-order TS              Watermark POSTGRES/ERP.ORDERS
  --wm-order-line TS         Watermark POSTGRES/ERP.ORDER_LINES
  --pos-file-pattern PATH    Archivo/patrón POS (default según modo y DS_POS_DIR)
  --skip-pos                 Pasa SKIP_POS=1 (no ejecuta POS)
  --skip-prune               Pasa SKIP_PRUNE=1 (no trunca staging)
  --param NOMBRE=VALOR       Parámetro adicional para dsjob (repetible)
  --log-dir DIR              Directorio de logs (default: logs/datastage)
  --timeout SEG              Timeout para dsjob (0 = sin timeout; default: DS_TIMEOUT_SEC)
  --reset                    Ejecuta 'dsjob -run -mode RESET -wait' antes de NORMAL
  --dry-run                  Muestra el comando y no ejecuta dsjob
  -h, --help                 Muestra esta ayuda

Variables de entorno:
  DS_PROJECT, DS_DOMAIN, DS_SERVER, DS_USER, DS_AUTHFILE, DS_JOB,
  DS_LOG_DIR, DS_POS_DIR, DS_TIMEOUT_SEC.
  No se lee .env ni ningún archivo de credenciales.

Ejemplos:
  DS_PROJECT=NEXUS_DS DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
    ./dsjob_run_nexus.sh --run-id 42 --mode FULL --run-date 2026-12-12

  DS_PROJECT=NEXUS_DS DS_DOMAIN=iis:9445 DS_SERVER=engine01 DS_USER=etl \
    ./dsjob_run_nexus.sh --run-id 43 --mode INCREMENTAL --run-date 2026-12-12 \
      --wm-crm '2026-12-11 23:59:59' --wm-product '2026-12-11 23:59:59' \
      --wm-store '2026-12-11 23:59:59' --wm-order '2026-12-11 23:59:59' \
      --wm-order-line '2026-12-11 23:59:59' --dry-run

Códigos de salida:
  0  secuencia OK (incluye warnings de DataStage, status 2)
  1  error de uso/configuración local
  2  job fallido/abortado (status 3/4)
  3  error de invocación/conexión de dsjob
  4  timeout
  5  estado de job desconocido
  130 interrumpido por señal

Nota: este script requiere un servidor DataStage con licencia. No funciona
sin Information Server, proyecto, conexiones y jobs compilados.
EOF
}

# ---------------------------------------------------------------------------
# Defaults (sin credenciales)
# ---------------------------------------------------------------------------
DS_PROJECT="${DS_PROJECT:-}"
DS_DOMAIN="${DS_DOMAIN:-}"
DS_SERVER="${DS_SERVER:-}"
DS_USER="${DS_USER:-}"
DS_AUTHFILE="${DS_AUTHFILE:-}"
DS_JOB="${DS_JOB:-$DEFAULT_JOB}"
DS_LOG_DIR="${DS_LOG_DIR:-logs/datastage}"
DS_POS_DIR="${DS_POS_DIR:-/nexus/data/pos}"
DS_TIMEOUT_SEC="${DS_TIMEOUT_SEC:-0}"

RUN_ID=""
RUN_MODE=""
RUN_DATE=""
WM_CRM=""
WM_PRODUCT=""
WM_STORE=""
WM_ORDER=""
WM_ORDER_LINE=""
POS_FILE_PATTERN=""
SKIP_POS="0"
SKIP_PRUNE="0"
DRY_RUN=0
RESET=0
EXTRA_PARAMS=()

# ---------------------------------------------------------------------------
# Parseo de argumentos
# ---------------------------------------------------------------------------
while (( $# > 0 )); do
  case "$1" in
    --run-id)
      [[ $# -ge 2 ]] || die "--run-id requiere un valor"
      RUN_ID="$2"; shift 2 ;;
    --mode)
      [[ $# -ge 2 ]] || die "--mode requiere FULL o INCREMENTAL"
      RUN_MODE="$2"; shift 2 ;;
    --run-date|--date)
      [[ $# -ge 2 ]] || die "--run-date requiere YYYY-MM-DD"
      RUN_DATE="$2"; shift 2 ;;
    --wm-crm)
      [[ $# -ge 2 ]] || die "--wm-crm requiere un timestamp"
      WM_CRM="$2"; shift 2 ;;
    --wm-product)
      [[ $# -ge 2 ]] || die "--wm-product requiere un timestamp"
      WM_PRODUCT="$2"; shift 2 ;;
    --wm-store)
      [[ $# -ge 2 ]] || die "--wm-store requiere un timestamp"
      WM_STORE="$2"; shift 2 ;;
    --wm-order)
      [[ $# -ge 2 ]] || die "--wm-order requiere un timestamp"
      WM_ORDER="$2"; shift 2 ;;
    --wm-order-line)
      [[ $# -ge 2 ]] || die "--wm-order-line requiere un timestamp"
      WM_ORDER_LINE="$2"; shift 2 ;;
    --pos-file-pattern)
      [[ $# -ge 2 ]] || die "--pos-file-pattern requiere un valor"
      POS_FILE_PATTERN="$2"; shift 2 ;;
    --skip-pos)
      SKIP_POS="1"; shift ;;
    --skip-prune)
      SKIP_PRUNE="1"; shift ;;
    --param)
      [[ $# -ge 2 ]] || die "--param requiere NOMBRE=VALOR"
      EXTRA_PARAMS+=("$2"); shift 2 ;;
    --project)
      [[ $# -ge 2 ]] || die "--project requiere un valor"
      DS_PROJECT="$2"; shift 2 ;;
    --domain)
      [[ $# -ge 2 ]] || die "--domain requiere un valor"
      DS_DOMAIN="$2"; shift 2 ;;
    --server)
      [[ $# -ge 2 ]] || die "--server requiere un valor"
      DS_SERVER="$2"; shift 2 ;;
    --user)
      [[ $# -ge 2 ]] || die "--user requiere un valor"
      DS_USER="$2"; shift 2 ;;
    --authfile)
      [[ $# -ge 2 ]] || die "--authfile requiere una ruta"
      DS_AUTHFILE="$2"; shift 2 ;;
    --job)
      [[ $# -ge 2 ]] || die "--job requiere un valor"
      DS_JOB="$2"; shift 2 ;;
    --log-dir)
      [[ $# -ge 2 ]] || die "--log-dir requiere una ruta"
      DS_LOG_DIR="$2"; shift 2 ;;
    --timeout)
      [[ $# -ge 2 ]] || die "--timeout requiere segundos"
      DS_TIMEOUT_SEC="$2"; shift 2 ;;
    --reset)
      RESET=1; shift ;;
    --dry-run)
      DRY_RUN=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    --)
      shift; break ;;
    *)
      usage >&2
      die "argumento desconocido: $1" ;;
  esac
done

# ---------------------------------------------------------------------------
# Validaciones
# ---------------------------------------------------------------------------
[[ -n "$DS_PROJECT" ]] || die "DS_PROJECT es obligatorio (--project o variable de entorno)"
[[ "$DS_PROJECT" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] \
  || die "DS_PROJECT contiene caracteres no válidos: '$DS_PROJECT'"

[[ -n "$DS_JOB" ]] || die "el nombre del job no puede estar vacío"
[[ "$DS_JOB" =~ ^[A-Za-z0-9_][A-Za-z0-9._-]*$ ]] \
  || die "DS_JOB contiene caracteres no válidos: '$DS_JOB'"

[[ "$RUN_ID" =~ ^[0-9]+$ ]] || die "--run-id debe ser un entero positivo"
(( RUN_ID > 0 )) || die "--run-id debe ser > 0 (0 es el centinela inválido)"
(( ${#RUN_ID} <= 18 )) || die "--run-id excede 18 dígitos"

RUN_MODE="$(printf '%s' "$RUN_MODE" | tr '[:lower:]' '[:upper:]')"
[[ "$RUN_MODE" == "FULL" || "$RUN_MODE" == "INCREMENTAL" ]] \
  || die "--mode debe ser FULL o INCREMENTAL (recibido: '${RUN_MODE:-<vacío>}')"

validate_date() {
  local value="$1"
  [[ "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}$ ]] || return 1
  LC_ALL=C date -d "$value" '+%Y-%m-%d' >/dev/null 2>&1 || return 1
  [[ "$(LC_ALL=C date -d "$value" '+%Y-%m-%d')" == "$value" ]] || return 1
}

validate_ts() {
  local value="$1"
  [[ "$value" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}\ [0-9]{2}:[0-9]{2}:[0-9]{2}$ ]] || return 1
  local normalized
  normalized="$(LC_ALL=C date -d "$value" '+%Y-%m-%d %H:%M:%S' 2>/dev/null)" || return 1
  [[ "$normalized" == "$value" ]] || return 1
}

validate_date "$RUN_DATE" || die "--run-date inválida: '${RUN_DATE:-<vacío>}' (use YYYY-MM-DD)"
[[ "$RUN_DATE" != "1970-01-01" ]] || die "--run-date no puede ser el centinela 1970-01-01"

if [[ -n "$WM_CRM" ]]; then validate_ts "$WM_CRM" || die "--wm-crm inválido: '$WM_CRM'"; fi
if [[ -n "$WM_PRODUCT" ]]; then validate_ts "$WM_PRODUCT" || die "--wm-product inválido: '$WM_PRODUCT'"; fi
if [[ -n "$WM_STORE" ]]; then validate_ts "$WM_STORE" || die "--wm-store inválido: '$WM_STORE'"; fi
if [[ -n "$WM_ORDER" ]]; then validate_ts "$WM_ORDER" || die "--wm-order inválido: '$WM_ORDER'"; fi
if [[ -n "$WM_ORDER_LINE" ]]; then validate_ts "$WM_ORDER_LINE" || die "--wm-order-line inválido: '$WM_ORDER_LINE'"; fi

# Defaults seguros: 1970 => extracción completa de esa entidad.
if [[ -z "$WM_CRM" ]]; then WM_CRM="1970-01-01 00:00:00"; fi
if [[ -z "$WM_PRODUCT" ]]; then WM_PRODUCT="1970-01-01 00:00:00"; fi
if [[ -z "$WM_STORE" ]]; then WM_STORE="1970-01-01 00:00:00"; fi
if [[ -z "$WM_ORDER" ]]; then WM_ORDER="1970-01-01 00:00:00"; fi
if [[ -z "$WM_ORDER_LINE" ]]; then WM_ORDER_LINE="1970-01-01 00:00:00"; fi

[[ "$SKIP_POS" =~ ^[01]$ ]] || die "SKIP_POS debe ser 0 o 1"
[[ "$SKIP_PRUNE" =~ ^[01]$ ]] || die "SKIP_PRUNE debe ser 0 o 1"
[[ "$DS_TIMEOUT_SEC" =~ ^[0-9]+$ ]] || die "DS_TIMEOUT_SEC debe ser un entero >= 0"

# Conexión: authfile o modo dominio. Nunca password en argumentos.
if [[ -n "$DS_AUTHFILE" ]]; then
  [[ -r "$DS_AUTHFILE" ]] || fail 1 "DS_AUTHFILE no existe o no es legible: '$DS_AUTHFILE'"
  if [[ -n "$DS_DOMAIN" ]]; then
    [[ "$DS_DOMAIN" =~ ^[A-Za-z0-9._:-]+$ ]] \
      || die "DS_DOMAIN contiene caracteres no válidos"
  fi
  CONN_ARGS=(-authfile "$DS_AUTHFILE")
else
  [[ -n "$DS_DOMAIN" ]] || die "DS_DOMAIN es obligatorio (o use --authfile)"
  [[ -n "$DS_SERVER" ]] || die "DS_SERVER es obligatorio (o use --authfile)"
  [[ -n "$DS_USER" ]] || die "DS_USER es obligatorio (o use --authfile)"
  [[ "$DS_DOMAIN" =~ ^[A-Za-z0-9._:-]+$ ]] \
    || die "DS_DOMAIN contiene caracteres no válidos"
  [[ "$DS_SERVER" =~ ^[A-Za-z0-9._:-]+$ ]] \
    || die "DS_SERVER contiene caracteres no válidos"
  [[ "$DS_USER" =~ ^[A-Za-z0-9._@-]+$ ]] \
    || die "DS_USER contiene caracteres no válidos"
  CONN_ARGS=(-domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER")
fi

# Patrón POS por defecto (path del engine, no del repo).
if [[ -z "$POS_FILE_PATTERN" ]]; then
  if [[ "$RUN_MODE" == "FULL" ]]; then
    POS_FILE_PATTERN="${DS_POS_DIR%/}/sales_pos_*.csv"
  else
    POS_FILE_PATTERN="${DS_POS_DIR%/}/sales_pos_${RUN_DATE}.csv"
  fi
fi
[[ "$POS_FILE_PATTERN" != *$'\n'* && "$POS_FILE_PATTERN" != *$'\r'* ]] \
  || die "POS_FILE_PATTERN contiene saltos de línea"

# Logs
mkdir -p "$DS_LOG_DIR" || fail 1 "no puedo crear el directorio de logs: $DS_LOG_DIR"
[[ -w "$DS_LOG_DIR" ]] || fail 1 "el directorio de logs no es escribible: $DS_LOG_DIR"
STAMP="$(date '+%Y%m%d_%H%M%S')"
LOG_FILE="$DS_LOG_DIR/dsjob_${RUN_ID}_${STAMP}_$$.log"

# ---------------------------------------------------------------------------
# Parámetros para dsjob (sin duplicados)
# ---------------------------------------------------------------------------
declare -A PARAM_SEEN=()
PARAM_ARGS=()

add_param() {
  local name="$1"
  local value="$2"
  [[ "$name" =~ ^[A-Za-z_][A-Za-z0-9_]*$ ]] \
    || die "nombre de parámetro inválido: '$name'"
  [[ "$value" != *$'\n'* && "$value" != *$'\r'* ]] \
    || die "el parámetro '$name' contiene saltos de línea"
  if [[ -n "${PARAM_SEEN[$name]:-}" ]]; then
    die "parámetro duplicado: '$name' (use --param solo para parámetros no construidos)"
  fi
  PARAM_SEEN[$name]=1
  PARAM_ARGS+=(-param "$name=$value")
}

add_param RUN_ID "$RUN_ID"
add_param RUN_MODE "$RUN_MODE"
add_param RUN_DATE "$RUN_DATE"
add_param WM_CRM "$WM_CRM"
add_param WM_PRODUCT "$WM_PRODUCT"
add_param WM_STORE "$WM_STORE"
add_param WM_ORDER "$WM_ORDER"
add_param WM_ORDER_LINE "$WM_ORDER_LINE"
add_param POS_FILE_PATTERN "$POS_FILE_PATTERN"
add_param SKIP_POS "$SKIP_POS"
add_param SKIP_PRUNE "$SKIP_PRUNE"

for extra in ${EXTRA_PARAMS[@]+"${EXTRA_PARAMS[@]}"}; do
  [[ "$extra" == *=* ]] || die "--param debe tener formato NOMBRE=VALOR: '$extra'"
  p_name="${extra%%=*}"
  p_value="${extra#*=}"
  add_param "$p_name" "$p_value"
done

# ---------------------------------------------------------------------------
# Resumen / dry-run
# ---------------------------------------------------------------------------
print_command() {
  local -a display=()
  display=(dsjob)
  if [[ -n "$DS_AUTHFILE" ]]; then
    display+=(-authfile '<authfile>')
  else
    display+=(-domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER")
  fi
  if (( RESET )); then
    display+=(-run -mode RESET -wait "$DS_PROJECT" "$DS_JOB")
    printf '  '; printf '%q ' "${display[@]}"; printf '\n'
    display=(dsjob)
    if [[ -n "$DS_AUTHFILE" ]]; then
      display+=(-authfile '<authfile>')
    else
      display+=(-domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER")
    fi
  fi
  display+=(-run -mode NORMAL -wait "${PARAM_ARGS[@]}" "$DS_PROJECT" "$DS_JOB")
  printf '  '; printf '%q ' "${display[@]}"; printf '\n'
}

{
  printf 'NEXUS DataStage runner v%s\n' "$SCRIPT_VERSION"
  printf 'timestamp=%s\n' "$(date '+%Y-%m-%d %H:%M:%S %z')"
  printf 'script=%s\n' "$SCRIPT_NAME"
  printf 'project=%s job=%s\n' "$DS_PROJECT" "$DS_JOB"
  printf 'run_id=%s run_mode=%s run_date=%s\n' "$RUN_ID" "$RUN_MODE" "$RUN_DATE"
  printf 'auth=%s\n' "$([[ -n "$DS_AUTHFILE" ]] && printf 'authfile' || printf 'domain')"
  printf 'domain=%s server=%s user=%s\n' "${DS_DOMAIN:-<authfile>}" "${DS_SERVER:-<authfile>}" "${DS_USER:-<authfile>}"
  printf 'wm_crm=%s wm_product=%s wm_store=%s wm_order=%s wm_order_line=%s\n' \
    "$WM_CRM" "$WM_PRODUCT" "$WM_STORE" "$WM_ORDER" "$WM_ORDER_LINE"
  printf 'pos_file_pattern=%s skip_pos=%s skip_prune=%s timeout=%s reset=%s\n' \
    "$POS_FILE_PATTERN" "$SKIP_POS" "$SKIP_PRUNE" "$DS_TIMEOUT_SEC" "$RESET"
  printf 'log_file=%s\n' "$LOG_FILE"
} | tee -a "$LOG_FILE"

if (( DRY_RUN )); then
  printf '\nDRY-RUN: no se ejecutó dsjob. Comando previsto:\n'
  print_command
  printf 'DRY-RUN OK\n'
  exit 0
fi

command -v dsjob >/dev/null 2>&1 \
  || fail 1 "dsjob no está en PATH; cargue dsenv o instale el cliente DataStage"
if (( DS_TIMEOUT_SEC > 0 )); then
  command -v timeout >/dev/null 2>&1 \
    || fail 1 "timeout no está disponible; use --timeout 0 o instale coreutils"
fi

# ---------------------------------------------------------------------------
# Estado previo
# ---------------------------------------------------------------------------
JOBINFO_PRE="$DS_LOG_DIR/jobinfo_before_${RUN_ID}_${STAMP}.txt"
set +e
dsjob "${CONN_ARGS[@]}" -jobinfo "$DS_PROJECT" "$DS_JOB" >"$JOBINFO_PRE" 2>&1
PRE_RC=$?
set -e

if (( PRE_RC != 0 )); then
  cat "$JOBINFO_PRE" | tee -a "$LOG_FILE" >&2
  fail 3 "no puedo leer -jobinfo de $DS_PROJECT/$DS_JOB (rc=$PRE_RC); revise proyecto, conexión y authfile"
fi

cat "$JOBINFO_PRE" | tee -a "$LOG_FILE"
if grep -Eq 'Interim Status[[:space:]]*:[[:space:]]*RUNNING' "$JOBINFO_PRE"; then
  fail 3 "el job $DS_PROJECT/$DS_JOB ya está en ejecución (Interim Status RUNNING)"
fi

# ---------------------------------------------------------------------------
# Reset opcional
# ---------------------------------------------------------------------------
if (( RESET )); then
  log "RESET de $DS_PROJECT/$DS_JOB"
  set +e
  dsjob "${CONN_ARGS[@]}" -run -mode RESET -wait "$DS_PROJECT" "$DS_JOB" \
    2>&1 | tee -a "$LOG_FILE"
  RESET_RC=${PIPESTATUS[0]}
  set -e
  if (( RESET_RC != 0 )); then
    fail 3 "falló el RESET de $DS_PROJECT/$DS_JOB (rc=$RESET_RC)"
  fi
fi

# ---------------------------------------------------------------------------
# Ejecución
# ---------------------------------------------------------------------------
RUN_CMD=(dsjob "${CONN_ARGS[@]}" -run -mode NORMAL -wait "${PARAM_ARGS[@]}" "$DS_PROJECT" "$DS_JOB")
if (( DS_TIMEOUT_SEC > 0 )); then
  RUN_CMD=(timeout "$DS_TIMEOUT_SEC" "${RUN_CMD[@]}")
fi

log "ejecutando RUN_ID=$RUN_ID mode=$RUN_MODE date=$RUN_DATE"
set +e
"${RUN_CMD[@]}" 2>&1 | tee -a "$LOG_FILE"
RUN_RC=${PIPESTATUS[0]}
set -e

if (( RUN_RC == 124 )); then
  log "timeout después de ${DS_TIMEOUT_SEC}s"
  fail 4 "timeout: dsjob excedió ${DS_TIMEOUT_SEC}s para RUN_ID=$RUN_ID"
fi

# ---------------------------------------------------------------------------
# Estado posterior y logs
# ---------------------------------------------------------------------------
JOBINFO_POST="$DS_LOG_DIR/jobinfo_after_${RUN_ID}_${STAMP}.txt"
LOGSUM_FILE="$DS_LOG_DIR/logsum_${RUN_ID}_${STAMP}.txt"
LOGDETAIL_FILE="$DS_LOG_DIR/logdetail_${RUN_ID}_${STAMP}.txt"

set +e
dsjob "${CONN_ARGS[@]}" -jobinfo "$DS_PROJECT" "$DS_JOB" >"$JOBINFO_POST" 2>&1
INFO_RC=$?
set -e

if (( INFO_RC == 0 )); then
  cat "$JOBINFO_POST" | tee -a "$LOG_FILE"
else
  log "ADVERTENCIA: -jobinfo posterior falló (rc=$INFO_RC)"
fi

set +e
dsjob "${CONN_ARGS[@]}" -logsum "$DS_PROJECT" "$DS_JOB" >"$LOGSUM_FILE" 2>&1
LOGSUM_RC=$?
dsjob "${CONN_ARGS[@]}" -logdetail "$DS_PROJECT" "$DS_JOB" >"$LOGDETAIL_FILE" 2>&1
LOGDETAIL_RC=$?
set -e

if (( LOGSUM_RC == 0 )); then
  log "logsum: $LOGSUM_FILE"
else
  log "ADVERTENCIA: -logsum falló (rc=$LOGSUM_RC)"
fi
if (( LOGDETAIL_RC == 0 )); then
  log "logdetail: $LOGDETAIL_FILE"
else
  log "ADVERTENCIA: -logdetail falló (rc=$LOGDETAIL_RC)"
fi

# Parseo de "Job Status : RUN OK (1)" / "RUN FAILED (3)" / "RUN ABORTED (4)".
STATUS_CODE=""
if [[ -s "$JOBINFO_POST" ]]; then
  STATUS_CODE="$(awk -F'[()]' '
    /^[[:space:]]*Job Status[[:space:]]*:/ {
      gsub(/[[:space:]]/, "", $2);
      print $2;
      exit
    }' "$JOBINFO_POST")"
fi

if [[ ! "$STATUS_CODE" =~ ^[0-9]+$ ]]; then
  fail 5 "no pude interpretar Job Status en $JOBINFO_POST (rc_run=$RUN_RC)"
fi

log "dsjob rc=$RUN_RC · job status=$STATUS_CODE · log=$LOG_FILE"

case "$STATUS_CODE" in
  1|2)
    if (( RUN_RC != 0 )); then
      fail 3 "dsjob retornó rc=$RUN_RC aunque el job figura status=$STATUS_CODE"
    fi
    if [[ "$STATUS_CODE" == "2" ]]; then
      log "ADVERTENCIA: el job terminó con warnings (status 2)"
    fi
    printf 'OK run_id=%s job=%s status=%s log=%s\n' \
      "$RUN_ID" "$DS_JOB" "$STATUS_CODE" "$LOG_FILE"
    exit 0
    ;;
  3|4)
    fail 2 "job $DS_JOB falló/abortó (status=$STATUS_CODE); revise $LOGDETAIL_FILE"
    ;;
  *)
    fail 5 "estado de job no esperado: $STATUS_CODE (rc_run=$RUN_RC); revise $JOBINFO_POST"
    ;;
esac
