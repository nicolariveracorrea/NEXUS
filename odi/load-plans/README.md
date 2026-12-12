# Load plan `LOAD_NEXUS_DAILY`

Diseño del load plan ODI que orquesta el pipeline diario NEXUS. Sustituye la secuencia de `scripts/orchestrate.sh`/`steps.sh` por pasos Serial/Parallel/Run Scenario/Case/Exception, manteniendo la misma semántica de auditoría, DQ, watermarks y reconciliación.

> **Estado:** diseñado y revisado estáticamente. **No ejecutado en ODI.** Los tipos de paso, variables y comportamiento de excepciones están tomados de la documentación de load plans de ODI 12c/21c; los nombres exactos de algunas opciones cambian según versión.

---

## 1. Objetivo y alcance

Un run diario debe:

1. Abrir un registro en `NEXUS_CTL.ETL_RUN`.
2. Validar precondiciones (paquetes, `DIM_DATE`, fuentes en full).
3. Truncar staging y limpiar rechazos antiguos.
4. Extraer CRM/ERP y cargar staging con mappings ODI.
5. Preparar y cargar el POS.
6. Ejecutar las reglas DQ existentes y abortar si hay CRITICAL.
7. Cargar dimensiones y hecho, por defecto con `NEXUS_DW.PKG_DWH_LOAD` o, opcionalmente, con mappings ODI.
8. Reconciliar importes/conteos.
9. Actualizar watermarks sólo si todo lo anterior fue exitoso.
10. Archivar archivos POS y registrar evidencias.
11. Cerrar el run como `SUCCESS` o `FAILED`, con error en `ETL_ERROR`.

El load plan **no reemplaza** al pipeline Bash: es una implementación ODI equivalente para el mismo modelo de datos. El pipeline Bash sigue siendo la referencia ejecutable del repositorio.

---

## 2. Variables

### 2.1 Variables de arranque

| Variable | Tipo ODI | Obligatoria | Ejemplo | Uso |
|---|---|---|---|---|
| `RUN_MODE` | Alfanumérica | Sí | `FULL` / `INCREMENTAL` | Filtros de mappings y `START_RUN` |
| `RUN_DATE` | Alfanumérica | Sí | `2026-12-12` | Archivo POS y filtros por fecha |
| `RUN_TOKEN` | Alfanumérica | Sí | `20261212T031500-7f3a` | Identifica el run recién creado; se guarda en `ETL_RUN.TRIGGERED_BY` como `ODI:<token>` |
| `DW_LOAD_IMPL` | Alfanumérica | No (default `PACKAGE`) | `PACKAGE` / `ODI` | Elige la rama de dimensiones/hecho |
| `SKIP_PRUNE` | Alfanumérica | No (default `N`) | `Y` / `N` | Paridad con `--skip-prune` |
| `SKIP_POS` | Alfanumérica | No (default `N`) | `Y` / `N` | Paridad con `--skip-pos` |

`RUN_TOKEN` debe ser único por ejecución, tener como máximo 55 caracteres (para que `ODI:` + token quepa en `TRIGGERED_BY VARCHAR2(60)`) y usar sólo `[A-Za-z0-9_-]` para no romper la sustitución SQL. Un valor válido es `YYYYMMDDHH24MISS-<random>`.

### 2.2 Variables calculadas/refrescadas

| Variable | Tipo | Cómo se obtiene | Uso |
|---|---|---|---|
| `RUN_ID` | Numérica | Refresh SQL sobre `NEXUS_CTL.ETL_RUN` por `TRIGGERED_BY='ODI:'||#RUN_TOKEN` | `BATCH_RUN_ID`, `RUN_ID`, paquetes |
| `DQ_CRITICAL` | Numérica | Salida de `NEXUS_STG.PKG_DQ.RUN_ALL(#RUN_ID)` | Case de aborto |
| `POS_AVAILABLE` | Alfanumérica | Procedimiento de preparación POS | Case de skip |
| `POS_SOURCE_FILE` | Alfanumérica | Procedimiento de preparación POS | `SOURCE_FILE` del mapping POS |
| `PREFLIGHT_OK` | Alfanumérica | Procedimiento de preflight | Case de aborto |
| `VERIFY_OK` | Alfanumérica | Procedimiento de verificación | Case de aborto |
| `ROWS_TOTAL` | Numérica | `COUNT(*)` de `FCT_SALES` del run; se calcula dentro de `SCEN_AUDIT_END` antes de llamar `END_RUN` | `END_RUN` |
| `WM_CRM_CUSTOMERS` | Alfanumérica | Refresh SQL de `NEXUS_CTL.WATERMARK` | Filtro CRM |
| `WM_ERP_PRODUCTS` | Alfanumérica | idem | Filtro productos |
| `WM_ERP_STORES` | Alfanumérica | idem | Filtro tiendas |
| `WM_ERP_ORDERS` | Alfanumérica | idem | Filtro pedidos |
| `WM_ERP_ORDER_LINES` | Alfanumérica | idem | Filtro líneas |
| `WM_POS_SALES` | Alfanumérica | idem | Filtro POS |

