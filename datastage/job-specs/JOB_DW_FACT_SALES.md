# JOB_DW_FACT_SALES

**Tipo:** Parallel job (wrapper de paquete) + variante nativa documentada  
**Carpeta sugerida:** `Jobs/20_Warehouse`  
**Origen efectivo:** `NEXUS_STG.S_ORDER`, `S_ORDER_LINE`, `S_POS_SALES` del lote + `NEXUS_DW.DIM_*`  
**Destino:** `NEXUS_DW.FCT_SALES`  
**Parámetro:** `RUN_ID`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Cargar los hechos de ventas con dos orígenes en una sola tabla:

- **ERP:** una fila por línea de pedido con estado `PAID`; claves de cliente/producto **point-in-time** (`ORDER_TS` entre `VALID_FROM` y `VALID_TO`); `CUSTOMER_KEY=-1` si el cliente no se resuelve; `PRODUCT_KEY/STORE_KEY=-1` si no se resuelven (la reconciliación falla si producto/tienda quedan `-1`).
- **LEGACY_POS:** una fila por agregado día/tienda/SKU; `CUSTOMER_KEY=-1`; producto/tienda con la versión **actual**; `SOURCE_DOC_ID = 'YYYY-MM-DD|STORE_CODE|SKU'`.

La implementación recomendada llama a `NEXUS_DW.PKG_DWH_LOAD.LOAD_FACT_SALES(RUN_ID)`, que hace dos `MERGE` idempotentes por `(SOURCE_SYSTEM, SOURCE_DOC_ID)` y actualiza `RUN_ID` en las filas existentes. Es la misma lógica de la ruta Bash y la que usa la reconciliación.

## 2. Contrato exacto

### 2.1 Salida `NEXUS_DW.FCT_SALES`

| Columna | Tipo | ERP | POS |
|---|---|---|---|
| `SALE_KEY` | `NUMBER` identity | no se mapea | no se mapea |
| `DATE_KEY` | `NUMBER(8)` | `TO_NUMBER(TO_CHAR(ORDER_TS,'YYYYMMDD'))` | `TO_NUMBER(TO_CHAR(SALE_DATE,'YYYYMMDD'))` |
| `CUSTOMER_KEY` | `NUMBER` default `-1` | lookup point-in-time; `NVL(...,-1)` | `-1` |
| `PRODUCT_KEY` | `NUMBER` | lookup point-in-time; `NVL(...,-1)` | lookup actual por `SKU`; `NVL(...,-1)` |
| `STORE_KEY` | `NUMBER` | lookup por `STORE_CODE`; `NVL(...,-1)` | lookup por `STORE_CODE`; `NVL(...,-1)` |
| `SOURCE_SYSTEM` | `VARCHAR2(20)` | `'ERP'` | `'LEGACY_POS'` |
| `SOURCE_DOC_ID` | `VARCHAR2(100)` | `TO_CHAR(ORDER_LINE_ID)` | `TO_CHAR(SALE_DATE,'YYYY-MM-DD')||'|'||STORE_CODE||'|'||SKU` |
| `QUANTITY` | `NUMBER(12,2)` | `ol.QUANTITY` | `p.QUANTITY` |
| `GROSS_AMOUNT` | `NUMBER(14,2)` | `ol.UNIT_PRICE * ol.QUANTITY` | `p.GROSS_AMOUNT` |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | `ol.DISCOUNT_AMOUNT` | `p.DISCOUNT_AMOUNT` |
| `NET_AMOUNT` | `NUMBER(14,2)` | `ol.LINE_NET` | `p.NET_AMOUNT` |
| `COST_AMOUNT` | `NUMBER(14,2)` | `NVL(dp.UNIT_COST,0) * ol.QUANTITY` | `NVL(dp.UNIT_COST,0) * p.QUANTITY` |
| `CURRENCY` | `CHAR(3)` | `o.CURRENCY` | `p.CURRENCY` |
| `RUN_ID` | `NUMBER` | `p_run_id` | `p_run_id` |
| `LOADED_AT` | `TIMESTAMP` | `SYSTIMESTAMP` en insert/update | igual |

Clave única: `(SOURCE_SYSTEM, SOURCE_DOC_ID)`. El `MERGE` actualiza todos los atributos y `RUN_ID` en las filas existentes; no inserta duplicados.

### 2.2 Reglas que no se pueden perder

