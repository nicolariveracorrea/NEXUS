# NEXUS — capa de integración con Oracle Data Integrator (ODI)

Documentación de diseño para reproducir el pipeline NEXUS con **Oracle Data Integrator 12c / 21c** sobre la base Oracle 23ai Free que ya usa el proyecto. El pipeline Bash existente sigue siendo la implementación ejecutable de referencia; esta carpeta describe una implementación ODI equivalente, sin binarios, exports XML ni capturas inventadas.

> **Estado de verificación:** todos los artefactos de esta carpeta fueron **diseñados y revisados estáticamente** contra `docker-compose.yml`, los DDL de `sql/oracle/setup/`, los paquetes PL/SQL de `sql/oracle/packages/` y los seeds de MySQL/PostgreSQL. **No se ejecutaron en ODI** porque el entorno del agente no tiene licencia, instalación ni agente ODI disponibles. El script Bash se validó con `bash -n`. No hay evidencia de ejecución real en esta carpeta; el checklist de evidencias explica qué habría que capturar y cómo hacerlo con licencia.

---

## 1. Qué construye esta capa

NEXUS tiene tres capas Oracle:

| Esquema | Rol | Objetos principales |
|---|---|---|
| `NEXUS_CTL` | Control y auditoría | `ETL_RUN`, `ETL_STEP`, `ETL_ERROR`, `DQ_RESULT`, `FILE_REGISTRY`, `WATERMARK`, vistas `VW_*` |
| `NEXUS_STG` | Staging por batch | `S_CUSTOMER`, `S_PRODUCT`, `S_STORE`, `S_ORDER`, `S_ORDER_LINE`, `S_POS_SALES`, `STG_REJECT`, tablas externas `EXT_*`, paquetes `PKG_STG_LOAD`, `PKG_STG_ADMIN`, `PKG_DQ` |
| `NEXUS_DW` | Data warehouse | `DIM_DATE`, `DIM_CUSTOMER`, `DIM_PRODUCT`, `DIM_STORE`, `FCT_SALES`, vistas `VW_SALES_*`, paquete `PKG_DWH_LOAD` |

Las fuentes reales son:

- **CRM**: MySQL 8.4, base `crm`, tabla `customers` (2.500 filas en el seed).
- **ERP**: PostgreSQL 16, esquema `erp`, tablas `stores` (40), `products` (800), `orders` (4.000), `order_lines` (12.058).
- **POS legado**: archivos `data/pos/sales_pos_YYYY-MM-DD.csv`, 9 campos separados por `|`; el seed tiene 15 archivos y 33.641 filas.

La capa ODI propuesta:

```text
MySQL crm.customers ─┐
PostgreSQL erp.* ────┼─► ODI mappings ELT ─► NEXUS_STG.S_* (Oracle)
POS .csv ────────────┘                         │
                                               ├─► NEXUS_STG.PKG_DQ.RUN_ALL(run_id)
                                               ├─► NEXUS_DW.PKG_DWH_LOAD.* (modo PACKAGE, por defecto)
                                               └─► mappings ODI nativos (modo ODI, opcional)
                                                        │
                                               NEXUS_CTL.PKG_ETL_AUDIT (run/step/error/DQ/watermark)
```

### Decisión de diseño: ODI vs PL/SQL

El proyecto ya tiene lógica PL/SQL probada para staging, DQ, SCD2, SCD1 y hecho. Duplicarla sin necesidad sería un riesgo. Por eso `LOAD_NEXUS_DAILY` usa dos modos seleccionables con la variable `DW_LOAD_IMPL`:

- **`PACKAGE` (por defecto):** ODI hace la extracción/transformación y carga `NEXUS_STG.S_*`; luego llama a `NEXUS_STG.PKG_DQ.RUN_ALL`, `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_*` y `LOAD_FACT_SALES`. ODI aporta orquestación, topología, conectividad, logging de sesiones y reinicio; el PL/SQL sigue siendo la única implementación del DW.
- **`ODI` (opcional):** se ejecutan los mappings `MAP_DIM_CUSTOMER_SCD2`, `MAP_DIM_PRODUCT_SCD2`, `MAP_DIM_STORE_SCD1` y `MAP_FACT_SALES` con KMs Oracle. Sirve para demostrar SCD2/merge nativos de ODI y como ruta de migración. No se debe ejecutar junto con el modo `PACKAGE` en el mismo run.