`RUN_ID` no se pasa desde el scheduler: lo genera `START_RUN`. Para que los pasos posteriores lo vean, se declara la variable con **Refresh SQL** y se marca “Refresh” en el paso **`PREFLIGHT`** (no en `START_AUDIT`: el refresh ocurre *antes* de ejecutar el paso, y el run todavía no existiría). El valor refrescado queda disponible para `PREFLIGHT` y sus descendientes. Es el mecanismo documentado de load plan: una variable puede setearse/refrescarse a nivel de paso y queda disponible para el paso y sus descendientes. Ver *Using Load Plans* > *Working with Variables in Load Plans*.

Refresh SQL de `RUN_ID`:

```sql
SELECT RUN_ID
  FROM NEXUS_CTL.VW_RUNS
 WHERE TRIGGERED_BY = 'ODI:' || '#RUN_TOKEN'
   AND STATUS = 'RUNNING'
 ORDER BY RUN_ID DESC
 FETCH FIRST 1 ROW ONLY
```

Si la versión de ODI no permite `#RUN_TOKEN` en el refresh SQL de la variable, usar una variable global/proyecto con el mismo valor o un procedimiento que la actualice; documentar la variante. No hardcodear el `RUN_ID`.

Refresh SQL de watermarks (repetir por entidad):

```sql
SELECT WATERMARK_VALUE
  FROM NEXUS_CTL.VW_WATERMARKS
 WHERE SOURCE_SYSTEM = 'MYSQL'
   AND ENTITY = 'CRM.CUSTOMERS'
```

Si no hay fila, el valor debe quedar NULL y el mapping debe tratar NULL como FULL (ver [`../mappings/README.md`](../mappings/README.md), sección 1.2). El load plan puede usar un Case `WM_CRM_CUSTOMERS IS NULL` para ejecutar la variante full de esa entidad; el pipeline Bash hace exactamente eso.

### 2.3 Variables de ejecución (no del load plan)

`CONTEXT`, agente lógico/físico y `LOG_LEVEL` se pasan al arrancar el load plan (`--context`, `--agent-url`, `--log-level` del wrapper). No son variables de negocio.

---

## 3. Estructura de pasos

La raíz es un **Serial Step**. Los pasos marcados “Paralelo” cuelgan de un Parallel Step. Cada Run Scenario tiene un escenario generado desde el mapping o paquete correspondiente, versión `001` (o `-1` en desarrollo, con la advertencia de que `-1` usa la última versión por orden lexicográfico).

| # | Paso | Tipo | Objeto | Condición | En fallo |
|---:|---|---|---|---|---|
| 1 | `START_AUDIT` | Run Scenario | `SCEN_AUDIT_START` | Siempre | Exception `AUDIT_FAILURE` |
| 2 | `REFRESH_RUN_ID` | (propiedad del paso `PREFLIGHT`) | Variable `RUN_ID` refresh antes del paso 3 | Siempre | — |
| 3 | `PREFLIGHT` | Run Scenario | `SCEN_PREFLIGHT` | Siempre; recibe `RUN_ID` refrescado | Exception |
| 4 | `PRUNE_STAGING` | Case `SKIP_PRUNE` | `SCEN_PRUNE_STAGING` | `SKIP_PRUNE <> 'Y'` | Exception |
| 5 | `EXTRACT_CRM` | Run Scenario | `SCEN_MAP_CUSTOMER_CRM` | Siempre | Exception |
| 6 | `EXTRACT_ERP` | Parallel Step | — | Siempre | Exception (Max Error Child Count=0) |
| 6.1 | `EXTRACT_PRODUCT` | Run Scenario | `SCEN_MAP_PRODUCT_ERP` | — | Exception |
| 6.2 | `EXTRACT_STORE` | Run Scenario | `SCEN_MAP_STORE_ERP` | — | Exception |
| 6.3 | `EXTRACT_ORDER` | Run Scenario | `SCEN_MAP_ORDER_ERP` | — | Exception |
| 6.4 | `EXTRACT_ORDER_LINE` | Run Scenario | `SCEN_MAP_ORDER_LINE_ERP` | — | Exception |
| 7 | `PREPARE_POS` | Run Scenario | `SCEN_POS_PREP` | `SKIP_POS <> 'Y'` | Exception |
| 8 | `INGEST_POS` | Case `POS_AVAILABLE` | `SCEN_MAP_POS_SALES` | `POS_AVAILABLE='Y'` | Exception |
| 9 | `REGISTER_FILES` | Run Scenario | `SCEN_REGISTER_FILES` | `POS_AVAILABLE='Y'` | WARN (no aborta por sí solo) |
| 10 | `DQ_CHECKS` | Run Scenario | `SCEN_DQ` | Siempre | Exception |
| 10.1 | `DQ_DECISION` | Case `DQ_CRITICAL` | — | `DQ_CRITICAL = 0` continúa; `>0` Exception | Exception |
| 11 | `LOAD_DIMENSIONS` | Case `DW_LOAD_IMPL` | — | `PACKAGE` u `ODI` | Exception |
| 11.1 | `DIM_CUSTOMER` | Run Scenario | `SCEN_LOAD_DIM_CUSTOMER_PKG` o `SCEN_MAP_DIM_CUSTOMER_SCD2` | Según rama | Exception |
| 11.2 | `DIM_PRODUCT` | Run Scenario | `SCEN_LOAD_DIM_PRODUCT_PKG` o `SCEN_MAP_DIM_PRODUCT_SCD2` | Según rama | Exception |
| 11.3 | `DIM_STORE` | Run Scenario | `SCEN_LOAD_DIM_STORE_PKG` o `SCEN_MAP_DIM_STORE_SCD1` | Según rama | Exception |
| 12 | `LOAD_FACT` | Case `DW_LOAD_IMPL` | `SCEN_LOAD_FACT_PKG` o `SCEN_MAP_FACT_SALES` | Según rama | Exception |
| 13 | `VERIFY` | Run Scenario | `SCEN_VERIFY` | Siempre | Exception |
| 13.1 | `VERIFY_DECISION` | Case `VERIFY_OK` | — | `VERIFY_OK='Y'` continúa | Exception |
| 14 | `WATERMARKS` | Run Scenario | `SCEN_WATERMARKS` | `VERIFY_OK='Y'` | Exception |
| 15 | `ARCHIVE` | Run Scenario | `SCEN_ARCHIVE` | `POS_AVAILABLE='Y'` | WARN |
| 16 | `END_AUDIT` | Run Scenario | `SCEN_AUDIT_END` | Siempre (éxito) | Exception |