1. Solo pedidos `PAID` generan hechos ERP.
2. ERP usa la versión de cliente/producto vigente en `ORDER_TS`, no la actual.
3. POS no tiene cliente: `CUSTOMER_KEY=-1`; producto/tienda se resuelven con `IS_CURRENT='Y'`.
4. `PRODUCT_KEY=-1` o `STORE_KEY=-1` en un hecho es un error de reconciliación (DB `-20005`).
5. `SOURCE_DOC_ID` ERP es `ORDER_LINE_ID`; POS es fecha|tienda|SKU. No los mezcle.
6. `COST_AMOUNT` usa el costo de la versión point-in-time (ERP) o actual (POS).
7. El `MERGE` actualiza `RUN_ID` para que la reconciliación por corrida sea reproducible incluso en full.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | lote de staging, `FCT_SALES.RUN_ID`, `ETL_STEP.RUN_ID` |

No requiere `RUN_MODE` ni watermarks; el lote ya está filtrado y las dimensiones ya se cargaron.

## 4. Implementación recomendada (wrapper del paquete)

### 4.1 Stages

```text
GEN_ONE_ROW → LNK_ONE → ORA_CALL_LOAD_FACT_SALES
```

| # | Stage | Tipo | Nombre | Propósito |
|---|---|---|---|---|
| 1 | Generator | Row Generator | `GEN_ONE_ROW` | Una fila con `RUN_ID` |
| 2 | Target | Oracle Connector, Write mode = PL/SQL | `ORA_CALL_LOAD_FACT_SALES` | Llama al paquete y registra el paso |

### 4.2 Bloque PL/SQL

```sql
DECLARE
  V_STEP NUMBER := NULL;
  V_ROWS NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'LOAD_FACT_SALES', 17);

  V_ROWS := NEXUS_DW.PKG_DWH_LOAD.LOAD_FACT_SALES(:RUN_ID);

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_ROWS, 'DataStage FACT_SALES ERP+POS');

EXCEPTION
  WHEN OTHERS THEN
    BEGIN
      IF V_STEP IS NOT NULL THEN
        NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
          V_STEP, 'FAILED', 0, SUBSTR(SQLERRM,1,1000));
      END IF;
    EXCEPTION
      WHEN OTHERS THEN
        NULL;
    END;
    RAISE;
END;
```

`V_ROWS` es la suma de `SQL%ROWCOUNT` de los dos `MERGE` (ERP + POS), no el número de líneas leídas. Documente esa semántica.

## 5. Variante nativa (dos flujos + Oracle Connector)

No recomendada para este proyecto porque el paquete ya resuelve point-in-time, unknown members y MERGE; se documenta para el trade-off.

### 5.1 Flujo ERP

```text
ORA_SRC_FACT_ERP → TRF_FACT_ERP → ORA_TGT_FACT_SALES_ERP
```

Source SQL de referencia:

```sql
SELECT
  TO_NUMBER(TO_CHAR(o.ORDER_TS, 'YYYYMMDD')) AS DATE_KEY,
  NVL(dc.CUSTOMER_KEY, -1) AS CUSTOMER_KEY,
  NVL(dp.PRODUCT_KEY, -1)  AS PRODUCT_KEY,
  NVL(ds.STORE_KEY, -1)    AS STORE_KEY,
  'ERP' AS SOURCE_SYSTEM,
  TO_CHAR(ol.ORDER_LINE_ID) AS SOURCE_DOC_ID,
  ol.QUANTITY,
  ol.UNIT_PRICE * ol.QUANTITY AS GROSS_AMOUNT,
  ol.DISCOUNT_AMOUNT,
  ol.LINE_NET AS NET_AMOUNT,
  NVL(dp.UNIT_COST, 0) * ol.QUANTITY AS COST_AMOUNT,
  o.CURRENCY
FROM NEXUS_STG.S_ORDER o
JOIN NEXUS_STG.S_ORDER_LINE ol
  ON ol.ORDER_ID = o.ORDER_ID
 AND ol.BATCH_RUN_ID = #RUN_ID#
LEFT JOIN NEXUS_DW.DIM_CUSTOMER dc
  ON dc.CUSTOMER_ID = o.CUSTOMER_ID
 AND o.ORDER_TS BETWEEN dc.VALID_FROM AND dc.VALID_TO
LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
  ON dp.PRODUCT_ID = ol.PRODUCT_ID
 AND o.ORDER_TS BETWEEN dp.VALID_FROM AND dp.VALID_TO
LEFT JOIN NEXUS_DW.DIM_STORE ds
  ON ds.STORE_CODE = o.STORE_CODE
WHERE o.BATCH_RUN_ID = #RUN_ID#
  AND o.STATUS = 'PAID';
```