Esta separación es deliberada: no hay dos implementaciones activas a la vez y la ruta por defecto conserva el comportamiento ya validado por el pipeline Bash.

Los mappings de staging tampoco duplican `NEXUS_STG.PKG_STG_LOAD`: ese paquete carga tablas externas sobre archivos `.dat` que produce el pipeline Bash. La ruta ODI lee MySQL/PostgreSQL/POS directamente y escribe `S_*`; son dos formas alternativas de ingestión, no dos cargas simultáneas. Si se ejecutan ambos pipelines contra el mismo staging, el resultado es indefinido; el load plan ODI y el Bash no deben correr a la vez (el `flock` del Bash no protege a ODI, y el control de concurrencia de ODI no protege al Bash).

---

## 2. Requisitos

### 2.1 Licencia e instalación

- **Oracle Data Integrator 12c** (12.2.1.x) o **ODI 21c** (21.x), con **licencia válida**. ODI no es software libre y no se distribuye en este repositorio.
- **ODI Studio** para diseño y **Standalone Agent** (o agente Java EE/colocated) para ejecución. Los scripts `startscen.sh` / `startloadplan.sh` forman parte del agente standalone; en un agente Java EE el flujo de línea de comandos es distinto. Verificar la instalación concreta.
- **Repositorios ODI**:
  - Master Repository (esquema Oracle dedicado, por ejemplo `ODI_REPO`).
  - Work Repository (por ejemplo `NEXUS_WORK`), adjunto al master.
  - El repositorio de trabajo guarda escenarios, load plans y logs de sesión; no es el esquema de datos NEXUS.
- **Base de datos Oracle 23ai Free** del `docker-compose.yml`, servicio `FREEPDB1`, puerto `1521`. Si la versión de ODI no está certificada para 23ai, usar Oracle 19c/21c para la práctica y documentar la diferencia. No afirmar compatibilidad 23ai sin verificar la matriz de certificación de la versión exacta.
- **Driver JDBC Oracle** `ojdbc11` (para 23ai) o el driver certificado por la versión de ODI. El agente debe poder cargarlo.
- **Driver JDBC MySQL** Connector/J 8.x/9.x compatible con MySQL 8.4 y autenticación `caching_sha2_password`.
- **Driver JDBC PostgreSQL** 42.x compatible con PostgreSQL 16.
- **Tecnología File** de ODI y acceso de sistema operativo del agente a los directorios de landing/POS. El agente no ve el filesystem del contenedor Oracle; hay que montar la misma carpeta en el host del agente o copiarla.
- **Acceso a `sqlplus`** (o SQLcl) para pruebas y evidencias, y a `sha256sum` para manifests.

### 2.2 Credenciales

Distinguir tres tipos de credenciales:

1. **Credenciales del repositorio ODI** (`ODI_USER` / `ODI_PASSWORD`): usuario ODI (por ejemplo `SUPERVISOR` o un usuario de ejecución con privilegios mínimos) que ejecuta escenarios/load plans. No son usuarios de las bases de datos.
2. **Credenciales de data servers** (Oracle, MySQL, PostgreSQL): se guardan cifradas en el master repository de ODI. En 12c/21c se puede usar el almacén de credenciales de ODI o una Oracle Wallet; los nombres exactos de la UI y las opciones cambian según versión. No exportar objetos con datos cifrados sin `-EXPORT_KEY` o sin `-EXPORT_WITHOUT_CIPHER_DATA=YES` según corresponda.
3. **Credenciales de base de datos para el trabajo ODI**: un esquema Oracle dedicado `NEXUS_ODI` (recomendado) para las tablas temporales de ODI (`C$`, `I$`, `E$`, `J$`) y para escribir en staging. No usar `SYSTEM` ni `NEXUS_ETL` con privilegios ampliados.

Este repositorio no lee `.env`, `.ssh`, `.gnupg` ni `.aws`. Los scripts sólo toman variables de entorno y nunca escriben contraseñas en el repositorio ni en los logs.

### 2.3 Esquema de trabajo ODI

