# Checklist de evidencias — NEXUS / ODI

Este documento define qué evidencias son verificables para demostrar que la capa ODI de NEXUS fue construida y ejecutada de verdad, y qué **no** sirve como evidencia. Está pensado para una entrevista técnica, una auditoría o un repositorio de portafolio.

> **Estado actual:** no se generó ninguna evidencia de ejecución ODI. El entorno del agente no tiene licencia, instalación ni agente ODI. Los artefactos de `odi/` son diseño revisado estáticamente y el script Bash fue validado con `bash -n`. Este checklist es la plantilla para producir evidencias reales cuando exista una instalación con licencia.

---

## 1. Principio

Una evidencia sirve si permite que otra persona reproduzca el resultado sin confiar en la palabra de quien la produjo. Debe incluir:

1. **Qué** se ejecutó (objeto, versión, contexto, variables).
2. **Dónde** (host, agente, repositorio ODI, base de datos, esquema).
3. **Cuándo** (timestamp con zona horaria).
4. **Resultado** (estado, session ID, conteos, errores).
5. **Prueba de integridad** (hash del archivo, commit, log sin ediciones).

Una captura de pantalla sin session ID ni timestamp no es evidencia suficiente. Un XML exportado sin ejecución demuestra diseño, no ejecución.

---

## 2. Estructura sugerida del directorio de evidencias

No crear esta estructura en el repositorio si contiene datos sensibles. Guardar fuera del repo o en una carpeta ignorada:

```text
nexus-odi-evidence/
└── 2026-12-12_run_000123/
    ├── README.md                  # resumen del run, quién, cuándo, qué
    ├── environment/
    │   ├── odi_version.txt
    │   ├── agent_version.txt
    │   ├── db_versions.txt
    │   ├── jdbc_drivers.txt
    │   └── os_host.txt
    ├── topology/
    │   ├── data_servers_export.xml
    │   ├── contexts_export.xml
    │   ├── connection_tests.txt
    │   └── screenshots/
    ├── models/
    │   ├── NEXUS_CRM_model.xml
    │   ├── NEXUS_ERP_model.xml
    │   ├── NEXUS_STG_model.xml
    │   ├── NEXUS_DW_model.xml
    │   └── reverse_engineering_notes.md
    ├── mappings/
    │   ├── MAP_CUSTOMER_CRM.xml
    │   ├── ... (un XML por mapping)
    │   ├── generated_code/
    │   └── test_outputs/
    ├── load_plan/
    │   ├── LOAD_NEXUS_DAILY.xml
    │   ├── operator_run.png
    │   ├── operator_steps.png
    │   └── session_logs/
    ├── oracle/
    │   ├── runs.sql.out
    │   ├── steps.sql.out
    │   ├── dq.sql.out
    │   ├── watermarks.sql.out
    │   ├── file_registry.sql.out
    │   ├── counts.sql.out
    │   ├── reconciliation.sql.out
    │   └── scd2_invariants.sql.out
    ├── source/
    │   ├── mysql_counts.txt
    │   ├── postgres_counts.txt
    │   └── pos_files.txt
    ├── files/
    │   ├── SHA256SUMS
    │   └── manifest.txt
    └── hashes.txt
```

El nombre `2026-12-12_run_000123` es un ejemplo; usar la fecha real y el `RUN_ID` real. No inventar IDs.

---

## 3. Evidencias por artefacto

### 3.1 Entorno y licencia

| Evidencia | Cómo obtenerla | Qué demuestra |
|---|---|---|
| Versión de ODI Studio | `Help > About` o `opatch lspatches` en el Oracle Home de ODI; guardar texto/fecha | Versión exacta (12c/21c) |
| Versión del agente | `$ODI_INSTANCE/bin/agent.sh -version` o el log de arranque; o `OdiPingAgent -AGENT_NAME=...` | Agente real, no sólo Studio |
| Repositorio master/work | Captura de Topology > Repositories o export; ocultar credenciales | Repositorio conectado |
| Base de datos Oracle | `SELECT * FROM PRODUCT_COMPONENT_VERSION;` y `SELECT * FROM V$VERSION;` (si hay privilegio) | Versión 23ai/19c real |
| MySQL/PostgreSQL | `SELECT VERSION();` / `SHOW server_version;` | Versiones 8.4/16 |
| Drivers JDBC | Lista de jars en `userlib`/`drivers` y versión de cada uno | Conectividad reproducible |
| SO/host/zona | `hostname`, `uname -a`, `date -u`, `timedatectl` | Contexto de ejecución |