Target ERP: Oracle Connector Write mode **Update then insert** (o **PL/SQL MERGE**), key `(SOURCE_SYSTEM, SOURCE_DOC_ID)`, `Fail on row errors=Yes`. No mapee `SALE_KEY`; es identity.

### 5.2 Flujo POS

```text
ORA_SRC_FACT_POS → TRF_FACT_POS → ORA_TGT_FACT_SALES_POS
```

Source SQL de referencia:

```sql
SELECT
  TO_NUMBER(TO_CHAR(p.SALE_DATE, 'YYYYMMDD')) AS DATE_KEY,
  -1 AS CUSTOMER_KEY,
  NVL(dp.PRODUCT_KEY, -1) AS PRODUCT_KEY,
  NVL(ds.STORE_KEY, -1)   AS STORE_KEY,
  'LEGACY_POS' AS SOURCE_SYSTEM,
  TO_CHAR(p.SALE_DATE, 'YYYY-MM-DD') || '|' || p.STORE_CODE || '|' || p.SKU AS SOURCE_DOC_ID,
  p.QUANTITY,
  p.GROSS_AMOUNT,
  p.DISCOUNT_AMOUNT,
  p.NET_AMOUNT,
  NVL(dp.UNIT_COST, 0) * p.QUANTITY AS COST_AMOUNT,
  p.CURRENCY
FROM NEXUS_STG.S_POS_SALES p
LEFT JOIN NEXUS_DW.DIM_PRODUCT dp
  ON dp.SKU = p.SKU
 AND dp.IS_CURRENT = 'Y'
LEFT JOIN NEXUS_DW.DIM_STORE ds
  ON ds.STORE_CODE = p.STORE_CODE
WHERE p.BATCH_RUN_ID = #RUN_ID#;
```

Target POS: mismo write mode, misma clave. No use `CUSTOMER_KEY` distinto de `-1`.

### 5.3 Por qué no se recomienda la variante nativa

- El `MERGE` de dos orígenes en un solo job requiere dos targets; si ambos escriben la misma tabla, el connector puede competir por locks y la transacción no es única.
- Replicar point-in-time y unknown members en SQL de DataStage es posible, pero duplica exactamente el paquete y aumenta el riesgo de divergencia con Bash/ODI.
- La reconciliación `90_verify_run.sql` está escrita contra la semántica del paquete; cualquier diferencia se detecta tarde.
- El paquete es set-based y ya está probado en Oracle; el job wrapper es más simple y auditable.

Use la variante nativa solo si la organización prohíbe llamar paquetes desde DataStage. En ese caso, divida en dos jobs secuenciales (`..._ERP` y `..._POS`) y valide la reconciliación completa antes de producción.

## 6. Modos full e incremental

- El paquete procesa solo las filas del lote. En **full** el lote contiene todos los pedidos/líneas y todos los POS seleccionados; en **incremental** solo los cambiados.
- El `MERGE` por `(SOURCE_SYSTEM, SOURCE_DOC_ID)` actualiza filas existentes y asigna el `RUN_ID` actual. Reejecutar el mismo `RUN_ID` no duplica.
- En full, los hechos de pedidos antiguos se actualizan con `RUN_ID` actual; la reconciliación por corrida cuenta esas filas. Es intencional y coincide con Bash.
- POS: si el archivo no se cargó, no hay filas POS para el lote; la reconciliación compara 0 vs. 0 y pasa. Documente la ausencia.

## 7. Claves, idempotencia y transacción

- Clave única: `(SOURCE_SYSTEM, SOURCE_DOC_ID)`.
- `SALE_KEY` identity; no se mapea.
- `DATE_KEY` debe existir en `DIM_DATE` (FK). Si un pedido tiene fecha fuera del rango 2015–2035, el insert falla; DQ/reconciliación lo detectan.
- `PRODUCT_KEY`/`STORE_KEY` tienen FK a las dimensiones; `-1` debe existir como miembro unknown (el seed lo inserta).
- `COMMIT` dentro del paquete. No ejecute dos instancias para el mismo `RUN_ID`.
- El `MERGE` actualiza `RUN_ID` en filas existentes; no use `INSERT` ciego.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| Producto/tienda no resuelto | `PRODUCT_KEY/STORE_KEY=-1`; el paquete inserta, pero `JOB_UTL_RECONCILE` falla con `-20005` y no se actualizan watermarks |
| Cliente no resuelto | `CUSTOMER_KEY=-1`; permitido (POS siempre, ERP huérfano) |
| `DATE_KEY` fuera de `DIM_DATE` | FK falla; job falla; revisar fechas |
| Duplicado `(SOURCE_SYSTEM, SOURCE_DOC_ID)` en el staging | El `MERGE` puede fallar por “unable to get a stable set of rows”; DQ de POS duplicados es CRITICAL; ERP `ORDER_LINE_ID` es PK |
| Falla de `END_STEP` tras commit | Job falla, datos consistentes; reejecutar |
| Reconciliación de montos/conteos | `JOB_UTL_RECONCILE` falla; no avanzar watermarks |