Los grants existentes (`sql/oracle/setup/30_grants.sql`) dan a `NEXUS_ETL` **SELECT** y **EXECUTE** sobre paquetes, pero no DML directo sobre `S_*`, `DIM_*` ni `FCT_SALES`. Por eso se propone un esquema de trabajo separado:

```sql
-- Ejecutar como DBA en FREEPDB1. Ajustar password fuera de este repo.
CREATE USER NEXUS_ODI IDENTIFIED BY "<password>";
ALTER USER NEXUS_ODI QUOTA UNLIMITED ON USERS;
GRANT CREATE SESSION, CREATE TABLE, CREATE INDEX, CREATE SEQUENCE, CREATE PROCEDURE TO NEXUS_ODI;

-- Staging: ODI escribe el batch.
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_CUSTOMER   TO NEXUS_ODI;
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_PRODUCT    TO NEXUS_ODI;
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_STORE      TO NEXUS_ODI;
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_ORDER      TO NEXUS_ODI;
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_ORDER_LINE TO NEXUS_ODI;
GRANT SELECT, INSERT, UPDATE, DELETE ON NEXUS_STG.S_POS_SALES  TO NEXUS_ODI;
GRANT SELECT, INSERT                 ON NEXUS_STG.STG_REJECT    TO NEXUS_ODI;

-- Paquetes existentes: ejecutar, no reimplementar.
GRANT EXECUTE ON NEXUS_CTL.PKG_ETL_AUDIT  TO NEXUS_ODI;
GRANT EXECUTE ON NEXUS_STG.PKG_DQ         TO NEXUS_ODI;
GRANT EXECUTE ON NEXUS_STG.PKG_STG_ADMIN  TO NEXUS_ODI;
GRANT EXECUTE ON NEXUS_DW.PKG_DWH_LOAD    TO NEXUS_ODI;

-- Lectura de control y DW para DQ/verificación.
GRANT SELECT ON NEXUS_CTL.VW_RUNS       TO NEXUS_ODI;
GRANT SELECT ON NEXUS_CTL.VW_RUN_STEPS  TO NEXUS_ODI;
GRANT SELECT ON NEXUS_CTL.VW_DQ_RESULTS TO NEXUS_ODI;
GRANT SELECT ON NEXUS_CTL.VW_WATERMARKS TO NEXUS_ODI;
GRANT SELECT ON NEXUS_CTL.VW_FILE_REGISTRY TO NEXUS_ODI;
GRANT SELECT ON NEXUS_DW.DIM_DATE       TO NEXUS_ODI;
GRANT SELECT ON NEXUS_DW.DIM_CUSTOMER   TO NEXUS_ODI;
GRANT SELECT ON NEXUS_DW.DIM_PRODUCT    TO NEXUS_ODI;
GRANT SELECT ON NEXUS_DW.DIM_STORE      TO NEXUS_ODI;
GRANT SELECT ON NEXUS_DW.FCT_SALES      TO NEXUS_ODI;

-- Sólo si se usa DW_LOAD_IMPL=ODI (mappings nativos de dimensión/hecho):
-- GRANT SELECT, INSERT, UPDATE ON NEXUS_DW.DIM_CUSTOMER TO NEXUS_ODI;
-- GRANT SELECT, INSERT, UPDATE ON NEXUS_DW.DIM_PRODUCT  TO NEXUS_ODI;
-- GRANT SELECT, INSERT, UPDATE ON NEXUS_DW.DIM_STORE    TO NEXUS_ODI;
-- GRANT SELECT, INSERT, UPDATE ON NEXUS_DW.FCT_SALES    TO NEXUS_ODI;
```

`NEXUS_ODI` necesita `CREATE TABLE`/`CREATE INDEX` para las tablas de integración de ODI y para las tablas de error del CKM. Si se usa journalizing, también podría necesitar `CREATE TRIGGER`; en esta versión se usa watermark por `updated_at`, no journalizing.

---

## 3. Topología, modelos, mappings y load plan

