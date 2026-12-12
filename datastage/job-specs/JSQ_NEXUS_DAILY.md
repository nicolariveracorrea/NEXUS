# JSQ_NEXUS_DAILY

**Tipo:** Sequence job (Job Sequence)  
**Carpeta sugerida:** `Jobs/00_Control`  
**Propósito:** orquestar la corrida diaria de NEXUS en DataStage con parámetros, orden, manejo de fallos y auditoría.  
**Parámetros obligatorios:** `RUN_ID`, `RUN_MODE`, `RUN_DATE`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Ejecutar la misma secuencia lógica que `scripts/orchestrate.sh`:

```text
PREFLIGHT
→ PRUNE_STAGING (opcional)
→ LD_CUSTOMER
→ LD_ORDER_ERP
→ LD_SALES_LEGACY (opcional)
→ DQ_CHECKS
→ DIM_CUSTOMER
→ DIM_PRODUCT
→ DIM_STORE
→ FACT_SALES
→ RECONCILE
→ UPDATE_WATERMARKS
→ END_RUN
```

Si una actividad falla, la secuencia aborta y ejecuta `JOB_UTL_FAIL_RUN`; no se ejecutan dimensiones/hechos posteriores ni se avanzan watermarks.

## 2. Parámetros de la secuencia

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | Identificador de `NEXUS_CTL.ETL_RUN`; se pasa a todos los jobs |
| `RUN_MODE` | String | Sí | `INCREMENTAL` | `FULL` o `INCREMENTAL` |
| `RUN_DATE` | String | Sí | `1970-01-01` | Fecha lógica `YYYY-MM-DD`; selecciona POS incremental |
| `WM_CRM` | String | No | `1970-01-01 00:00:00` | Watermark CRM |
| `WM_PRODUCT` | String | No | `1970-01-01 00:00:00` | Watermark productos |
| `WM_STORE` | String | No | `1970-01-01 00:00:00` | Watermark tiendas |
| `WM_ORDER` | String | No | `1970-01-01 00:00:00` | Watermark pedidos |
| `WM_ORDER_LINE` | String | No | `1970-01-01 00:00:00` | Watermark líneas |
| `POS_FILE_PATTERN` | String/Path | No | `/nexus/data/pos/sales_pos_*.csv` | Archivo/patrón POS |
| `SKIP_POS` | Integer | No | `0` | `1` omite el job POS |
| `SKIP_PRUNE` | Integer | No | `0` | `1` omite el prune |
| `ERROR_MESSAGE` | String | No | `JSQ_NEXUS_DAILY failed` | Mensaje para `JOB_UTL_FAIL_RUN` |

El parameter set recomendado es `PS_NEXUS_DAILY` (ver README principal). `RUN_ID=0` y `RUN_DATE=1970-01-01` son centinelas inválidos: `JOB_UTL_PREFLIGHT` los rechaza.

## 3. Actividades de la secuencia

| Orden | Actividad | Tipo | Job | Condición | Parámetros que recibe |
|---|---|---|---|---|---|
| 1 | `ACT_PREFLIGHT` | Job Activity | `JOB_UTL_PREFLIGHT` | siempre | `RUN_ID`, `RUN_MODE`, `RUN_DATE` |
| 2 | `ACT_PRUNE` | Job Activity | `JOB_UTL_PRUNE_STAGING` | `SKIP_PRUNE = 0` | `RUN_ID` |
| 3 | `ACT_LD_CUSTOMER` | Job Activity | `JOB_LD_CUSTOMER_CRM` | siempre | `RUN_ID`, `RUN_MODE`, `WM_CRM` |
| 4 | `ACT_LD_ERP` | Job Activity | `JOB_LD_ORDER_ERP` | siempre | `RUN_ID`, `RUN_MODE`, `WM_PRODUCT`, `WM_STORE`, `WM_ORDER`, `WM_ORDER_LINE` |
| 5 | `ACT_LD_POS` | Job Activity | `JOB_LD_SALES_LEGACY` | `SKIP_POS = 0` | `RUN_ID`, `RUN_MODE`, `RUN_DATE`, `POS_FILE_PATTERN` |
| 6 | `ACT_DQ` | Job Activity | `JOB_UTL_DQ_CHECKS` | siempre | `RUN_ID` |
| 7 | `ACT_DIM_CUSTOMER` | Job Activity | `JOB_DW_DIM_CUSTOMER_SCD2` | siempre | `RUN_ID` |
| 8 | `ACT_DIM_PRODUCT` | Job Activity | `JOB_DW_DIM_PRODUCT_SCD2` | siempre | `RUN_ID` |
| 9 | `ACT_DIM_STORE` | Job Activity | `JOB_DW_DIM_STORE_SCD1` | siempre | `RUN_ID` |
| 10 | `ACT_FACT` | Job Activity | `JOB_DW_FACT_SALES` | siempre | `RUN_ID` |
| 11 | `ACT_RECONCILE` | Job Activity | `JOB_UTL_RECONCILE` | siempre | `RUN_ID` |
| 12 | `ACT_WATERMARKS` | Job Activity | `JOB_UTL_UPDATE_WATERMARKS` | siempre | `RUN_ID` |
| 13 | `ACT_END_RUN` | Job Activity | `JOB_UTL_END_RUN` | siempre | `RUN_ID` |
| E1 | `ACT_FAIL_RUN` | Exception handler / Job Activity | `JOB_UTL_FAIL_RUN` | cualquier fallo | `RUN_ID`, `ERROR_MESSAGE` |
| E2 | `ACT_TERMINATOR` | Terminator | — | después de E1 | — |