No hay reject link; el fact no rechaza filas. Una fila con `-1` se inserta y la reconciliación la detecta; no la descarte silenciosamente.

## 9. Criterios de aceptación

```sql
-- 1. Conteo y neto por fuente para la corrida.
SELECT SOURCE_SYSTEM, COUNT(*) AS FILAS, SUM(NET_AMOUNT) AS NETO
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM
 ORDER BY SOURCE_SYSTEM;

-- 2. Staging vs. fact (ERP PAID y POS).
SELECT 'ERP' AS SRC, COUNT(*) AS STG_ROWS, SUM(OL.LINE_NET) AS STG_NET
  FROM NEXUS_STG.S_ORDER O
  JOIN NEXUS_STG.S_ORDER_LINE OL
    ON OL.ORDER_ID = O.ORDER_ID
   AND OL.BATCH_RUN_ID = O.BATCH_RUN_ID
 WHERE O.BATCH_RUN_ID = &run_id
   AND O.STATUS = 'PAID'
UNION ALL
SELECT 'LEGACY_POS', COUNT(*), SUM(NET_AMOUNT)
  FROM NEXUS_STG.S_POS_SALES
 WHERE BATCH_RUN_ID = &run_id;

-- 3. Unknown product/store (debe ser 0).
SELECT COUNT(*) AS UNKNOWN_KEYS
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
   AND (PRODUCT_KEY = -1 OR STORE_KEY = -1);

-- 4. Duplicados de clave única (debe ser 0).
SELECT SOURCE_SYSTEM, SOURCE_DOC_ID, COUNT(*) AS N
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM, SOURCE_DOC_ID
HAVING COUNT(*) > 1;

-- 5. Paso auditado.
SELECT STEP_NAME, STATUS, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id AND STEP_NAME = 'LOAD_FACT_SALES';
```

Criterios:

- Conteos y netos por fuente coinciden con staging dentro de 0.05 (misma tolerancia de `90_verify_run.sql`).
- `UNKNOWN_KEYS` = 0.
- Duplicados = 0.
- `ROWS_PROCESSED` = suma de filas afectadas por los `MERGE` (ERP+POS), no filas leídas.
- Reejecutar el mismo `RUN_ID` no duplica y deja los mismos conteos.
- Un pedido histórico usa la versión de producto vigente en `ORDER_TS`; verifique `COST_AMOUNT` contra `DIM_PRODUCT.UNIT_COST` de esa versión.

## 10. Evidencia a capturar

1. Captura del wrapper y del bloque PL/SQL.
2. `dsjob -jobinfo`/`-logsum`/`-logdetail`.
3. Consultas de la sección 9 y salida de `90_verify_run.sql`/`scripts/verify.sh` para el mismo `RUN_ID`.
4. Captura de `FCT_SALES` para un pedido ERP con `CUSTOMER_KEY`/`PRODUCT_KEY` point-in-time y para una fila POS con `CUSTOMER_KEY=-1`.
5. Si se usó la variante nativa, canvas de los dos flujos, write mode/key del target y explicación de la secuenciación.
6. Export compilado y hash.

## 11. Notas de construcción

- El paquete es definer-rights; el usuario DataStage solo necesita `EXECUTE`.
- No mapee `SALE_KEY`; es identity.
- Ejecute después de `JOB_DW_DIM_CUSTOMER_SCD2`, `JOB_DW_DIM_PRODUCT_SCD2` y `JOB_DW_DIM_STORE_SCD1`.
- Si usa la variante nativa, no mezcle ERP y POS en un solo target con dos inputs; use dos jobs o dos targets bien secuenciados y verifique locks.
- La reconciliación es parte del job sequence; no considere el fact “terminado” solo porque el job retornó OK.