No incluir `ODI_PASSWORD`, `ODI_MASTER_PASSWORD`, `NEXUS_ODI` password ni cadenas de conexión con password. Enmascarar.

### 3.2 Topología

| Evidencia | Cómo obtenerla | Qué demuestra |
|---|---|---|
| Data servers | Export XML de `SnpConnect` o captura de Topology; `OdiExportObject -CLASS_NAME=SnpConnect -I_OBJECT=<id> ...` | Los cuatro data servers existen |
| Physical/logical schemas | Capturas o export de `SnpPschema`/`SnpLschema`; prueba de resolución por contexto | Los esquemas están mapeados |
| Contextos | Captura de `SnpContext` con `DEV/TEST/PROD` | El contexto no es hardcodeado |
| Agente | Captura de `NEXUS_ODI_AGENT` y su URL; `OdiPingAgent` | El agente responde |
| Test de conexión | Captura del resultado “Test Connection” desde el agente, con timestamp | No es sólo una URL en un documento |
| Test File | `ls`/`head` del archivo POS en el host del agente + lectura desde ODI | El agente ve el archivo |
| Grants | `sqlplus` mostrando `USER_TAB_PRIVS` para `NEXUS_ODI` | El work schema tiene permisos |

Comando de export de topología (verificar clase/ID y `-INSTANCE` en la versión; `-INSTANCE` es el nombre del agente/instancia, no la ruta):

```bash
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiExportObject \
  -CLASS_NAME=SnpConnect \
  -I_OBJECT=<object_id> \
  -FILE_NAME=/evidencias/topology/data_servers.xml \
  -FORCE_OVERWRITE=yes \
  -RECURSIVE_EXPORT=yes
```

La clase `SnpConnect` es la de data server según la tabla de clases de `OdiExportObject`; el ID es el Global ID que muestra Studio. Si la versión usa otro nombre, exportar desde Studio y documentar el método.

### 3.3 Modelos y reverse engineering

| Evidencia | Cómo obtenerla | Qué demuestra |
|---|---|---|
| Export del proyecto/modelo | `OdiExportObject -CLASS_NAME=SnpProject -I_OBJECT=<project_id> ...` o `SnpModel` | Modelos reales |
| Captura de reverse engineering | Pantalla con las tablas seleccionadas y el resultado | Se ejecutó el reverse |
| Conteo de columnas | `SELECT COUNT(*) FROM ALL_TAB_COLUMNS WHERE OWNER='NEXUS_STG' AND TABLE_NAME='S_CUSTOMER';` = 14 | Columnas reales |
| Datastores | Captura de `S_CUSTOMER` con 14 columnas y clave lógica | No es un diagrama inventado |
| File model | Captura del datastore POS con 9 columnas y delimitador `|` | El archivo se puede leer |

No basta con un diagrama entidad-relación dibujado a mano. El XML exportado y el reverse ejecutado son la evidencia.

### 3.4 Mappings

| Evidencia | Cómo obtenerla | Qué demuestra |
|---|---|---|
| Export del mapping | `OdiExportObject -CLASS_NAME=SnpMapping -I_OBJECT=<mapping_id> -FILE_NAME=...` | El mapping existe con componentes |
| Código generado | En Studio: Run > Simulation (genera reporte sin ejecutar) o el log de la sesión con las tareas SQL | El mapping genera SQL/ELT |
| Sesión ejecutada | Operator: session ID, estado, filas, inicio/fin | Se ejecutó de verdad |
| Log de sesión | `OdiExportLog -EXPORT_TYPE=SESSION -NAME=<session_name> ...` o export desde Operator | Trazabilidad |
| Prueba de carga | SQL de conteo/reconciliación posterior | El resultado es correcto |
| Prueba negativa | Fila inválida → rechazo/DQ → run falla | El manejo de errores funciona |