| Componente | Nombre | Documento |
|---|---|---|
| Data servers | `NEXUS_ORACLE`, `NEXUS_MYSQL`, `NEXUS_PG`, `NEXUS_FILE` | [`topology/README.md`](topology/README.md) |
| Modelos | `NEXUS_CRM`, `NEXUS_ERP`, `NEXUS_STG`, `NEXUS_DW`, `NEXUS_POS_FILE` | [`models/README.md`](models/README.md) |
| Mappings de staging | `MAP_CUSTOMER_CRM`, `MAP_PRODUCT_ERP`, `MAP_STORE_ERP`, `MAP_ORDER_ERP`, `MAP_ORDER_LINE_ERP`, `MAP_POS_SALES` | [`mappings/README.md`](mappings/README.md) |
| Mappings DW (opcionales) | `MAP_DIM_CUSTOMER_SCD2`, `MAP_DIM_PRODUCT_SCD2`, `MAP_DIM_STORE_SCD1`, `MAP_FACT_SALES` | [`mappings/README.md`](mappings/README.md) |
| Load plan | `LOAD_NEXUS_DAILY` | [`load-plans/README.md`](load-plans/README.md) |
| Utilidad Groovy | `nexus_odi_utils.groovy` | [`groovy/nexus_odi_utils.groovy`](groovy/nexus_odi_utils.groovy) |
| Wrapper Bash | `run_scenario.sh` | [`scripts/run_scenario.sh`](scripts/run_scenario.sh) |
| Evidencias | Checklist | [`evidence-checklist.md`](evidence-checklist.md) |

### 3.1 Orden de construcción

1. **Repositorios y seguridad**: crear master/work repository con RCU o el asistente de ODI; crear usuario(s) ODI y asignar perfiles. Conectar ODI Studio al work repository.
2. **Topología**: crear data servers, physical schemas, logical schemas y contextos. Probar cada conexión desde el agente (no sólo desde Studio).
3. **Drivers**: copiar `ojdbc11`, Connector/J y PostgreSQL JDBC al directorio de drivers/userlib del agente y reiniciarlo. Verificar la versión en el log del agente.
4. **Knowledge Modules**: importar/verificar los KMs necesarios. En ODI 12c, `IKM Oracle Slowly Changing Dimension` puede no venir importado por defecto; su XML suele estar en la instalación (`odi/sdk/xml-reference` o ruta equivalente). Verificar en `Designer > Projects > Knowledge Modules`.
5. **Proyecto**: crear proyecto `NEXUS` y carpetas `TOPOLOGY` (referencias), `STAGING`, `DW`, `AUDIT`, `LOAD_PLANS`.
6. **Modelos**: hacer reverse engineering de MySQL, PostgreSQL, Oracle staging/DW y crear el modelo File de POS. Revisar tipos, mayúsculas/minúsculas y claves lógicas.
7. **Secuencias y variables**: definir variables de proyecto `RUN_ID`, `RUN_MODE`, `RUN_DATE`, `RUN_TOKEN`, `DQ_CRITICAL`, `POS_AVAILABLE`, `DW_LOAD_IMPL` y los watermarks `WM_*`. Ver [`load-plans/README.md`](load-plans/README.md).
8. **Mappings**: construir y probar primero los seis mappings de staging. Generar escenarios con versión `001`.
9. **Paquetes/procedimientos de orquestación**: `PRC_AUDIT_START`, `PRC_DQ`, `PRC_VERIFY`, `PRC_WATERMARKS`, `PRC_AUDIT_FAIL`, `PRC_AUDIT_END`. Son envoltorios delgados sobre los paquetes PL/SQL existentes.
10. **Load plan**: construir `LOAD_NEXUS_DAILY` con pasos seriales/paralelos, Case steps y Exception step. Generar/versionar.
11. **Pruebas**: full, incremental, DQ negativo, SCD2, reinicio, POS sin archivo. Registrar evidencias.
12. **Exportación**: exportar proyecto, mappings, load plan, escenarios y topología; guardar hashes. Ver [`evidence-checklist.md`](evidence-checklist.md).

No se incluyen XML de export en esta carpeta porque no se generaron con una instalación ODI real. Generarlos sin ODI y presentarlos como válidos sería incorrecto. La sección de evidencias explica cómo exportarlos y qué comandos usar.

### 3.2 Importar en otro repositorio

Orden recomendado:

1. **Topología**: crear/importar data servers, physical/logical schemas y contextos. La topología vive en el master repository; no asumir que el export de un proyecto la incluye. Usar las herramientas de importación de topología o recrearla con los valores de [`topology/README.md`](topology/README.md).
2. **Knowledge Modules**: importar/verificar los KMs del proyecto. En 12c, `IKM Oracle Slowly Changing Dimension` puede requerir importación manual desde el XML de la instalación.
3. **Proyecto**: importar el XML del proyecto (modelos, mappings, variables, paquetes, load plan) con `OdiImportObject`.
4. **Escenarios**: el export del load plan **no incluye** los escenarios referenciados; importarlos por separado con `OdiImportScen`.
5. **Load plan**: importar su XML si no vino con el proyecto; verificar que cada Run Scenario apunte al escenario/versión correctos.
6. **Schedules**: opcional; importar con `-IMPORT_SCHEDULE=yes` sólo si el export los contiene.

Ejemplos (verificar rutas, IDs, `-INSTANCE` y modo de importación en la versión; en algunas instalaciones `startcmd.sh` no requiere `-INSTANCE` o usa el nombre del dominio/agente):

```bash
# Proyecto (DUPLICATION para un repositorio limpio; SYNONYM_* para actualizar
# objetos existentes, según la semántica de importación de ODI).
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiImportObject \
  -FILE_NAME=/evidencias/NEXUS_project.xml \
  -WORK_REP_NAME=NEXUS_WORK \
  -IMPORT_MODE=DUPLICATION \
  -EXPORT_KEY=<clave>   # o -IMPORT_WITHOUT_CIPHER_DATA=YES

# Escenario individual (el load plan no lo incluye)
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiImportScen \
  -FILE_NAME=/evidencias/SCEN_MAP_CUSTOMER_CRM_001.xml \
  -IMPORT_MODE=DUPLICATION \
  -EXPORT_KEY=<clave>   # o -IMPORT_WITHOUT_CIPHER_DATA=YES

# Load plan
$ODI_INSTANCE/bin/startcmd.sh -INSTANCE=<agent_instance> OdiImportObject \
  -FILE_NAME=/evidencias/LOAD_NEXUS_DAILY.xml \
  -WORK_REP_NAME=NEXUS_WORK \
  -IMPORT_MODE=DUPLICATION
```

No usar `DUPLICATION` a ciegas para actualizar un objeto existente: puede crear duplicados. Elegir el modo (`DUPLICATION`, `SYNONYM_INSERT`, `SYNONYM_UPDATE`, `SYNONYM_INSERT_UPDATE`) según la guía de importación de la versión y probar en un repositorio limpio. El export/import de ODI es version-sensitive; validar con un repositorio de prueba antes de producción.

Después de importar:

- Abrir cada mapping y verificar que los logical schemas resuelven en el contexto destino.
- Verificar que los escenarios existen en la versión referenciada por el load plan.
- Ejecutar un mapping trivial y luego el load plan en `DEV`.
- Comparar el XML importado con el original (hash) y registrar la evidencia.

---

## 4. Cómo ejecutar

### 4.1 Variables de entorno del wrapper

```bash
export ODI_INSTANCE="/u01/app/oracle/odi/agent"   # ruta que contiene bin/startscen.sh y bin/startloadplan.sh
export ODI_USER="SUPERVISOR"                       # usuario ODI, no usuario de BD
export ODI_PASSWORD="********"                     # contraseña ODI; el wrapper la codifica si hace falta
# Opcionales:
export ODI_ENCODED_PASSWORD="********"             # si ya está codificada, tiene prioridad
export ODI_AGENT_URL="http://odi-agent:20910/oraclediagent"
export ODI_CONTEXT="DEV"
export ODI_LOG_DIR="$PWD/odi/logs"
```

`ODI_INSTANCE` es la ruta de instalación del agente en este documento. Algunas versiones usan `-INSTANCE=<nombre>` para un agente Java EE/colocated; el wrapper no asume ese modo. Ver la ayuda del script y la documentación de la versión.

### 4.2 Load plan

```bash
./odi/scripts/run_scenario.sh \
  --type loadplan \
  --name LOAD_NEXUS_DAILY \
  --context DEV \
  --agent-url "$ODI_AGENT_URL" \
  --var RUN_MODE=INCREMENTAL \
  --var RUN_DATE=2026-12-12 \
  --var RUN_TOKEN="$(date +%Y%m%d%H%M%S)-$$" \
  --var DW_LOAD_IMPL=PACKAGE
```

Para un full:

```bash
./odi/scripts/run_scenario.sh \
  --type loadplan \
  --name LOAD_NEXUS_DAILY \
  --context DEV \
  --agent-url "$ODI_AGENT_URL" \
  --var RUN_MODE=FULL \
  --var RUN_DATE=2026-12-12 \
  --var RUN_TOKEN="$(date +%Y%m%d%H%M%S)-$$" \
  --var DW_LOAD_IMPL=PACKAGE
```

### 4.3 Escenario individual

```bash
./odi/scripts/run_scenario.sh \
  --type scenario \
  --name MAP_CUSTOMER_CRM \
  --version 001 \
  --context DEV \
  --agent-url "$ODI_AGENT_URL" \
  --var RUN_ID=123 \
  --var RUN_MODE=INCREMENTAL \
  --var RUN_DATE=2026-12-12
```

`--dry-run` imprime el comando sin ejecutarlo y enmascara la contraseña. `--help` muestra todas las opciones y códigos de salida. `--version` aplica sólo a escenarios: `startloadplan.sh` no acepta versión; el load plan se versiona en ODI pero el CLI lo referencia por nombre y contexto. El script no hardcodea credenciales; si no hay `ODI_ENCODED_PASSWORD`, intenta codificar `ODI_PASSWORD` con `encode.sh` del agente. En producción se recomienda usar `ODI_ENCODED_PASSWORD` o el `odiparams.sh` del agente.

`startloadplan.sh` puede devolver el control cuando el run fue lanzado, no necesariamente cuando terminó. El exit code del wrapper es el del lanzamiento; para el resultado final consultar `NEXUS_CTL.VW_RUNS` o Operator (`Load Plan Runs`). Si se necesita espera síncrona, usar el tool `OdiStartLoadPlan -SYNC=yes` o un wrapper que haga polling de `ETL_RUN`; no asumir que `startloadplan.sh` bloquea hasta el final.

### 4.4 Diferencia con el pipeline Bash

| Aspecto | Bash (`scripts/orchestrate.sh`) | ODI (`LOAD_NEXUS_DAILY`) |
|---|---|---|
| Extracción CRM/ERP | `mysql`/`psql` a archivos `.dat`; tablas externas Oracle | Mappings ODI directos MySQL/PostgreSQL → Oracle staging |
| POS | Bash valida y concatena CSV; tabla externa | File technology de ODI (SQLLDR o SQL) |
| Orquestación | `steps.sh`, `flock`, traps, exit codes 0/1/2/3 | Load plan con serial/parallel/Case/Exception, restricción de concurrencia |
| DQ | `NEXUS_STG.PKG_DQ.RUN_ALL` | Igual: llamada al paquete, sin duplicar reglas |
| Dimensiones/hecho | `NEXUS_DW.PKG_DWH_LOAD` | Por defecto igual; opcional mappings ODI nativos |
| Auditoría | `PKG_ETL_AUDIT` + logs Bash | `PKG_ETL_AUDIT` + logs de sesión ODI/Operator |
| Reinicio | Re-ejecutar el pipeline; staging se trunca | Restart del load plan; mappings idempotentes por merge |
| Notificación | Logs y dashboard | Operator, `OdiSendMail` opcional o scheduler externo |

### 4.5 Diferencia con IBM DataStage

| Aspecto | DataStage | ODI |
|---|---|---|
| Modelo de ejecución | Jobs paralelos, stages, links; runtime propio | Mappings declarativos, KMs que generan SQL/ELT; agente Java |
| Metadatos | DataStage projects, parameter sets | ODI repositorios master/work, topología, modelos |
| CDC | Change Capture/Apply stages | Journalizing (JKM) o watermark por `updated_at` |
| SCD | Stages/transformers o código | IKM Oracle Slowly Changing Dimension o PL/SQL |
| Orquestación | Sequence jobs, routines | Packages, load plans, scenarios |
| Reutilización | Shared containers | Reusable mappings, KMs, packages |
| Operación | Director logs | Operator sessions + `SNP_SESSION` + auditoría NEXUS |

La lógica de negocio (reglas DQ, hashes SCD2, point-in-time del hecho) es la misma; cambia el motor y el modelo de metadatos. En una entrevista, la comparación honesta es: ODI es más fuerte en generación ELT set-based y reutilización de KMs; DataStage es más fuerte en paralelismo de jobs y ecosistema IBM. NEXUS demuestra ambos enfoques sin afirmar que uno reemplaza al otro.