> El paso 11 puede ser un Parallel Step dentro de cada rama para cargar las tres dimensiones en paralelo. No paralelizar customer/product/store si el modo es `PACKAGE` y los paquetes compiten por el mismo work schema/undo; medir antes. En `ODI` sí es seguro porque escriben tablas distintas. La tabla muestra los tres pasos; la decisión de paralelizar es de despliegue.

### 3.1 Por qué este orden

- **Staging antes de DQ:** `PKG_DQ.RUN_ALL` lee `S_*`; no se puede ejecutar antes.
- **DQ antes de dimensiones/hecho:** un CRITICAL no debe contaminar el DW.
- **Dimensiones antes del hecho:** FKs y point-in-time.
- **Verificación antes de watermarks:** si la reconciliación falla, no se avanza el watermark; el próximo run reprocesa.
- **Archivo/archivo POS después de verificación:** si el run falla, el archivo queda disponible para reintento; no se archiva como `LOADED` antes de tiempo.
- **END_AUDIT al final:** sólo después de que todo lo anterior terminó.

---

## 4. Escenarios y objetos

| Escenario | Origen | Qué hace |
|---|---|---|
| `SCEN_AUDIT_START` | Paquete `PKG_AUDIT_START` | Llama `PKG_ETL_AUDIT.START_RUN('NEXUS_ODI_DAILY', UPPER(#RUN_MODE), 'ODI:'||#RUN_TOKEN, host, pid, git)`; debe ser idempotente por token (si ya existe un run con ese `TRIGGERED_BY`, no crear otro) |
| `SCEN_PREFLIGHT` | Paquete `PKG_PREFLIGHT` | Verifica 5 paquetes válidos, `DIM_DATE > 3000`, fuentes si FULL; set `PREFLIGHT_OK` |
| `SCEN_PRUNE_STAGING` | Procedimiento | `NEXUS_STG.PKG_STG_ADMIN.PRUNE_ALL(30)` |
| `SCEN_MAP_CUSTOMER_CRM` | Mapping | `MAP_CUSTOMER_CRM` |
| `SCEN_MAP_PRODUCT_ERP` | Mapping | `MAP_PRODUCT_ERP` |
| `SCEN_MAP_STORE_ERP` | Mapping | `MAP_STORE_ERP` |
| `SCEN_MAP_ORDER_ERP` | Mapping | `MAP_ORDER_ERP` |
| `SCEN_MAP_ORDER_LINE_ERP` | Mapping | `MAP_ORDER_LINE_ERP` |
| `SCEN_POS_PREP` | Paquete `PKG_POS_PREP` | Valida/selecciona/concatenar archivo POS; set `POS_AVAILABLE`, `POS_SOURCE_FILE` |
| `SCEN_MAP_POS_SALES` | Mapping | `MAP_POS_SALES` |
| `SCEN_REGISTER_FILES` | Paquete `PKG_REGISTER_FILES` | SHA256/tamaño/filas + `REGISTER_FILE`; estado `NEW` |
| `SCEN_DQ` | Paquete `PKG_DQ_WRAPPER` | `DQ_CRITICAL := NEXUS_STG.PKG_DQ.RUN_ALL(#RUN_ID)`; registra `ETL_STEP` |
| `SCEN_LOAD_DIM_*_PKG` | Paquete `PKG_DW_PACKAGE` | Llama `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_*` |
| `SCEN_LOAD_FACT_PKG` | Paquete `PKG_DW_PACKAGE` | Llama `NEXUS_DW.PKG_DWH_LOAD.LOAD_FACT_SALES` |
| `SCEN_MAP_DIM_*` | Mapping | Mappings DW opcionales |
| `SCEN_MAP_FACT_SALES` | Mapping | `MAP_FACT_SALES` |
| `SCEN_VERIFY` | Paquete `PKG_VERIFY` | Ejecuta las comprobaciones de `90_verify_run.sql`; set `VERIFY_OK` |
| `SCEN_WATERMARKS` | Paquete `PKG_WATERMARKS` | `SET_WATERMARK` por entidad con filas; nunca retrocede un watermark |
| `SCEN_ARCHIVE` | Paquete `PKG_ARCHIVE` | Archiva POS, actualiza `FILE_REGISTRY`, escribe manifest |
| `SCEN_AUDIT_END` | Paquete `PKG_AUDIT_END` | Calcula `ROWS_TOTAL = COUNT(*) FROM FCT_SALES WHERE RUN_ID=#RUN_ID` y llama `END_RUN(#RUN_ID,'SUCCESS',#ROWS_TOTAL,NULL)` |
| `SCEN_AUDIT_FAIL` | Paquete `PKG_AUDIT_FAIL` | `LOG_ERROR` + `END_RUN(...,'FAILED',...)` |