La simulación **no** es ejecución: genera código y un reporte, pero no escribe datos. Sirve para revisar el SQL, no para demostrar carga.

### 3.5 Load plan

| Evidencia | Cómo obtenerla | Qué demuestra |
|---|---|---|
| Export del load plan | `OdiExportObject -CLASS_NAME=SnpLoadPlan -I_OBJECT=<id> ...` | Pasos, variables, excepciones |
| Operator: Load Plan Runs | Captura con instance ID, run count, estado, inicio/fin | Se ejecutó |
| Operator: Steps | Captura con cada paso y estado (Success/Error/Skipped) | El orden y las condiciones funcionaron |
| Sesiones hijas | Captura de las sesiones de mappings con session IDs | Cada mapping corrió |
| Log del agente | Archivo `agent.log`/`odi.log` con los mismos session IDs | Correlación |
| Reinicio | Captura de un run fallido + restart + estado final | Restartabilidad |
| Concurrencia | Intento de segundo run rechazado o en espera según configuración | Control de concurrencia |

### 3.6 Oracle: auditoría, DQ, watermarks y reconciliación

Guardar la salida completa de SQL*Plus, no sólo una captura. Usar:

```sql
SET PAGESIZE 500
SET LINESIZE 300
SET FEEDBACK OFF
SET TIMING ON
COLUMN ... FORMAT ...
```

Consultas mínimas:

```sql
-- 0. Contexto de la sesión
SELECT USER AS db_user, SYSTIMESTAMP AS ts FROM DUAL;

-- 1. Run
SELECT RUN_ID, RUN_UUID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, ROWS_LOADED, ERROR_MESSAGE
  FROM NEXUS_CTL.VW_RUNS
 ORDER BY RUN_ID DESC
 FETCH FIRST 10 ROWS ONLY;

-- 2. Pasos
SELECT STEP_ORDER, STEP_NAME, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id
 ORDER BY STEP_ORDER;

-- 3. DQ
SELECT RULE_CODE, ENTITY, SEVERITY, STATUS, RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS
  FROM NEXUS_CTL.VW_DQ_RESULTS
 WHERE RUN_ID = &run_id
 ORDER BY DQ_ID;

-- 4. Watermarks
SELECT SOURCE_SYSTEM, ENTITY, WATERMARK_VALUE, LAST_RUN_ID, UPDATED_AT
  FROM NEXUS_CTL.VW_WATERMARKS
 ORDER BY SOURCE_SYSTEM, ENTITY;

-- 5. Archivos POS
SELECT FILE_ID, SOURCE_SYSTEM, FILE_NAME, SHA256, SIZE_BYTES, ROW_COUNT, STATUS,
       REGISTERED_AT, LOADED_AT
  FROM NEXUS_CTL.VW_FILE_REGISTRY
 WHERE RUN_ID = &run_id
 ORDER BY FILE_ID;

-- 6. Staging
SELECT 'S_CUSTOMER' AS tabla, COUNT(*) AS filas FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID=&run_id
UNION ALL SELECT 'S_PRODUCT', COUNT(*) FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID=&run_id
UNION ALL SELECT 'S_STORE', COUNT(*) FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID=&run_id
UNION ALL SELECT 'S_ORDER', COUNT(*) FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID=&run_id
UNION ALL SELECT 'S_ORDER_LINE', COUNT(*) FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID=&run_id
UNION ALL SELECT 'S_POS_SALES', COUNT(*) FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID=&run_id;

-- 7. Dimensiones corrientes
SELECT 'DIM_CUSTOMER' AS dim, COUNT(*) AS current_rows
  FROM NEXUS_DW.DIM_CUSTOMER WHERE IS_CURRENT='Y'
UNION ALL SELECT 'DIM_PRODUCT', COUNT(*) FROM NEXUS_DW.DIM_PRODUCT WHERE IS_CURRENT='Y'
UNION ALL SELECT 'DIM_STORE', COUNT(*) FROM NEXUS_DW.DIM_STORE;

-- 8. Invariantes SCD2
SELECT CUSTOMER_ID, COUNT(*) AS current_versions
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE IS_CURRENT='Y'
 GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1;

SELECT COUNT(*) AS bad_dates
  FROM (SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_CUSTOMER
        UNION ALL
        SELECT VALID_FROM, VALID_TO FROM NEXUS_DW.DIM_PRODUCT)
 WHERE VALID_FROM > VALID_TO;

-- 9. Hecho y reconciliación
SELECT SOURCE_SYSTEM, COUNT(*) AS filas, SUM(NET_AMOUNT) AS neto
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM;

SELECT COUNT(*) AS unknown_keys
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
   AND (PRODUCT_KEY = -1 OR STORE_KEY = -1);

SELECT COUNT(*) AS duplicate_business_keys
  FROM (SELECT SOURCE_SYSTEM, SOURCE_DOC_ID
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID = &run_id
         GROUP BY SOURCE_SYSTEM, SOURCE_DOC_ID
        HAVING COUNT(*) > 1);

-- 10. Reconciliación por fuente (misma lógica de 90_verify_run.sql)
-- ERP staging net vs fact net
SELECT s.stg_net, f.fct_net, ABS(NVL(s.stg_net,0)-NVL(f.fct_net,0)) AS diff
  FROM (SELECT SUM(ol.LINE_NET) AS stg_net
          FROM NEXUS_STG.S_ORDER o
          JOIN NEXUS_STG.S_ORDER_LINE ol
            ON ol.ORDER_ID=o.ORDER_ID
           AND ol.BATCH_RUN_ID=o.BATCH_RUN_ID
         WHERE o.BATCH_RUN_ID=&run_id
           AND o.STATUS='PAID') s,
       (SELECT SUM(NET_AMOUNT) AS fct_net
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID=&run_id AND SOURCE_SYSTEM='ERP') f;

-- POS staging net vs fact net
SELECT s.stg_net, f.fct_net, ABS(NVL(s.stg_net,0)-NVL(f.fct_net,0)) AS diff
  FROM (SELECT SUM(NET_AMOUNT) AS stg_net
          FROM NEXUS_STG.S_POS_SALES
         WHERE BATCH_RUN_ID=&run_id) s,
       (SELECT SUM(NET_AMOUNT) AS fct_net
          FROM NEXUS_DW.FCT_SALES
         WHERE RUN_ID=&run_id AND SOURCE_SYSTEM='LEGACY_POS') f;
```