### 3.1 Condiciones

- `ACT_PRUNE`: use un stage **Condition** (o “Nested Condition”) con expresión `SKIP_PRUNE = 0`. Si es falsa, la actividad se omite y la secuencia continúa.
- `ACT_LD_POS`: misma mecánica con `SKIP_POS = 0`.
- No use un `Job Activity` con “run if” mal escrito; valide la expresión en Designer. Un `SKIP_POS` distinto de `0/1` debe ser rechazado por `JOB_UTL_PREFLIGHT`.

### 3.2 Enlaces

- El flujo normal es secuencial: `ACT_PREFLIGHT → ACT_PRUNE → ... → ACT_END_RUN`.
- Cada Job Activity debe tener la propiedad de fallo “abortar la secuencia si la actividad falla” (o el equivalente de su versión). No deje que un fallo continúe al siguiente job.
- El manejador de excepción debe ser único y desembocar en `ACT_FAIL_RUN`; después, `ACT_TERMINATOR` con estado de fallo. No agregue un `Terminator` de éxito en el camino de excepción.

## 4. Mapeo de parámetros a los jobs hijos

En cada Job Activity, abra la pestaña de parámetros y mapee explícitamente:

| Job hijo | `RUN_ID` | `RUN_MODE` | `RUN_DATE` | Otros |
|---|---|---|---|---|
| `JOB_UTL_PREFLIGHT` | `RUN_ID` | `RUN_MODE` | `RUN_DATE` | — |
| `JOB_UTL_PRUNE_STAGING` | `RUN_ID` | — | — | — |
| `JOB_LD_CUSTOMER_CRM` | `RUN_ID` | `RUN_MODE` | — | `WM_CRM` |
| `JOB_LD_ORDER_ERP` | `RUN_ID` | `RUN_MODE` | — | `WM_PRODUCT`, `WM_STORE`, `WM_ORDER`, `WM_ORDER_LINE` |
| `JOB_LD_SALES_LEGACY` | `RUN_ID` | `RUN_MODE` | `RUN_DATE` | `POS_FILE_PATTERN` |
| `JOB_UTL_DQ_CHECKS` | `RUN_ID` | — | — | — |
| `JOB_DW_DIM_CUSTOMER_SCD2` | `RUN_ID` | — | — | — |
| `JOB_DW_DIM_PRODUCT_SCD2` | `RUN_ID` | — | — | — |
| `JOB_DW_DIM_STORE_SCD1` | `RUN_ID` | — | — | — |
| `JOB_DW_FACT_SALES` | `RUN_ID` | — | — | — |
| `JOB_UTL_RECONCILE` | `RUN_ID` | — | — | — |
| `JOB_UTL_UPDATE_WATERMARKS` | `RUN_ID` | — | — | — |
| `JOB_UTL_END_RUN` | `RUN_ID` | — | — | — |
| `JOB_UTL_FAIL_RUN` | `RUN_ID` | — | — | `ERROR_MESSAGE` |

No confíe en la herencia implícita de parámetros: DataStage no propaga automáticamente todos los valores a los jobs hijos. Un `RUN_ID` vacío en un hijo es un fallo de configuración, no un caso de negocio.

## 5. Orden y dependencias