Los paquetes `PKG_*` son envoltorios delgados; no reimplementan DQ, SCD2 ni el hecho. Su única lógica nueva es la orquestación y el mapeo de variables. Si se prefiere evitar nuevos paquetes, se pueden usar procedimientos ODI con el mismo SQL; la separación en paquetes facilita pruebas y reutilización.

### 4.1 `SCEN_DQ` en detalle

```sql
-- Paso SQL del paquete (o procedimiento ODI)
SELECT NEXUS_STG.PKG_DQ.RUN_ALL(#RUN_ID) FROM DUAL;
-- Set Variable: DQ_CRITICAL = resultado
```

`PKG_DQ.RUN_ALL` devuelve el número de reglas CRITICAL fallidas, no el número de filas. Si `DQ_CRITICAL > 0`, el load plan ejecuta el Exception step y **no** carga dimensiones/hecho. Esto replica el exit code 2 del pipeline Bash.

### 4.2 `SCEN_WATERMARKS` en detalle

Para cada entidad, sólo si el paso de staging cargó filas:

```sql
-- CRM
SELECT TO_CHAR(MAX(SRC_UPDATED_AT),'YYYY-MM-DD HH24:MI:SS')
  FROM NEXUS_STG.S_CUSTOMER WHERE BATCH_RUN_ID = #RUN_ID;
-- -> SET_WATERMARK('MYSQL','CRM.CUSTOMERS', valor, #RUN_ID)

-- ERP products/stores/orders/order_lines: idem con su tabla y entidad
-- POS
SELECT TO_CHAR(MAX(SALE_DATE),'YYYY-MM-DD')
  FROM NEXUS_STG.S_POS_SALES WHERE BATCH_RUN_ID = #RUN_ID;
-- -> SET_WATERMARK('LEGACY_POS','POS.SALES', valor, #RUN_ID)
```

Si el `MAX` es NULL (no hubo filas), no llamar `SET_WATERMARK`; mantener el watermark anterior. Es la misma regla de `steps.sh` (`ROWS_* > 0`).

Además, **nunca retroceder** el watermark: leer el valor actual con `NEXUS_CTL.PKG_ETL_AUDIT.GET_WATERMARK`, comparar y llamar `SET_WATERMARK` sólo si el valor nuevo es mayor. Si es igual o menor, conservar el actual y registrar el hecho. Esto evita que una reextracción de cabeceras con timestamps viejos haga que el próximo run vuelva a escanear filas ya procesadas; el `steps.sh` actual implementa esta comparación.

### 4.3 `SCEN_VERIFY` en detalle

La verificación debe replicar `sql/oracle/verify/90_verify_run.sql`:

1. El run existe.
2. No hay reglas CRITICAL con `STATUS='FAIL'`.
3. Una sola versión corriente por cliente; `VALID_FROM <= VALID_TO` en customer/product.
4. No hay hechos con `PRODUCT_KEY=-1` o `STORE_KEY=-1`.
5. Reconciliación de `NET_AMOUNT` por fuente (ERP/POS) con tolerancia 0.05.
6. Reconciliación de conteos por fuente.

Opciones de implementación:

- **Recomendada:** extraer el bloque PL/SQL de `90_verify_run.sql` a un paquete `NEXUS_CTL.PKG_VERIFY` (o `NEXUS_ODI.PKG_VERIFY`) y llamarlo desde Bash y ODI. Evita duplicación, pero requiere cambiar el esquema (fuera de esta carpeta).
- **Sin tocar el esquema:** `SCEN_VERIFY` ejecuta el mismo bloque PL/SQL como procedimiento ODI. Es duplicación controlada; hay que mantenerlo sincronizado con el script. Documentar esta deuda.
- **Con SQL*Plus en el agente:** `OdiOSCommand` ejecuta `sqlplus -S ... @90_verify_run.sql #RUN_ID` y se evalúa el código de salida. Requiere SQL*Plus, wallet/credenciales y la ruta del script en el agente; no siempre está disponible.

En cualquier caso, si la verificación falla, `VERIFY_OK='N'` y el load plan aborta antes de watermarks. El run queda `FAILED`.

---

## 5. Manejo de fallos y excepciones

### 5.1 Exception step `AUDIT_FAILURE`

Se define en la pestaña **Exceptions** y se asocia a los pasos críticos (o a la raíz serial). Contiene:

1. `SCEN_AUDIT_FAIL`:
   - `NEXUS_CTL.PKG_ETL_AUDIT.LOG_ERROR(#RUN_ID, NULL, 'CRITICAL', 'ODI_LOAD_PLAN_FAILED', '<mensaje>', NULL)`
   - `NEXUS_CTL.PKG_ETL_AUDIT.END_RUN(#RUN_ID, 'FAILED', 0, '<mensaje>')`
2. Opcional `SCEN_NOTIFY` con `OdiSendMail`.
3. El Exception step debe terminar en error para que el load plan no se marque como exitoso. Configurar **Exception Behavior = Run Exception and Raise** en el paso asociado.

El mensaje no debe inventar el error exacto si no se capturó. Usar un texto genérico con el nombre del paso y el session ID de ODI; el detalle está en Operator:

```text
ODI load plan LOAD_NEXUS_DAILY failed; see Operator session <session_id> and agent log
```

Si se quiere el mensaje del paso anterior, usar la API de sustitución de ODI para el log del paso (verificar el método exacto en la versión; no hardcodear una API no comprobada).

### 5.2 Matriz de fallos

| Fallo | Detección | Acción | Estado final |
|---|---|---|---|
| `START_RUN` falla | escenario en error | Exception; no hay `RUN_ID` que cerrar; log en agente | Load plan Error |
| Preflight falla | `PREFLIGHT_OK='N'` | Exception; `END_RUN FAILED` | `FAILED` |
| Mapping de staging falla | sesión ODI en error | Exception; `END_RUN FAILED` | `FAILED` |
| POS no existe (incremental, fecha no explícita) | `POS_AVAILABLE='N'` | Case skip; continúa sin POS | `SUCCESS` (si el resto OK) |
| POS inválido | `SCEN_POS_PREP` error | Exception; no cargar POS | `FAILED` |
| DQ CRITICAL > 0 | `DQ_CRITICAL>0` | Exception; no dimensiones/hecho | `FAILED` |
| DQ WARN | `DQ_RESULT.STATUS='WARN'` | Continúa; POS quarantineado | `SUCCESS` con WARN |
| Dimensión falla | sesión en error | Exception; no hecho | `FAILED` |
| Hecho falla | sesión en error | Exception; no verify/watermarks | `FAILED` |
| Verificación falla | `VERIFY_OK='N'` | Exception; no watermarks | `FAILED` |
| Watermark falla | sesión en error | Exception; datos ya cargados, run `FAILED` | `FAILED` |
| Archivo POS no se puede archivar | sesión en error | WARN; no abortar el run | `SUCCESS` con warning |
| `END_RUN` falla | sesión en error | Exception; run queda `RUNNING` (corregir manualmente) | Load plan Error |

### 5.3 Códigos de salida equivalentes

El wrapper `run_scenario.sh` normaliza el resultado del load plan a:

- `0`: éxito.
- `4`: fallo ODI (incluye DQ/verificación, porque el load plan termina en error).
- `5`: timeout del wrapper.
- `2`: error de uso del wrapper.
- `3`: configuración/entorno incompleto.

Los códigos 2/3 del pipeline Bash (DQ crítica/reconciliación) no se propagan como códigos separados por ODI; se distinguen en `ETL_RUN.ERROR_MESSAGE`, en `DQ_RESULT` y en el resultado de la verificación. Si se necesita paridad exacta, el wrapper puede consultar Oracle después del fallo y mapear el estado; documentarlo como extensión.

---

## 6. Reinicio

### 6.1 Restart del load plan

- **Serial Step raíz:** `Restart Type = Restart from failure`. Al reiniciar, no se repite `START_AUDIT` si ya está en `SUCCESS`; se retoma desde el paso fallido.
- **Parallel Step ERP:** `Restart Type = Restart from failed children`; no repetir los mappings que ya terminaron.
- **Run Scenario de mappings:** `Restart from new session` (default). Los mappings son idempotentes por merge; una nueva sesión es más segura que restaurar una sesión con transacciones abiertas.
- **Run Scenario de paquetes DW:** `Restart from new session`; el paquete también es idempotente (merge/SCD2).
- **Case steps:** no tienen restart propio; el hijo define el comportamiento.