Guardar la salida como `oracle/*.out` con el comando completo en la cabecera. Un resultado sin el `SELECT` que lo produjo no es reproducible.

### 3.7 Fuentes

| Evidencia | Comando | Qué demuestra |
|---|---|---|
| CRM | `mysql ... -e "SELECT COUNT(*) FROM crm.customers;"` | 2.500 filas en el seed |
| ERP | `psql ... -c "SELECT COUNT(*) FROM erp.orders;"` | 4.000 filas |
| POS | `wc -l data/pos/*.csv` | 33.641 filas en 15 archivos |
| Archivo elegido | `ls -l`, `head`, `sha256sum` | El archivo del run existe y coincide |
| Cambio incremental | `SELECT ... WHERE updated_at >= ...` | El watermark filtra correctamente |

No usar capturas del dashboard como sustituto de los conteos de origen; el dashboard es otra vista, no la fuente.

### 3.8 Archivos y hashes

```bash
# Hash de todos los archivos de evidencia
find nexus-odi-evidence/2026-12-12_run_000123 -type f \
  -exec sha256sum {} + | sort -k2 > nexus-odi-evidence/2026-12-12_run_000123/hashes.txt

# Hash de los archivos POS
sha256sum data/pos/sales_pos_2026-12-11.csv

# Estado del repo (si se ejecutó desde este repo)
git rev-parse HEAD
git status --short
```

El `manifest.txt` del run debe incluir:

```text
run_id=
run_uuid=
mode=
run_date=
odi_version=
agent=
context=
started_at=
finished_at=
status=
rows_loaded=
fact_net_clp=
files:
  <sha256>  <nombre>  file_id=<id>
```

El pipeline Bash ya escribe un manifest en `data/archive/<run_id>/manifest.txt`; ODI debe producir uno equivalente. No copiar el manifest de un run distinto.

