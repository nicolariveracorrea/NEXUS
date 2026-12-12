#!/usr/bin/env bash
# ---------------------------------------------------------------------------
# NEXUS / ODI scenario & load plan launcher
#
# Wrapper de linea de comandos para startscen.sh / startloadplan.sh de ODI
# 12c/21c. No hardcodea credenciales. Pensado para CI, cron o ejecucion manual.
#
# Uso: ./run_scenario.sh --help
#
# Codigos de salida:
#   0  exito
#   2  error de uso / argumentos
#   3  configuracion o dependencia faltante
#   4  ODI devolvio error (ver log)
#   5  timeout del wrapper
#   130 interrumpido por senal
# ---------------------------------------------------------------------------
set -Eeuo pipefail
IFS=$'\n\t'

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
DEFAULT_LOG_DIR="$(cd "$SCRIPT_DIR/.." && pwd)/logs"

TYPE="scenario"
NAME=""
VERSION=""
CONTEXT="${ODI_CONTEXT:-DEV}"
AGENT_URL="${ODI_AGENT_URL:-}"
LOCAL_AGENT_NAME="${ODI_LOCAL_AGENT_NAME:-}"
SESSION_NAME="${ODI_SESSION_NAME:-}"
KEYWORDS="${ODI_KEYWORDS:-}"
LOG_LEVEL="5"
TIMEOUT="0"
DRY_RUN=0
ASYNC=0
INLINE_CREDENTIALS=1
if [[ "${ODI_NO_INLINE_CREDENTIALS:-0}" == "1" ]]; then
  INLINE_CREDENTIALS=0
fi
VARS=()

usage() {
  cat <<'EOF'
Uso:
  run_scenario.sh --type scenario  --name ESCENARIO --version 001 [opciones]
  run_scenario.sh --type loadplan  --name LOAD_PLAN [opciones]

Obligatorias:
  --type scenario|loadplan     Tipo de objeto (default: scenario)
  --name NOMBRE                Nombre del escenario o load plan
  --version VERSION            Version del escenario (solo --type scenario)
  --context CODIGO             Contexto ODI (default: ODI_CONTEXT o DEV)

Agente:
  --agent-url URL              URL del agente; tambien ODI_AGENT_URL.
                               En loadplan es obligatoria (startloadplan.sh).
  --local-agent-name NOMBRE    Etiqueta -NAME de startscen.sh. Solo scenario;
                               se ignora si se usa --agent-url. No es el
                               agente fisico; para eso usar --agent-url.
  --session-name NOMBRE        -SESSION_NAME (solo scenario)
  --keywords K1,K2             -KEYWORDS
  --log-level N                0..6 (default: 5)

Ejecucion:
  --var CLAVE=VALOR            Variable ODI (repetible). Sin '#'.
  --async                      -ASYNC=yes (solo scenario)
  --timeout SEGUNDOS           Timeout del wrapper (default: 0 = sin limite)
  --no-inline-credentials      No pasar -ODI_USER/-ODI_PASS; usar odiparams.sh
  --dry-run                    Imprime el comando y sale; no ejecuta ODI
  -h, --help                   Muestra esta ayuda

Variables de entorno:
  ODI_INSTANCE                 Ruta del agente ODI que contiene bin/ o agent/bin/
  ODI_USER                     Usuario ODI (no es usuario de base de datos)
  ODI_PASSWORD                 Password ODI en claro; se codifica con encode.sh
  ODI_ENCODED_PASSWORD         Password ODI ya codificado (tiene prioridad)
  ODI_AGENT_INSTANCE           Nombre de instancia para encode.sh -INSTANCE=...
  ODI_AGENT_URL                URL del agente
  ODI_CONTEXT                  Contexto por defecto
  ODI_LOG_DIR                  Directorio de logs (default: odi/logs)
  ODI_NO_INLINE_CREDENTIALS=1  Equivale a --no-inline-credentials

Codigos de salida:
  0 exito | 2 uso/argumentos | 3 configuracion/dependencia | 4 error ODI
  5 timeout | 130 interrumpido por senal

Ejemplos:
  ODI_INSTANCE=/u01/app/oracle/odi/agent \
  ODI_USER=SUPERVISOR ODI_PASSWORD='***' \
  ODI_AGENT_URL=http://odi-agent:20910/oraclediagent \
  ./run_scenario.sh --type loadplan --name LOAD_NEXUS_DAILY --context DEV \
    --var RUN_MODE=INCREMENTAL --var RUN_DATE=2026-12-12 \
    --var RUN_TOKEN=20261212T031500-7f3a --var DW_LOAD_IMPL=PACKAGE

  ./run_scenario.sh --type scenario --name MAP_CUSTOMER_CRM --version 001 \
    --agent-url "$ODI_AGENT_URL" --var RUN_ID=123 --var RUN_MODE=FULL

Notas:
  - startscen.sh acepta -NAME=<etiqueta local>; no es el agente remoto.
    Si se pasa -AGENT_URL, ODI ignora -NAME. El wrapper lo omite en ese caso.
  - startloadplan.sh no acepta version, -NAME ni -ASYNC; solo contexto,
    -AGENT_URL, -KEYWORDS y variables.
  - Las credenciales de base de datos no son ODI_USER/ODI_PASSWORD; viven en
    la topologia/repositorio de ODI.
  - Si encode.sh de la version instalada no acepta la password como argumento,
    usar ODI_ENCODED_PASSWORD (recomendado en produccion).
  - La sintaxis exacta depende de la version de ODI. Verificar --help del
    startscen.sh/startloadplan.sh instalado.
  - startloadplan.sh puede volver al lanzar el run, no al terminarlo. El exit
    code del wrapper es el del lanzamiento; consultar ETL_RUN/Operator para el
    resultado final. Para espera sincrona usar OdiStartLoadPlan -SYNC=yes.
EOF
}