1. **Preflight** valida que `RUN_ID` exista en `ETL_RUN`, que `RUN_DATE` sea válido, que `DIM_DATE` tenga datos y que las tablas de staging sean accesibles. Si falla, no se toca staging.
2. **Prune** trunca staging y limpia rechazos antiguos (`PKG_STG_ADMIN.PRUNE_ALL(30)`). Es opcional; si se omite, los lotes anteriores permanecen y los `DELETE` por `RUN_ID` siguen protegiendo la corrida actual.
3. **Extracción/staging** carga las seis tablas. Si una falla, no se ejecuta DQ ni el DW.
4. **DQ** evalúa reglas CRITICAL/WARN. Una CRITICAL aborta; las WARN se registran y POS se mueve a `STG_REJECT`.
5. **Dimensiones** se cargan en orden cliente → producto → tienda. El orden entre cliente/producto no es funcionalmente obligatorio, pero es determinista y coincide con Bash.
6. **Fact** requiere las tres dimensiones cargadas; si falta tienda/producto, la reconciliación fallará.
7. **Reconcile** replica `90_verify_run.sql`: DQ, SCD2, unknown keys, montos y conteos. Si falla, no se actualizan watermarks.
8. **Watermarks** solo avanzan después de una reconciliación exitosa.
9. **End Run** marca `ETL_RUN='SUCCESS'` con el conteo de hechos de la corrida. Si falla, la secuencia falla y el manejador de excepción intenta marcar `FAILED`; el `RUN_ID` no se puede perder.

## 6. Manejo de fallos

### 6.1 Comportamiento esperado

- Cualquier Job Activity que retorne fallo debe abortar la secuencia. No use “continuar en caso de error”.
- El manejador de excepción ejecuta `JOB_UTL_FAIL_RUN`:
  - cierra pasos `RUNNING` de la corrida con `END_STEP('FAILED',...)`;
  - registra `ETL_ERROR` con `SEVERITY='CRITICAL'`, `ERROR_CODE='DS_SEQUENCE_FAILED'`;
  - marca `ETL_RUN='FAILED'` con `END_RUN`.
- Después del manejador, un `Terminator` corta la secuencia con estado de fallo. `dsjob -run ... -wait` retorna un código distinto de 0 y Director muestra la actividad fallida.
- Si el fallo ocurre en `JOB_UTL_PREFLIGHT` antes de que exista una fila `ETL_RUN`, `JOB_UTL_FAIL_RUN` también fallará; el error real queda en Director. El wrapper debe validar `RUN_ID` antes de invocar la secuencia.

### 6.2 Reintentos

- No configure reintentos automáticos infinitos. Un reintento puede duplicar trabajo si el job anterior sigue corriendo.
- Para reintentar una corrida fallida:
  1. preserve los **mismos** `RUN_ID`, `RUN_MODE`, `RUN_DATE` y `WM_*` que usó la corrida original;
  2. haga `dsjob -run -mode RESET -wait <proyecto> JSQ_NEXUS_DAILY` si el estado de la secuencia lo requiere;
  3. vuelva a ejecutar con el mismo `RUN_ID`.
- Los jobs de staging borran su lote por `RUN_ID`; dimensiones/hechos son idempotentes; los watermarks solo avanzan al final. No invente un `RUN_ID` nuevo para “arreglar” una falla: perdería la trazabilidad.
- Si la falla ocurrió después de `UPDATE_WATERMARKS` pero antes de `END_RUN`, use los watermarks originales, no los ya avanzados, para que la reejecución procese el mismo lote.

### 6.3 Cancelación

- `dsjob -stop` detiene la secuencia; el estado queda abortado. Use `JOB_UTL_FAIL_RUN` manualmente o deje que el scheduler cierre la corrida.
- No cancele a mitad de un `PKG_DWH_LOAD` si puede evitarlo; el paquete commitea por dimensión/fact y un cancel abrupto puede dejar una dimensión actualizada y el fact no. La reejecución idempotente lo corrige, pero la evidencia debe explicar el estado.

## 7. Full e incremental

- **Full:** `RUN_MODE=FULL`; los jobs de staging ignoran watermarks y extraen todo. `ACT_PRUNE` suele estar activo. POS carga el patrón configurado; si es `sales_pos_*.csv`, puede incluir hoy (diferencia con Bash).
- **Incremental:** `RUN_MODE=INCREMENTAL`; cada job usa su `WM_*`. POS usa el archivo exacto de `RUN_DATE` (el wrapper lo construye). Si el archivo no existe, `SKIP_POS=1` o `Missing file mode=OK` según la política.
- **Watermarks:** se leen antes de la corrida (wrapper/scheduler) y se pasan como parámetros. La secuencia no consulta `NEXUS_CTL.WATERMARK` para decidir; solo `JOB_UTL_UPDATE_WATERMARKS` los actualiza al final.
- **Full POS:** si quiere el comportamiento Bash “hasta ayer”, pase un `POS_FILE_PATTERN` restringido o un archivo-lista; no use `*` sin revisar.