### 6.2 Reglas de idempotencia

- Staging: merge por `BATCH_RUN_ID + clave de negocio`; el `PRUNE_STAGING` sólo ocurre al inicio. Si se reinicia desde un paso posterior, el staging contiene el batch parcial; los merges completan lo faltante. DQ se vuelve a ejecutar si el reinicio es antes de DQ; si se reinicia después, no se re-ejecuta y el hecho usa el staging ya validado.
- Dimensiones: merge/SCD2 por clave de negocio; no crear duplicados.
- Hecho: merge por `SOURCE_SYSTEM+SOURCE_DOC_ID`.
- POS: merge por `BATCH_RUN_ID+SALE_DATE+STORE_CODE+SKU`; si se reejecuta el mismo archivo, no duplica. Si el archivo se archiva antes de un reinicio, el paso `PREPARE_POS` debe volver a dejarlo disponible; no mover el archivo a archive hasta que el run esté en `SUCCESS`.
- Watermarks: sólo se actualizan al final; un reinicio antes de `WATERMARKS` no avanza el watermark.

### 6.3 Cuándo NO reiniciar

- Si el fallo fue por datos (DQ CRITICAL, verificación), corregir el origen o el archivo y ejecutar un run nuevo; reiniciar el mismo run no corrige el dato y puede dejar `ETL_RUN` con un estado inconsistente.
- Si el fallo fue por `START_RUN` o por el repositorio ODI, reiniciar el load plan puede duplicar runs; revisar `ETL_RUN` y limpiar antes.
- Si dos instancias del load plan corren a la vez, el control de concurrencia debe impedirlo; no reiniciar en paralelo.

---

## 7. Concurrencia

Configurar en el load plan:

- **Limit Concurrent Executions:** activado.
- **Violation Behavior:** `Raise Execution Error` (no `Wait`), para que un segundo scheduler no quede esperando indefinidamente.
- El pipeline Bash usa `flock`; ODI usa el control de concurrencia del load plan. Son mecanismos equivalentes, no se combinan.

Si se necesita ejecutar full e incremental a la vez (no recomendado), usar load plans distintos y staging distinto; el diseño actual comparte `NEXUS_STG` y no lo soporta.

---

## 8. Notificaciones

### 8.1 Dentro de ODI

- `OdiSendMail` en el Exception step y/o al final del run. Requiere configurar SMTP en el agente; los parámetros exactos (`-MAILHOST`, `-FROM`, `-TO`, `-SUBJECT`, `-BODY`, autenticación) varían por versión. Verificar la ayuda del tool.
- No incluir contraseñas ni datos personales en el cuerpo del correo. Incluir `RUN_ID`, `RUN_MODE`, `RUN_DATE`, estado y un resumen de DQ.
- Si no hay SMTP, no inventar un envío: dejar la notificación al scheduler externo.

### 8.2 Fuera de ODI

El scheduler (cron, Airflow, Control-M, etc.) puede consultar:

```sql
SELECT RUN_ID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
       ROWS_LOADED, ERROR_MESSAGE
  FROM NEXUS_CTL.VW_RUNS
 WHERE RUN_ID = :run_id;
```

y alertar si `STATUS <> 'SUCCESS'`. Esto es más robusto que depender de SMTP y funciona igual para Bash y ODI.

---

## 9. Integración con auditoría y DQ

### 9.1 `ETL_RUN`

- `START_RUN` se llama una vez, con `PIPELINE='NEXUS_ODI_DAILY'`, `RUN_MODE`, `TRIGGERED_BY='ODI:'||token`, host, pid y git commit.
- `END_RUN` se llama una vez, con `SUCCESS` o `FAILED`. `ROWS_LOADED` = `COUNT(*)` de `FCT_SALES` del run (no la suma de staging).
- Si el load plan se cancela, el Exception step debe intentar `END_RUN('ABORTED')`; si el agente muere, el run queda `RUNNING` y hay que cerrarlo manualmente o con un proceso de limpieza. Documentarlo.

### 9.2 `ETL_STEP`

Para no duplicar el log técnico de ODI, se registran **hitos de negocio**:

| `STEP_NAME` | `STEP_ORDER` | Cuándo |
|---|---:|---|
| `PREFLIGHT` | 1 | `SCEN_PREFLIGHT` |
| `DQ_CHECKS` | 13 | `SCEN_DQ` |
| `VERIFY_RECONCILIATION` | 18 | `SCEN_VERIFY` |
| `UPDATE_WATERMARKS` | 19 | `SCEN_WATERMARKS` |
| `ARCHIVE_FILES` | 20 | `SCEN_ARCHIVE` |