die() {
  local message="$1"
  local code="${2:-3}"
  printf 'ERROR: %s\n' "$message" >&2
  exit "$code"
}

need_value() {
  local option="$1"
  local value="${2:-}"
  [[ -n "$value" ]] || die "$option requiere un valor" 2
}

# ---------------------------------------------------------------------------
# Parseo
# ---------------------------------------------------------------------------
while (( $# > 0 )); do
  case "$1" in
    --type)
      need_value "$1" "${2:-}"; TYPE="$2"; shift 2 ;;
    --name)
      need_value "$1" "${2:-}"; NAME="$2"; shift 2 ;;
    --version)
      need_value "$1" "${2:-}"; VERSION="$2"; shift 2 ;;
    --context)
      need_value "$1" "${2:-}"; CONTEXT="$2"; shift 2 ;;
    --agent-url)
      need_value "$1" "${2:-}"; AGENT_URL="$2"; shift 2 ;;
    --local-agent-name)
      need_value "$1" "${2:-}"; LOCAL_AGENT_NAME="$2"; shift 2 ;;
    --session-name)
      need_value "$1" "${2:-}"; SESSION_NAME="$2"; shift 2 ;;
    --keywords)
      need_value "$1" "${2:-}"; KEYWORDS="$2"; shift 2 ;;
    --log-level)
      need_value "$1" "${2:-}"; LOG_LEVEL="$2"; shift 2 ;;
    --var)
      need_value "$1" "${2:-}"; VARS+=("$2"); shift 2 ;;
    --timeout)
      need_value "$1" "${2:-}"; TIMEOUT="$2"; shift 2 ;;
    --async)
      ASYNC=1; shift ;;
    --no-inline-credentials)
      INLINE_CREDENTIALS=0; shift ;;
    --dry-run)
      DRY_RUN=1; shift ;;
    -h|--help)
      usage; exit 0 ;;
    *)
      die "argumento desconocido: $1" 2 ;;
  esac
done

[[ "$TYPE" == "scenario" || "$TYPE" == "loadplan" ]] \
  || die "--type debe ser scenario o loadplan" 2
[[ -n "$NAME" ]] || die "falta --name" 2
[[ "$LOG_LEVEL" =~ ^[0-6]$ ]] || die "--log-level debe ser 0..6" 2
[[ "$TIMEOUT" =~ ^[0-9]+$ ]] || die "--timeout debe ser un entero >= 0" 2
[[ -n "$CONTEXT" ]] || die "--context no puede estar vacio" 2

if [[ "$TYPE" == "scenario" ]]; then
  [[ -n "$VERSION" ]] || die "--version es obligatoria para --type scenario" 2
elif [[ -n "$VERSION" ]]; then
  die "--version no aplica a --type loadplan (startloadplan.sh no acepta version)" 2
fi

if [[ "$TYPE" == "loadplan" ]]; then
  [[ -z "$LOCAL_AGENT_NAME" ]] \
    || die "-NAME/--local-agent-name no aplica a startloadplan.sh" 2
  [[ -z "$SESSION_NAME" ]] \
    || die "--session-name no aplica a startloadplan.sh" 2
  [[ "$ASYNC" -eq 0 ]] \
    || die "--async no aplica a startloadplan.sh" 2
  [[ -n "$AGENT_URL" ]] \
    || die "startloadplan.sh requiere --agent-url u ODI_AGENT_URL" 3