---

## 4. Qué NO sirve como evidencia

| “Evidencia” | Por qué no sirve |
|---|---|
| Captura de un mapping en Studio sin sesión ejecutada | Demuestra diseño, no ejecución |
| Reporte de “Simulation” de ODI | Genera código; no carga datos |
| XML exportado sin importarlo ni ejecutarlo | Demuestra que el objeto existe, no que funciona |
| Log de agente sin session ID | No se puede correlacionar con el run |
| Captura de Operator sin timestamps ni IDs | No es verificable |
| Salida SQL escrita a mano o editada | No tiene cadena de custodia |
| Conteos del seed sin ejecutar el pipeline | Los seeds no prueban la carga |
| Captura del dashboard sin `RUN_ID` | El dashboard puede mostrar datos de otro run |
| “Funciona en mi máquina” | No es reproducible |
| Captura de una tabla con datos sin el run que la produjo | No se sabe cuándo ni cómo se cargó |
| Este README o cualquier documento de `odi/` | Es diseño, no ejecución |

Tampoco sirve afirmar que se ejecutó “en ODI 21c” sin la versión exacta, el repositorio, el agente y el session ID. La honestidad es parte de la evidencia.

---

## 5. Reproducción con licencia

### 5.1 Prerrequisitos

- ODI 12c/21c con licencia válida, Studio y standalone agent.
- Oracle Database 23ai Free (o 19c/21c si la versión de ODI no certifica 23ai).
- MySQL 8.4 y PostgreSQL 16 del `docker-compose.yml`.
- Drivers JDBC Oracle/MySQL/PostgreSQL certificados.
- Acceso del agente a los archivos POS.
- `sqlplus`/SQLcl, `sha256sum`, `mysql`, `psql`.

### 5.2 Secuencia

0. **Aviso:** `make db-reinstall` es destructivo (borra volúmenes). Usarlo sólo en un laboratorio desechable, nunca en un entorno con datos que se quieran conservar.

1. **Instalar y configurar ODI**:
   - Crear master y work repository (RCU o asistente).
   - Crear usuario ODI de ejecución con privilegios mínimos.
   - Conectar Studio al work repository.
2. **Preparar Oracle**:
   - Ejecutar `make db-install` para crear `NEXUS_CTL/STG/DW`, paquetes y seeds.
   - Crear `NEXUS_ODI` con los grants del README principal.
   - Verificar 5 paquetes válidos y `DIM_DATE > 3000`.
3. **Topología**:
   - Crear los cuatro data servers, physical/logical schemas y contextos.
   - Probar conexiones desde el agente.
   - Copiar drivers y reiniciar el agente.
4. **Modelos**:
   - Reverse engineering de MySQL/PostgreSQL/Oracle.
   - Crear el modelo File POS.
   - Revisar columnas, claves y tipos.
5. **Mappings**:
   - Construir los seis mappings de staging.
   - Generar escenarios versión `001`.
   - Ejecutar cada mapping con un `RUN_ID` de prueba y verificar staging.
   - Ejecutar `PKG_DQ.RUN_ALL` y comprobar DQ.
6. **DW**:
   - Modo `PACKAGE`: ejecutar los paquetes existentes y verificar.
   - Modo `ODI`: construir los cuatro mappings DW, generar escenarios y comparar contra el paquete.
7. **Load plan**:
   - Construir `LOAD_NEXUS_DAILY` con pasos, variables, Case y Exception.
   - Configurar concurrencia y restart.
   - Exportar el load plan.
8. **Ejecución full**:
   - `make db-reinstall` y `make seed` para un entorno limpio.
   - Ejecutar el load plan con `RUN_MODE=FULL`.
   - Capturar Operator, logs, consultas Oracle y hashes.
9. **Ejecución incremental**:
   - Aplicar `scripts/demo_incremental.sh` o cambios manuales.
   - Ejecutar con `RUN_MODE=INCREMENTAL` y `RUN_DATE`.
   - Capturar watermarks y comparación de conteos.
10. **Pruebas negativas**:
    - Duplicado de documento → DQ CRITICAL.
    - Producto huérfano → DQ CRITICAL.
    - POS con moneda inválida → rechazo.
    - POS con `NET <> GROSS - DISCOUNT` → WARN/quarantine.
    - POS con fecha futura → WARN/quarantine.