El detalle por mapping queda en ODI Operator (`SNP_SESSION`/`SNP_SESS_TASK`), con session ID, tarea, SQL generado, filas y errores. Los `STEP_ORDER` de los hitos se conservan iguales a los del pipeline Bash (13, 18, 19, 20) para que el dashboard y las consultas existentes no cambien. Si se requiere paridad 1:1 con los 20 `ETL_STEP` del Bash, envolver cada Run Scenario con `PRC_STEP_BEGIN`/`PRC_STEP_END`; es posible, pero agrega dos sesiones por paso y no aporta al negocio. La decisión por defecto es hitos + Operator.

### 9.3 `ETL_ERROR`

`SCEN_AUDIT_FAIL` inserta un `LOG_ERROR` con:

- `SEVERITY='CRITICAL'`
- `ERROR_CODE='ODI_LOAD_PLAN_FAILED'` (o un código más específico por paso)
- `MESSAGE` con el paso y el session ID
- `DETAILS` opcional con el texto del log de ODI (si se puede obtener de forma confiable)

No inventar el mensaje: si no se captura, el detalle está en el archivo de log del agente y en Operator.

### 9.4 `DQ_RESULT`

`PKG_DQ.RUN_ALL` ya inserta una fila por regla con `RUN_ID`, `STATUS`, `RECORDS_CHECKED`, `RECORDS_FAILED` y `SAMPLE_KEYS`. ODI no reimplementa esas reglas. El load plan sólo lee el valor de retorno (`DQ_CRITICAL`) para decidir. El dashboard sigue leyendo `VW_DQ_RESULTS` sin cambios.

### 9.5 `WATERMARK`

Se actualiza al final, sólo si `VERIFY_OK='Y'`. Si el run falla después de actualizar un watermark (por ejemplo, falla el archivado), el watermark ya avanzó; por eso el archivado es WARN y no crítico. Si falla la actualización de un watermark, el run queda `FAILED` y el próximo run reprocesa desde el watermark anterior; los merges evitan duplicados.

### 9.6 `FILE_REGISTRY`

A diferencia del pipeline Bash, la ruta ODI extrae CRM/ERP directamente por JDBC y no genera archivos `.dat`; por eso `FILE_REGISTRY` sólo registra el POS. Si se usa un LKM file-based para CRM/ERP, registrar también esos archivos con la misma API.

Para POS:

- `REGISTER_FILE` con `SOURCE_SYSTEM='LEGACY_POS'`, `FILE_NAME`, `DIRECTION='IN'`, SHA256, tamaño, filas, `STATUS='NEW'`.
- Tras la carga: `UPDATE_FILE_STATUS(id,'LOADED')`.
- Tras archivar: `UPDATE_FILE_STATUS(id,'ARCHIVED')`.
- Si el archivo se rechaza: `REJECTED` y `LOG_ERROR`.

---

## 10. Pruebas del load plan

### 10.1 Full

1. Ejecutar `make db-reinstall` (o equivalente) para un entorno limpio.
2. Cargar seeds (`make seed`).
3. Ejecutar `LOAD_NEXUS_DAILY` con `RUN_MODE=FULL`, `DW_LOAD_IMPL=PACKAGE`.
4. Verificar:
   - `ETL_RUN.STATUS='SUCCESS'`.
   - `S_CUSTOMER=250`, `S_PRODUCT=800`, `S_STORE=40`, `S_ORDER=4000`, `S_ORDER_LINE=12058`.
   - `DIM_CUSTOMER` corriente=250 + unknown; `DIM_PRODUCT`=800 + unknown; `DIM_STORE`=40 + unknown.
   - `FCT_SALES` sin `PRODUCT_KEY=-1`/`STORE_KEY=-1`.
   - Reconciliación de importes/conteos OK.
   - Watermarks con los valores esperados.

### 10.2 Incremental

1. Aplicar `scripts/demo_incremental.sh` (o cambios manuales) en MySQL/PostgreSQL y crear el POS del día.
2. Ejecutar `RUN_MODE=INCREMENTAL`, `RUN_DATE=<fecha>`.
3. Verificar que sólo se procesan filas con `updated_at >= watermark` y el archivo POS de la fecha.
4. Verificar que un segundo run sin cambios produce 0 nuevas versiones SCD2 y no duplica hechos.
5. Verificar que el watermark avanza sólo después de la verificación.

### 10.3 DQ negativa

- Insertar un cliente con `DOC_NUMBER` duplicado en MySQL → DQ CRITICAL → run `FAILED`, sin dimensiones/hecho nuevos.
- Insertar una línea con `PRODUCT_ID` inexistente → DQ CRITICAL → run `FAILED`.
- Insertar un POS con `NET <> GROSS - DISCOUNT` → DQ WARN → fila quarantineada, run continúa.
- Insertar un POS con `QUANTITY <= 0` → WARN/quarantine.
- Insertar un POS con fecha futura → WARN/quarantine.

### 10.4 SCD2

- Cambiar `city` de un cliente → nueva versión, una corriente, `VALID_TO` correcto.
- Cambiar `doc_number` → nueva versión SCD2; el hash actualizado incluye `DOC_TYPE`/`DOC_NUMBER`. Verificar que la versión vieja queda expirada y la nueva corriente.
- Dos cambios en el mismo segundo → `GREATEST` evita `VALID_TO < VALID_FROM`; verificar.
- Re-ejecutar sin cambios → 0 nuevas versiones.