fi

# Validar variables: sin #, con forma PROYECTO.VAR=valor o VAR=valor.
for var in "${VARS[@]}"; do
  [[ "$var" == *#* ]] && die "las variables ODI no llevan '#': $var" 2
  [[ "$var" =~ ^[A-Za-z][A-Za-z0-9_.]*=.*$ ]] \
    || die "variable ODI invalida (usar CLAVE=VALOR): $var" 2
done

# El binario y el bin dir se resuelven tambien en dry-run, si es posible.
ODI_INSTANCE="${ODI_INSTANCE:-}"
BIN_DIR=""
if [[ -n "$ODI_INSTANCE" ]]; then
  required_bin="startscen.sh"
  if [[ "$TYPE" == "loadplan" ]]; then
    required_bin="startloadplan.sh"
  fi
  for candidate in "$ODI_INSTANCE/bin" "$ODI_INSTANCE/agent/bin"; do
    if [[ -x "$candidate/$required_bin" ]]; then
      BIN_DIR="$candidate"
      break
    fi
  done
fi
if [[ -z "$BIN_DIR" ]]; then
  # Ruta de conveniencia solo para el mensaje/dry-run. En ejecucion real el
  # binario debe existir; si no, se falla mas abajo con un mensaje claro.
  if [[ -n "$ODI_INSTANCE" && "$ODI_INSTANCE" == */agent ]]; then
    BIN_DIR="$ODI_INSTANCE/bin"
  elif [[ -n "$ODI_INSTANCE" ]]; then
    BIN_DIR="$ODI_INSTANCE/agent/bin"
  else
    BIN_DIR="<ODI_INSTANCE>/agent/bin"
  fi
fi

# ---------------------------------------------------------------------------
# Credenciales
# ---------------------------------------------------------------------------
ODI_USER="${ODI_USER:-}"
PASS_ENC=""

encode_password() {
  local encode_bin=""
  local candidate
  for candidate in \
      "$BIN_DIR/encode.sh" \
      "${ODI_INSTANCE:-}/bin/encode.sh" \
      "${ODI_INSTANCE:-}/agent/bin/encode.sh"; do
    if [[ -n "$candidate" && -x "$candidate" ]]; then
      encode_bin="$candidate"
      break
    fi
  done
  [[ -n "$encode_bin" ]] \
    || die "no se encontro encode.sh; usar ODI_ENCODED_PASSWORD o --no-inline-credentials" 3

  local -a encode_args=()
  if [[ -n "${ODI_AGENT_INSTANCE:-}" ]]; then
    encode_args+=("-INSTANCE=$ODI_AGENT_INSTANCE")
  fi

  local encoded
  encoded="$("$encode_bin" "${encode_args[@]}" "$ODI_PASSWORD" 2>/dev/null \
    | awk 'NF { line=$0 } END { print line }')" \
    || die "encode.sh fallo al codificar ODI_PASSWORD" 3
  [[ -n "$encoded" ]] \
    || die "encode.sh no devolvio un password codificado" 3
  printf '%s' "$encoded"
}

if [[ "$DRY_RUN" -eq 0 ]]; then
  [[ -n "$ODI_INSTANCE" ]] || die "falta ODI_INSTANCE" 3
  if [[ "$TYPE" == "scenario" ]]; then
    [[ -x "$BIN_DIR/startscen.sh" ]] || die "no existe $BIN_DIR/startscen.sh" 3
  else
    [[ -x "$BIN_DIR/startloadplan.sh" ]] || die "no existe $BIN_DIR/startloadplan.sh" 3
  fi
  command -v tee >/dev/null 2>&1 || die "falta tee" 3
  if [[ "$TIMEOUT" -gt 0 ]]; then
    command -v timeout >/dev/null 2>&1 || die "falta timeout" 3
  fi

  if [[ "$INLINE_CREDENTIALS" -eq 1 ]]; then
    [[ -n "$ODI_USER" ]] || die "falta ODI_USER" 3
    if [[ -n "${ODI_ENCODED_PASSWORD:-}" ]]; then
      PASS_ENC="$ODI_ENCODED_PASSWORD"
    elif [[ -n "${ODI_PASSWORD:-}" ]]; then
      PASS_ENC="$(encode_password)"
    else
      die "faltan ODI_PASSWORD u ODI_ENCODED_PASSWORD (o usar --no-inline-credentials)" 3
    fi
  fi
fi

# ---------------------------------------------------------------------------
# Construccion del comando
# ---------------------------------------------------------------------------
CMD=()

if [[ "$TYPE" == "scenario" ]]; then
  CMD=("$BIN_DIR/startscen.sh" "$NAME" "$VERSION" "$CONTEXT" "$LOG_LEVEL")
  if [[ -n "$AGENT_URL" ]]; then
    CMD+=("-AGENT_URL=$AGENT_URL")
  fi
  if [[ "$ASYNC" -eq 1 ]]; then
    CMD+=("-ASYNC=yes")
  fi
  if [[ -n "$LOCAL_AGENT_NAME" && -z "$AGENT_URL" ]]; then
    CMD+=("-NAME=$LOCAL_AGENT_NAME")
  fi
  if [[ -n "$SESSION_NAME" ]]; then
    CMD+=("-SESSION_NAME=$SESSION_NAME")
  fi
else
  CMD=("$BIN_DIR/startloadplan.sh" "$NAME" "$CONTEXT" "$LOG_LEVEL" "-AGENT_URL=$AGENT_URL")
fi

if [[ -n "$KEYWORDS" ]]; then
  CMD+=("-KEYWORDS=$KEYWORDS")
fi
if [[ "$INLINE_CREDENTIALS" -eq 1 ]]; then
  if [[ "$DRY_RUN" -eq 1 ]]; then
    CMD+=("-ODI_USER=${ODI_USER:-<ODI_USER>}" "-ODI_PASS=***")
  else
    CMD+=("-ODI_USER=$ODI_USER" "-ODI_PASS=$PASS_ENC")
  fi
fi
if (( ${#VARS[@]} > 0 )); then
  CMD+=("${VARS[@]}")
fi

if [[ "$DRY_RUN" -eq 1 ]]; then
  printf 'DRY-RUN: '
  printf '%q ' "${CMD[@]}"
  printf '\n'
  printf 'Tipo: %s | Nombre: %s | Contexto: %s | Agente: %s\n' \
    "$TYPE" "$NAME" "$CONTEXT" "${AGENT_URL:-<local>}"
  if [[ "$TYPE" == "scenario" && -n "$AGENT_URL" && -n "$LOCAL_AGENT_NAME" ]]; then
    printf 'Aviso: -NAME se omite porque se usa -AGENT_URL.\n'
  fi
  printf 'No se ejecuto ODI (dry-run).\n'
  exit 0
fi

# ---------------------------------------------------------------------------
# Log y ejecucion
# ---------------------------------------------------------------------------
LOG_DIR="${ODI_LOG_DIR:-$DEFAULT_LOG_DIR}"
mkdir -p "$LOG_DIR" || die "no se pudo crear el directorio de logs: $LOG_DIR" 3
SAFE_NAME="${NAME//[^A-Za-z0-9_.-]/_}"
LOG_FILE="$LOG_DIR/odi_${TYPE}_${SAFE_NAME}_$(date '+%Y%m%d_%H%M%S')_$$.log"

# Desde aqui todo va al log y a stdout.
exec > >(tee -a "$LOG_FILE") 2>&1

log() {
  printf '[%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$*"
}

on_signal() {
  log "Interrumpido por senal; revisar la sesion ODI en Operator antes de reintentar."
  exit 130
}
trap on_signal INT TERM

log "Tipo        : $TYPE"
log "Nombre      : $NAME"
if [[ "$TYPE" == "scenario" ]]; then
  log "Version     : $VERSION"
fi
log "Contexto    : $CONTEXT"
log "Agente      : ${AGENT_URL:-<local>}"
log "ODI_USER    : ${ODI_USER:-<odiparams>}"
log "Log         : $LOG_FILE"
log "Comando     : ${CMD[0]} (${#CMD[@]} argumentos)"
if [[ "$TYPE" == "scenario" && -n "$AGENT_URL" ]]; then
  log "Nota        : -NAME (si se paso) se omite con -AGENT_URL."
fi

RC=0
set +e
if [[ "$TIMEOUT" -gt 0 ]]; then
  log "Timeout     : ${TIMEOUT}s"
  timeout --signal=TERM "${TIMEOUT}s" "${CMD[@]}"
  RC=$?
else
  "${CMD[@]}"
  RC=$?
fi
set -e

log "Exit code ODI/wrapper: $RC"

case "$RC" in
  0)
    log "OK"
    exit 0
    ;;
  124)
    log "TIMEOUT: el comando no termino en ${TIMEOUT}s. La sesion ODI puede seguir corriendo."
    exit 5
    ;;
  126|127)
    log "ERROR: comando no ejecutable o no encontrado."
    exit 3
    ;;
  130)
    log "Interrumpido."
    exit 130
    ;;
  *)
    log "ERROR: ODI devolvio $RC. Revisar el log y Operator."
    exit 4
    ;;
esac