11. **SCD2**:
    - Cambiar ciudad de un cliente; verificar dos versiones, una corriente.
    - Cambiar `doc_number`; verificar que crea una nueva versión (el hash incluye documento).
    - Re-ejecutar sin cambios; verificar 0 versiones nuevas.
12. **Reinicio**:
    - Forzar fallo en `LOAD_FACT`; reiniciar desde el paso fallido; verificar no duplicados.
    - Forzar fallo en `VERIFY`; verificar watermarks sin avanzar.
13. **Exportar y hashear**:
    - Exportar proyecto, mappings, load plan, escenarios y logs.
    - Guardar `SHA256SUMS`, `manifest.txt`, versiones y consultas.
14. **Reimportar**:
    - Importar los XML en un work repository limpio.
    - Verificar que los objetos se crean y que el load plan referencia los escenarios correctos.
    - Esto demuestra que el export es válido, no sólo que existe.

### 5.3 Comandos de export

Verificar los IDs/versiones y `-INSTANCE` en la instalación. Ejemplos:

```bash
# Proyecto completo (incluye mappings, modelos, load plans, KMs del proyecto)
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiExportObject \
  -CLASS_NAME=SnpProject \
  -I_OBJECT=<project_global_id> \
  -FILE_NAME=/evidencias/NEXUS_project.xml \
  -FORCE_OVERWRITE=yes \
  -RECURSIVE_EXPORT=yes

# Un escenario
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiExportScen \
  -SCEN_NAME=LOAD_NEXUS_DAILY \
  -SCEN_VERSION=001 \
  -FILE_NAME=/evidencias/SCEN_LOAD_NEXUS_DAILY_001.xml \
  -FORCE_OVERWRITE=yes

# Log de una sesión
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiExportLog \
  -EXPORT_TYPE=SESSION \
  -NAME=<session_name> \
  -TODIR=/evidencias/logs \
  -ZIPFILE_NAME=session_logs.zip

# Log de un load plan run
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiExportLog \
  -EXPORT_TYPE=LOAD_PLAN_RUN \
  -NAME=LOAD_NEXUS_DAILY \
  -TODIR=/evidencias/logs \
  -ZIPFILE_NAME=load_plan_logs.zip
```

`OdiExportObject`/`OdiExportScen` pueden fallar si el export incluye datos cifrados y no se pasa `-EXPORT_KEY` o `-EXPORT_WITHOUT_CIPHER_DATA=YES`. Elegir conscientemente y documentar.

### 5.4 Comandos de ejecución

```bash
# Con el wrapper de este repo (recomendado para CI)
ODI_INSTANCE=/u01/app/oracle/odi/agent \
ODI_USER=SUPERVISOR \
ODI_PASSWORD='***' \
ODI_AGENT_URL=http://odi-agent:20910/oraclediagent \
./odi/scripts/run_scenario.sh \
  --type loadplan --name LOAD_NEXUS_DAILY --context DEV \
  --var RUN_MODE=FULL --var RUN_DATE=2026-12-12 \
  --var RUN_TOKEN="$(date +%Y%m%d%H%M%S)-$$" \
  --var DW_LOAD_IMPL=PACKAGE

# Equivalente directo (si el odiparams ya tiene credenciales)
$ODI_INSTANCE/bin/startloadplan.sh LOAD_NEXUS_DAILY DEV 5 \
  -AGENT_URL=http://odi-agent:20910/oraclediagent \
  RUN_MODE=FULL RUN_DATE=2026-12-12 RUN_TOKEN="..." DW_LOAD_IMPL=PACKAGE
```

No afirmar que estos comandos se ejecutaron si no se ejecutaron. En este repo, el wrapper sólo pasó `bash -n` y `--help`/`--dry-run`.

---

## 6. Checklist de aceptación de evidencias

Marcar sólo lo que se verificó con archivos reales:

### Entorno

- [ ] Versión exacta de ODI Studio y agente.
- [ ] Master/work repository identificados (sin credenciales).
- [ ] Oracle/MySQL/PostgreSQL con versiones y fechas.
- [ ] Drivers JDBC y rutas.
- [ ] Host, SO, zona horaria.