### 10.5 POS

- Sin archivo, incremental, fecha no explícita → `POS_AVAILABLE=N`, run `SUCCESS` sin POS.
- Sin archivo, fecha explícita → run `FAILED`.
- Archivo con 8 campos → rechazo claro, no carga parcial.
- Archivo con moneda inválida → rechazo.
- Archivo concatenado de varios días → cada fila conserva su fecha; `SOURCE_FILE` etiqueta el conjunto.

### 10.6 Reinicio

- Forzar un fallo en `LOAD_FACT` (por ejemplo, FK) y reiniciar desde el paso fallido; verificar que no se duplican dimensiones ni hechos.
- Forzar un fallo en `VERIFY`; verificar que los watermarks no avanzaron.
- Matar el agente durante un mapping; reiniciar el load plan; verificar que el staging merge no duplica y que el run anterior queda `FAILED`/`ABORTED`.

### 10.7 Modo ODI

- Ejecutar `DW_LOAD_IMPL=ODI` sobre el mismo input que `PACKAGE`.
- Comparar dimensiones/hecho según [`../mappings/README.md`](../mappings/README.md), sección 11.
- Si hay diferencias, no cambiar el test: corregir el mapping o documentar la diferencia aceptada.

---

## 11. Limitaciones y decisiones abiertas

- **`RUN_ID` refresh:** depende de que la versión permita `#RUN_TOKEN` en el refresh SQL de una variable de load plan. Si no, usar una variable global o un procedimiento que la setee; documentar la variante.
- **Idempotencia de `START_AUDIT`:** `START_RUN` siempre inserta un run nuevo. `SCEN_AUDIT_START` debe consultar primero `VW_RUNS` por `TRIGGERED_BY='ODI:'||#RUN_TOKEN` y reutilizar el run existente si el load plan se reinicia desde el inicio. Si no se implementa, reiniciar desde el inicio crea un run huérfano `RUNNING`; limpiarlo o evitar ese tipo de restart.
- **Fallo en `START_AUDIT`:** si no hay `RUN_ID`, el Exception step no puede cerrar un run; debe registrar el error en el log del agente y terminar el load plan en error. No inventar un `RUN_ID`.
- **`ETL_STEP`:** se registran hitos, no los 20 pasos del Bash. La paridad 1:1 require envolver cada paso; no se implementa por defecto para no duplicar el log de ODI.
- **Verificación:** el bloque de `90_verify_run.sql` se duplica si no se extrae a un paquete. Es una deuda técnica consciente; la opción recomendada es crear `PKG_VERIFY` y usarlo desde ambos motores.
- **Notificaciones:** `OdiSendMail` depende de SMTP; no se asume configurado. El scheduler externo puede alertar con `VW_RUNS`.
- **Oracle 23ai:** verificar certificación de la versión de ODI. Si no está certificada, usar 19c/21c para la práctica.
- **POS y external table:** `LKM File to Oracle (EXTERNAL TABLE)` requiere que el archivo esté en un directorio visible por Oracle; si el archivo está en el host del agente, usar SQLLDR o File to SQL. No mezclar rutas.
- **Concurrencia:** el load plan no debe correr dos veces; el staging es compartido. El control de concurrencia es obligatorio.
- **Reinicio con sesiones ODI:** las transacciones abiertas no se recuperan; los mappings se reinician como sesión nueva y se apoyan en merge. No usar “restart from failed task” en mappings con transacciones largas sin probarlo.

---

## 12. Checklist de aceptación del load plan

- [ ] `LOAD_NEXUS_DAILY` existe, versión exportable, con pasos y Exception step.
- [ ] Variables `RUN_ID`, `RUN_MODE`, `RUN_DATE`, `RUN_TOKEN`, `DQ_CRITICAL`, `POS_AVAILABLE`, `DW_LOAD_IMPL` declaradas.
- [ ] `RUN_ID` se refresca después de `START_AUDIT` y llega a todos los pasos.
- [ ] `START_AUDIT`/`END_AUDIT` escriben en `ETL_RUN`; el run termina `SUCCESS` o `FAILED`.
- [ ] DQ CRITICAL aborta antes de dimensiones/hecho.
- [ ] Verificación falla antes de watermarks.
- [ ] Watermarks sólo avanzan con run exitoso.
- [ ] POS ausente se skipea; POS inválido falla.
- [ ] Reintento no duplica staging, dimensiones ni hecho.
- [ ] Control de concurrencia activado.
- [ ] Operator muestra el load plan run, los pasos y las sesiones hijas.
- [ ] Logs del agente y `ETL_RUN`/`ETL_ERROR` coinciden en timestamps y estado.
- [ ] Evidencias capturadas según [`../evidence-checklist.md`](../evidence-checklist.md).