## 8. Criterios de aceptación de la secuencia

1. `JOB_UTL_PREFLIGHT` terminó OK y validó `RUN_ID`/`RUN_DATE`.
2. `JOB_LD_CUSTOMER_CRM`, `JOB_LD_ORDER_ERP` y (si aplica) `JOB_LD_SALES_LEGACY` terminaron OK.
3. `JOB_UTL_DQ_CHECKS` terminó OK; no hay `DQ_RESULT` con `SEVERITY='CRITICAL' AND STATUS='FAIL'` para el `RUN_ID`.
4. Los tres jobs de dimensión y `JOB_DW_FACT_SALES` terminaron OK.
5. `JOB_UTL_RECONCILE` terminó OK; `90_verify_run.sql`/`scripts/verify.sh` imprime `VERIFICATION PASSED` para el mismo `RUN_ID`.
6. `JOB_UTL_UPDATE_WATERMARKS` terminó OK y `VW_WATERMARKS` muestra los nuevos valores con `LAST_RUN_ID=RUN_ID`.
7. `JOB_UTL_END_RUN` dejó `ETL_RUN.STATUS='SUCCESS'`, `ROWS_LOADED` = conteo de `FCT_SALES` de la corrida.
8. `dsjob -jobinfo` muestra la secuencia `RUN OK`; `dsjob -logsum` no tiene errores fatales.
9. Reejecutar la secuencia con el mismo `RUN_ID` no duplica staging/hechos y deja los mismos conteos.

Consultas de cierre:

```sql
SELECT RUN_ID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, ROWS_LOADED, ERROR_MESSAGE
  FROM NEXUS_CTL.VW_RUNS
 WHERE RUN_ID = &run_id;

SELECT STEP_ORDER, STEP_NAME, STATUS, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id
 ORDER BY STEP_ORDER;

SELECT SOURCE_SYSTEM, COUNT(*) AS FILAS, SUM(NET_AMOUNT) AS NETO
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM
 ORDER BY SOURCE_SYSTEM;

SELECT SOURCE_SYSTEM, ENTITY, WATERMARK_VALUE, LAST_RUN_ID
  FROM NEXUS_CTL.VW_WATERMARKS
 ORDER BY SOURCE_SYSTEM, ENTITY;
```

## 9. Evidencia a capturar

1. Captura de Designer con el grafo completo de la secuencia, condiciones y manejador de excepción.
2. Captura de las propiedades de `JSQ_NEXUS_DAILY` con los parámetros y el parameter set.
3. Captura de una Job Activity con el mapeo de parámetros al hijo.
4. `dsjob -jobinfo <proyecto> JSQ_NEXUS_DAILY`, `-logsum` y `-logdetail`.
5. Captura de Director con la secuencia y las actividades en verde (o el fallo y su causa).
6. Salida de `datastage/scripts/dsjob_run_nexus.sh`, con `RUN_ID`/`RUN_DATE`.
7. Consultas de cierre de la sección 8 y `verify.txt` con `VERIFICATION PASSED`.
8. Export XML/ISX de la secuencia compilada y hash.

## 10. Notas de construcción

- La secuencia no crea `ETL_RUN`; el wrapper/scheduler debe llamar a `START_RUN` y pasar el `RUN_ID` (ver README principal, sección 5.1).
- No use el `RUN_ID` de DataStage invocation como `RUN_ID` de negocio; son conceptos distintos. El `RUN_ID` de negocio es el de Oracle.
- Si su versión de DataStage no tiene stage “Condition”, use un `Job Activity` con una condición/trigger equivalente o un `Nested Condition`; valide que la actividad omitida no rompa el flujo.
- El orden `DIM_CUSTOMER → DIM_PRODUCT → DIM_STORE` es determinista, no una dependencia funcional entre cliente y producto. No lo cambie sin actualizar la evidencia.
- No agregue jobs de archive/registro de archivos dentro de la secuencia sin implementar el hash y el `FILE_REGISTRY`; ese gap se documenta en el README principal.