### Topología

- [ ] Cuatro data servers con test de conexión desde el agente.
- [ ] Logical/physical schemas resueltos en `DEV` y al menos otro contexto.
- [ ] `NEXUS_ODI` con grants y cuota.
- [ ] Agente con acceso al archivo POS.
- [ ] `OdiPingAgent` OK.

### Modelos

- [ ] Reverse engineering ejecutado para CRM, ERP, STG y DW.
- [ ] Modelo File POS con 9 columnas y delimitador.
- [ ] Claves lógicas de staging definidas.
- [ ] Conteos de columnas coinciden con los DDL.

### Mappings

- [ ] Seis mappings de staging exportados y ejecutados.
- [ ] Cuatro mappings DW exportados y ejecutados (modo ODI).
- [ ] Código generado/SQL de sesión guardado.
- [ ] Conteos de staging correctos.
- [ ] Comparación ODI vs `PACKAGE` para DW.

### Load plan

- [ ] `LOAD_NEXUS_DAILY` exportado.
- [ ] Operator muestra load plan run, steps e hijos.
- [ ] `START_AUDIT`/`END_AUDIT` con `RUN_ID`.
- [ ] DQ CRITICAL aborta.
- [ ] Verificación falla antes de watermarks.
- [ ] POS ausente se skipea; POS inválido falla.
- [ ] Restart probado sin duplicados.
- [ ] Concurrencia probada.

### Datos

- [ ] `ETL_RUN` con estado final y timestamps.
- [ ] `ETL_STEP` de hitos.
- [ ] `DQ_RESULT` con reglas y conteos.
- [ ] `WATERMARK` con valores y `LAST_RUN_ID`.
- [ ] `FILE_REGISTRY` con SHA256 y estado.
- [ ] Conteos de staging/dimensiones/hecho.
- [ ] Reconciliación de importes/conteos.
- [ ] Sin `PRODUCT_KEY=-1`/`STORE_KEY=-1`.
- [ ] SCD2: una corriente por clave, fechas válidas, versiones.

### Integridad

- [ ] `SHA256SUMS` de todas las evidencias.
- [ ] `manifest.txt` del run.
- [ ] `git rev-parse HEAD` y `git status`.
- [ ] Logs sin ediciones y con session IDs.
- [ ] XML reimportado en repositorio limpio.
- [ ] Sin credenciales en ningún archivo.

---

## 7. Evidencias que este repositorio puede aportar hoy

| Artefacto | Evidencia actual | Limitación |
|---|---|---|
| Diseño de topología/modelos/mappings/load plan | Documentos de `odi/` | No ejecutado |
| Script `run_scenario.sh` | `bash -n`, `--help`, `--dry-run` | No invoca ODI real |
| Groovy | Revisión estática contra API 12.2.1.4 | No compilado/ejecutado en ODI |
| Pipeline Bash | `npm`/tests del dashboard y scripts del repo | No es ODI |
| SQL Oracle | DDL/paquetes/verify del repo | No ejecutado en esta sesión |

La tabla es deliberadamente sobria: no hay capturas, session IDs ni XML de ODI porque no se generaron. Si se agrega una ejecución real, actualizar esta tabla y guardar las evidencias fuera del repo o en una carpeta ignorada.

---

## 8. Nota final sobre honestidad técnica

En una entrevista, decir “diseñé y revisé estáticamente la capa ODI; no la ejecuté porque no tengo licencia” es más valioso que presentar capturas falsas. Lo que se puede defender es:

- El diseño está alineado columna a columna con el modelo real.
- La ruta por defecto reutiliza los paquetes PL/SQL probados y no duplica lógica.
- Los mappings ODI nativos existen como alternativa y tienen criterios de equivalencia.
- El checklist de evidencias permite reproducir y verificar todo con una instalación licenciada.
- Los comandos y APIs citados son los documentados por Oracle, con las diferencias de versión marcadas.

Lo que no se debe decir: “lo ejecuté en ODI 21c” sin session ID, sin agente y sin logs. Este repositorio no lo hace.
