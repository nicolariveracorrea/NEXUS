# `dsjob_run_nexus.sh` · operación

Este directorio contiene el wrapper Bash para ejecutar `JSQ_NEXUS_DAILY` con `dsjob` en un entorno **IBM InfoSphere Information Server / DataStage 11.7+** licenciado.

> **No hay servidor DataStage en este repositorio.** El script está revisado con `bash -n`, pero **no se ejecutó** contra un dominio/proyecto real. No prometa que funciona sin Information Server, jobs compilados, conexiones y licencias.

## 1. Qué hace y qué no hace

**Hace:**

- Valida `DS_PROJECT`, la conexión (`DS_AUTHFILE` o `DS_DOMAIN`/`DS_SERVER`/`DS_USER`), `RUN_ID`, `RUN_MODE`, `RUN_DATE` y los watermarks.
- Construye `dsjob -run -mode NORMAL -wait -param ... <proyecto> JSQ_NEXUS_DAILY`.
- Opcionalmente hace `dsjob -run -mode RESET -wait` antes (`--reset`).
- Captura `dsjob -jobinfo` antes/después, `-logsum` y `-logdetail` en archivos.
- Interpreta `Job Status` (`1`/`2` OK, `3`/`4` fallo/abort) y retorna un código de salida claro.
- Soporta `--dry-run` para imprimir el comando sin ejecutarlo.

**No hace:**

- No se conecta a Oracle/MySQL/PostgreSQL.
- No crea la fila `NEXUS_CTL.ETL_RUN`; recibe un `RUN_ID` ya creado.
- No lee `.env`, no contiene passwords, no usa `eval`.
- No reemplaza a Director ni a la evidencia de ejecución.

## 2. Requisitos

- `dsjob` en `PATH` (cargue `dsenv` o el entorno del engine).
- Proyecto DataStage con `JSQ_NEXUS_DAILY` y los jobs hijos **compilados**.
- Conexiones `CONN_ORACLE_NEXUS`, `CONN_MYSQL_CRM`, `CONN_POSTGRES_ERP` configuradas.
- `RUN_ID` creado en `NEXUS_CTL.ETL_RUN` con `PKG_ETL_AUDIT.START_RUN`.
- Un **authfile** de `dsjob` para ejecución desatendida, o credenciales en el credential cache para modo interactivo.
- Permiso de lectura del authfile solo para el usuario de operación (`chmod 600`).

## 3. Crear el `RUN_ID`

El script no crea la corrida. Use SQL*Plus con autenticación externa/wallet (sin password en el comando):

```sql
SET HEADING OFF FEEDBACK OFF
SELECT NEXUS_CTL.PKG_ETL_AUDIT.START_RUN(
         'NEXUS_DAILY',
         'FULL',                 -- o 'INCREMENTAL'
         'datastage-manual',
         'ds-engine-01',
         '0',
         '')
  FROM DUAL;
EXIT
```

Guarde el número como `RUN_ID`. El `RUN_MODE` debe coincidir con el que pasará al script; `JOB_UTL_PREFLIGHT` lo verifica.

## 4. Variables de entorno

| Variable | Obligatoria | Default | Descripción |
|---|---|---|---|
| `DS_PROJECT` | Sí | — | Proyecto DataStage (ej. `NEXUS_DS`) |
| `DS_AUTHFILE` | Una de dos | — | Authfile de `dsjob`; si está definido, se usa en lugar de dominio/usuario |
| `DS_DOMAIN` | Modo dominio | — | Dominio `host:puerto` (ej. `iis-host:9445`) |
| `DS_SERVER` | Modo dominio | — | Servidor/engine DataStage |
| `DS_USER` | Modo dominio | — | Usuario DataStage; sin password en argumentos |
| `DS_JOB` | No | `JSQ_NEXUS_DAILY` | Job/secuencia a ejecutar |
| `DS_LOG_DIR` | No | `logs/datastage` | Directorio de logs |
| `DS_POS_DIR` | No | `/nexus/data/pos` | Path del engine para construir el patrón POS |
| `DS_TIMEOUT_SEC` | No | `0` | Timeout de `dsjob`; `0` = sin timeout |

Modos de conexión:

- **Authfile (recomendado para automatización):**
  ```bash
  export DS_PROJECT="NEXUS_DS"
  export DS_AUTHFILE="$HOME/.dsjob/nexus.auth"
  ```
  El authfile contiene dominio/servidor/usuario/password cifrados por la herramienta. El script no lo lee; solo lo pasa a `dsjob`. `DS_DOMAIN`/`DS_SERVER`/`DS_USER` se ignoran si `DS_AUTHFILE` está definido.

- **Dominio (interactivo o credential cache):**
  ```bash
  export DS_PROJECT="NEXUS_DS"
  export DS_DOMAIN="iis-host:9445"
  export DS_SERVER="ds-engine-01"
  export DS_USER="etl_nexus"
  ```
  No hay opción de password en el script. `dsjob` usará su cache o pedirá la credencial; para cron/scheduler use authfile.

## 5. Ejemplos

### 5.1 Ayuda

```bash
datastage/scripts/dsjob_run_nexus.sh --help
```