---

## 5. Estado de verificación

| Artefacto | Estado | Verificación realizada |
|---|---|---|
| `README.md`, `topology/`, `models/`, `mappings/`, `load-plans/` | Diseñado y revisado estáticamente | Contraste columna a columna con DDL, paquetes y seeds del repo |
| `groovy/nexus_odi_utils.groovy` | Diseñado, **no ejecutado** | Revisión de APIs contra la referencia Java de ODI 12.2.1.4; no hay ODI instalado |
| `scripts/run_scenario.sh` | Validado sintácticamente | `bash -n`; `--help` y `--dry-run` no requieren ODI |
| Exports XML de topología/modelos/mappings/load plan | **No generados** | Requieren ODI Studio/agente con licencia |
| Ejecución full/incremental | **No ejecutada** | Sin licencia/instalación ODI en el entorno del agente |
| Capturas de Operator/Topology | **No incluidas** | No se inventan capturas; ver checklist de evidencias |
| Conteos/reconciliación Oracle | **No ejecutados aquí** | El pipeline Bash es la referencia ejecutable del repo |

Lo que **sí** se puede afirmar:

- Los nombres de esquemas, tablas, columnas, reglas DQ, claves y semántica SCD2/SCD1/hecho coinciden con los archivos reales del proyecto.
- Los comandos `startscen.sh` / `startloadplan.sh` y las APIs Groovy citadas están tomados de la documentación de Oracle; las diferencias por versión están marcadas.
- El script Bash pasa `bash -n` y no contiene credenciales hardcodeadas.
- La ruta por defecto no duplica la lógica PL/SQL: la delega y sólo añade la capa de extracción/orquestación ODI.

Lo que **no** se puede afirmar:

- Que el load plan se ejecutó, que los mappings compilaron en una versión concreta de ODI o que los KMs existen con ese nombre exacto en una instalación concreta.
- Que Oracle 23ai Free está certificado para la versión de ODI usada; hay que verificar la matriz.
- Que los mappings ODI nativos de dimensión/hecho producen exactamente el mismo resultado que el paquete sin ejecutar las pruebas de equivalencia del checklist.

---

## 6. Referencias de Oracle

- Ejecución de escenarios y load plans desde línea de comandos: *Running Integration Processes* / *Administering Oracle Data Integrator*.
  - `startscen.sh <scenario_name> <scenario_version> <context_code> [<log_level>] [-AGENT_URL=...] [-ASYNC=yes|no] [-NAME=<local_agent_name>] [-SESSION_NAME=...] [-KEYWORDS=...] [<variable>=<value>]*`
  - `startloadplan.sh <load_plan_name> <context_code> [log_level] -AGENT_URL=<agent_url> [-KEYWORDS=...] [<variable>=<value>]*`
- Herramientas `OdiStartScen`, `OdiStartLoadPlan`, `OdiExportObject`, `OdiExportScen`, `OdiExportLog`, `OdiSendMail`: *Oracle Data Integrator Tools Reference*.
- API Java/SDK: `oracle.odi.core.OdiInstance`, `oracle.odi.domain.runtime.scenario.OdiScenario`, `oracle.odi.domain.runtime.scenario.finder.IOdiScenarioFinder`, `oracle.odi.runtime.agent.invocation.RemoteRuntimeAgentInvoker`, `StartupParams`, `SessionStatusInfo`, `ExecutionInfo`.
- Load plans: *Using Load Plans* (pasos Serial/Parallel/Run Scenario/Case/Exception, variables, restart, concurrencia).
- KMs: *Connectivity and Knowledge Modules Guide for Oracle Data Integrator* (`LKM File to Oracle (SQLLDR)`, `LKM File to Oracle (EXTERNAL TABLE)`, `LKM File to SQL`, `LKM SQL to SQL (Built-In)`, `IKM Oracle Incremental Update`, `IKM Oracle Merge`, `IKM Oracle Slowly Changing Dimension`, `CKM Oracle`).

Los nombres exactos de KMs, opciones y rutas cambian entre 12c y 21c. Verificar siempre en `Designer > Projects > Knowledge Modules` y en la guía de la versión instalada.