### 5.2 Dry-run full

```bash
DS_PROJECT="NEXUS_DS" \
DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 42 --mode FULL --run-date 2026-12-12 --dry-run
```

Salida esperada (resumida):

```text
NEXUS DataStage runner v1.0.0
...
DRY-RUN: no se ejecutó dsjob. Comando previsto:
  dsjob -authfile '<authfile>' -run -mode NORMAL -wait \
    -param RUN_ID=42 -param RUN_MODE=FULL ... NEXUS_DS JSQ_NEXUS_DAILY
DRY-RUN OK
```

### 5.3 Full real

```bash
DS_PROJECT="NEXUS_DS" \
DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 42 --mode FULL --run-date 2026-12-12
```

### 5.4 Incremental con watermarks

Lea los watermarks de `NEXUS_CTL.VW_WATERMARKS` y pásalos como opciones. Si omite uno, el script usa `1970-01-01 00:00:00` y esa entidad se extrae completa; no es un incremental silencioso.

```bash
DS_PROJECT="NEXUS_DS" \
DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 43 --mode INCREMENTAL --run-date 2026-12-12 \
  --wm-crm "2026-12-11 23:59:59" \
  --wm-product "2026-12-11 23:59:59" \
  --wm-store "2026-12-11 23:59:59" \
  --wm-order "2026-12-11 23:59:59" \
  --wm-order-line "2026-12-11 23:59:59"
```

### 5.5 POS de una fecha concreta

```bash
DS_PROJECT="NEXUS_DS" DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 44 --mode INCREMENTAL --run-date 2026-12-11 \
  --pos-file-pattern "/nexus/data/pos/sales_pos_2026-12-11.csv"
```

### 5.6 Omitir POS o prune

```bash
... --skip-pos
... --skip-prune
```

`--skip-pos` pasa `SKIP_POS=1`; la secuencia no ejecuta `JOB_LD_SALES_LEGACY`. `--skip-prune` pasa `SKIP_PRUNE=1`; no se trunca staging.

### 5.7 Reintento de una corrida fallida

```bash
DS_PROJECT="NEXUS_DS" DS_AUTHFILE="$HOME/.dsjob/nexus.auth" \
datastage/scripts/dsjob_run_nexus.sh \
  --run-id 43 --mode INCREMENTAL --run-date 2026-12-12 \
  --wm-crm "2026-12-11 23:59:59" \
  --wm-product "2026-12-11 23:59:59" \
  --wm-store "2026-12-11 23:59:59" \
  --wm-order "2026-12-11 23:59:59" \
  --wm-order-line "2026-12-11 23:59:59" \
  --reset
```

Use el **mismo** `RUN_ID` y los **mismos** watermarks de la corrida original. No invente un `RUN_ID` nuevo; perdería la trazabilidad. `--reset` ejecuta `dsjob -run -mode RESET -wait` antes de `NORMAL`; úselo solo si el estado del job lo requiere (`DSJE_BADSTATE`).

### 5.8 Parámetro adicional

```bash
... --param OTRO_PARAM=valor
```

El script rechaza duplicados de los parámetros que ya construye (`RUN_ID`, `RUN_MODE`, etc.). Use `--param` solo para parámetros extra que agregue al job.

## 6. Opciones

| Opción | Efecto |
|---|---|
| `--run-id N` | `RUN_ID` (entero > 0) |
| `--mode FULL\|INCREMENTAL` | `RUN_MODE` |
| `--run-date YYYY-MM-DD` (`--date`) | `RUN_DATE` |
| `--wm-crm TS` | `WM_CRM` (`YYYY-MM-DD HH:MM:SS`) |
| `--wm-product TS` | `WM_PRODUCT` |
| `--wm-store TS` | `WM_STORE` |
| `--wm-order TS` | `WM_ORDER` |
| `--wm-order-line TS` | `WM_ORDER_LINE` |
| `--pos-file-pattern PATH` | `POS_FILE_PATTERN` |
| `--skip-pos` | `SKIP_POS=1` |
| `--skip-prune` | `SKIP_PRUNE=1` |
| `--param N=V` | Parámetro extra (repetible) |
| `--project NOMBRE` | Sobrescribe `DS_PROJECT` |
| `--domain VALOR` | Sobrescribe `DS_DOMAIN` |
| `--server VALOR` | Sobrescribe `DS_SERVER` |
| `--user VALOR` | Sobrescribe `DS_USER` |
| `--authfile RUTA` | Sobrescribe `DS_AUTHFILE` |
| `--job NOMBRE` | Sobrescribe `DS_JOB` |
| `--log-dir DIR` | Sobrescribe `DS_LOG_DIR` |
| `--timeout SEG` | Timeout; `0` = sin timeout |
| `--reset` | Reset antes de la ejecución normal |
| `--dry-run` | Imprime el comando y no ejecuta |
| `-h`, `--help` | Ayuda |

## 7. Logs

El script crea, en `DS_LOG_DIR`:

```text
dsjob_<RUN_ID>_<YYYYmmdd_HHMMSS>_<PID>.log   # resumen + salida de dsjob
jobinfo_before_<RUN_ID>_<STAMP>.txt          # estado previo
jobinfo_after_<RUN_ID>_<STAMP>.txt           # estado posterior
logsum_<RUN_ID>_<STAMP>.txt                  # resumen del log de DataStage
logdetail_<RUN_ID>_<STAMP>.txt               # log detallado
```

Cómo leerlos:

1. **`dsjob_*.log`**: parámetros, comando, salida de `-wait`, resumen final. Busque `Job Status`, `RUN FAILED`, `ABORTED`, `DSJE_`.
2. **`jobinfo_after_*.txt`**: estado y hora. Ejemplo:
   ```text
   Job Status : RUN OK (1)
   ```
   `1` = OK, `2` = warnings, `3` = failed, `4` = aborted. El script trata `1/2` como éxito y `3/4` como fallo.
3. **`logsum_*.txt`**: resumen de errores/warnings del job. Útil para ver el primer error.
4. **`logdetail_*.txt`**: detalle por stage/link; puede ser grande. Busque el nombre del stage, `REJECT`, `SQLSTATE`, `ORA-`, `ODBC`, `DSJE_`.
5. **Director**: la vista de la secuencia muestra la actividad fallida y el estado de cada job hijo. Es la evidencia visual que complementa los logs.

Si el job falla, no borre los logs ni “recorte” el error: guarde el archivo completo y explique la causa/corrección. Un fallo documentado es evidencia válida.

## 8. Códigos de salida

| Código | Significado | Acción |
|---|---|---|
| `0` | Secuencia OK (status 1; status 2 se trata como OK con warning) | Continuar; capturar evidencia |
| `1` | Error de uso/configuración local | Corregir variables/argumentos; no se ejecutó nada |
| `2` | Job fallido/abortado (status 3/4) | Revisar `logdetail`, Director y `NEXUS_CTL`; corregir y reintentar |
| `3` | Error de invocación/conexión de `dsjob` | Revisar `DS_PROJECT`, dominio/servidor, authfile, `dsenv`, job compilado |
| `4` | Timeout | Revisar duración; aumentar `--timeout` o investigar bloqueo |
| `5` | Estado de job desconocido | Revisar `jobinfo_after`; puede ser un job nunca ejecutado o una salida inesperada |
| `130` | Interrumpido por señal | Revisar estado en Director; cerrar la corrida con `JOB_UTL_FAIL_RUN` si aplica |

## 9. Troubleshooting

### `dsjob: command not found`

Cargue el entorno del engine:

```bash
. /opt/IBM/InformationServer/Server/DSEngine/dsenv
command -v dsjob
```

La ruta exacta varía por instalación. No invente una ruta; use la de su sitio.

### `DSJE_BADSTATE`

El job está en un estado que no permite `NORMAL` (por ejemplo, fallido/abortado). Use `--reset` o:

```bash
dsjob -domain "$DS_DOMAIN" -server "$DS_SERVER" -user "$DS_USER" \
  -run -mode RESET -wait "$DS_PROJECT" JSQ_NEXUS_DAILY
```

### Error de autenticación/dominio

- Verifique `DS_AUTHFILE` (`chmod 600`, propietario correcto).
- Verifique `DS_DOMAIN`/`DS_SERVER`/`DS_USER`.
- Pruebe `dsjob -jobinfo "$DS_PROJECT" JSQ_NEXUS_DAILY` manualmente.
- No agregue `-password` al script ni a la línea de comandos: queda en el historial/procesos.

### `Job Status : NOT RUNNING (99)` o `0`

El job nunca se ejecutó o el `-wait` no llegó a un estado final. Revise `jobinfo_after`, `logsum` y Director. El script no lo considera éxito.

### Job compilado pero parámetro desconocido

DataStage falla si pasa un `-param` que el job no declara. Verifique el parameter set `PS_NEXUS_DAILY` y el mapeo de la secuencia. El script no puede saber qué parámetros declara el job; `--dry-run` muestra lo que se envía.

### Timeout

Si `--timeout` es > 0 y `dsjob` no termina, el script retorna `4`. El job puede seguir corriendo en el engine; revise Director y use `dsjob -stop` si es necesario. No relance en paralelo.

## 10. Seguridad

- El script no contiene credenciales ni las imprime.
- `DS_AUTHFILE` se pasa como ruta; su contenido no se lee.
- No use `DS_PASSWORD` ni `-password` en argumentos.
- Los logs pueden contener nombres de usuario, dominios, SQL y datos; trátelos como evidencia sensible. No los suba con credenciales ni PII.
- El script usa `umask 027`; ajuste los permisos del directorio de logs según su política.

## 11. Estado de verificación

- `bash -n` sobre `dsjob_run_nexus.sh`: sintaxis válida.
- Pruebas locales de `--help`, validaciones y `--dry-run` con un authfile ficticio: no invocan `dsjob`.
- **No ejecutado** contra un dominio/proyecto DataStage real. No hay logs de `dsjob`, capturas de Director ni resultados de jobs en este repo.
- La primera ejecución real debe seguir `../evidence-checklist.md` y guardar logs, estados y consultas Oracle.
