# JOB_DW_DIM_PRODUCT_SCD2

**Tipo:** Parallel job (wrapper de paquete) + variante nativa documentada  
**Carpeta sugerida:** `Jobs/20_Warehouse`  
**Origen efectivo:** `NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = RUN_ID`  
**Destino:** `NEXUS_DW.DIM_PRODUCT`  
**Parámetro:** `RUN_ID`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Actualizar la dimensión producto con historia SCD2, incluyendo nombre, categoría, marca, precio, costo y estado activo. La primera versión se inserta; si cambia el hash de atributos, se expira la versión current y se inserta una nueva; si el hash no cambió, no se crea ruido.

La implementación recomendada reutiliza `NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_PRODUCT(RUN_ID)`, la misma que usa Bash y que mantiene la coherencia con `FCT_SALES` (costo histórico, point-in-time).

## 2. Contrato exacto

### 2.1 Entrada `NEXUS_STG.S_PRODUCT`

```sql
SELECT *
  FROM NEXUS_STG.S_PRODUCT
 WHERE BATCH_RUN_ID = p_run_id
 ORDER BY PRODUCT_ID;
```

Columnas usadas: `BATCH_RUN_ID`, `PRODUCT_ID`, `SKU`, `PRODUCT_NAME`, `CATEGORY`, `BRAND`, `UNIT_PRICE`, `UNIT_COST`, `IS_ACTIVE`, `SRC_CREATED_AT`, `SRC_UPDATED_AT`.

### 2.2 Salida `NEXUS_DW.DIM_PRODUCT`

| Columna | Tipo | Regla |
|---|---|---|
| `PRODUCT_KEY` | `NUMBER` identity | clave técnica; no se mapea |
| `PRODUCT_ID` | `NUMBER(12)` | clave de negocio |
| `SKU` | `VARCHAR2(20)` | atributo |
| `PRODUCT_NAME` | `VARCHAR2(120)` | atributo |
| `CATEGORY` | `VARCHAR2(40)` | atributo |
| `BRAND` | `VARCHAR2(60)` | atributo; puede ser NULL |
| `UNIT_PRICE` | `NUMBER(12,2)` | atributo |
| `UNIT_COST` | `NUMBER(12,2)` | atributo |
| `IS_ACTIVE` | `CHAR(1)` | `Y`/`N` |
| `VALID_FROM` | `TIMESTAMP` | `SRC_CREATED_AT` en la primera versión; `SRC_UPDATED_AT` en las nuevas |
| `VALID_TO` | `TIMESTAMP` | `9999-12-31 23:59:59` en current; al expirar, `GREATEST(SRC_UPDATED_AT - 1s, VALID_FROM)` |
| `IS_CURRENT` | `CHAR(1)` | `Y`/`N`; una sola `Y` por `PRODUCT_ID` |
| `VERSION_NO` | `NUMBER(4)` | 1, 2, 3... por `PRODUCT_ID` |
| `ROW_HASH` | `VARCHAR2(64)` | SHA-256 de atributos normalizados |
| `LAST_LOADED_AT` | `TIMESTAMP` | default/`SYSTIMESTAMP`; no se mapea |

Hash exacto del paquete:

```sql
STANDARD_HASH(
  NVL(UPPER(TRIM(PRODUCT_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(CATEGORY)),     '~') || '|' ||
  NVL(UPPER(TRIM(BRAND)),        '~') || '|' ||
  TO_CHAR(UNIT_PRICE, 'FM9999999990.00') || '|' ||
  TO_CHAR(UNIT_COST,  'FM9999999990.00') || '|' ||
  IS_ACTIVE, 'SHA256')
```

Notas:

- `BRAND` NULL se normaliza a `~`; no lo convierta a cadena vacía antes del hash.
- `UNIT_PRICE`/`UNIT_COST` se formatean con `FM9999999990.00`; si el valor tiene más de 10 dígitos enteros, el formato del paquete puede truncar/emitir `#`. El dominio del proyecto es `NUMBER(12,2)` con valores realistas; valide el dominio.
- `IS_ACTIVE` se compara como `Y`/`N`; la fuente PostgreSQL se convierte en el job de staging.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | lote de staging y `ETL_STEP.RUN_ID` |

No requiere `RUN_MODE` ni watermarks: el lote ya viene filtrado por `JOB_LD_ORDER_ERP`.

## 4. Implementación recomendada (wrapper del paquete)

### 4.1 Stages

```text
GEN_ONE_ROW → LNK_ONE → ORA_CALL_LOAD_DIM_PRODUCT
```

| # | Stage | Tipo | Nombre | Propósito |
|---|---|---|---|---|
| 1 | Generator | Row Generator | `GEN_ONE_ROW` | Una fila con `RUN_ID` |
| 2 | Target | Oracle Connector, Write mode = PL/SQL | `ORA_CALL_LOAD_DIM_PRODUCT` | Llama al paquete y registra el paso |

### 4.2 Row Generator

- Una fila; columna `RUN_ID` integer = parámetro `RUN_ID`.

### 4.3 Oracle Connector PL/SQL

- Connection: `CONN_ORACLE_NEXUS`.
- Usage: **Target**.
- Write mode: **PL/SQL**.
- Input link: `LNK_ONE` con `RUN_ID`.
- Bloque:

```sql
DECLARE
  V_STEP NUMBER := NULL;
  V_ROWS NUMBER := 0;
BEGIN
  V_STEP := NEXUS_CTL.PKG_ETL_AUDIT.START_STEP(
              :RUN_ID, 'LOAD_DIM_PRODUCT', 15);

  V_ROWS := NEXUS_DW.PKG_DWH_LOAD.LOAD_DIM_PRODUCT(:RUN_ID);

  NEXUS_CTL.PKG_ETL_AUDIT.END_STEP(
    V_STEP, 'SUCCESS', V_ROWS, 'DataStage SCD2 DIM_PRODUCT');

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

El paquete hace `COMMIT`; no lo envuelva en una transacción que espere rollback. Si `END_STEP` falla después del commit, reejecutar es seguro.

## 5. Variante nativa (Transformer + Oracle Connector)

No recomendada; se documenta para el trade-off.

### 5.1 Stages

```text
ORA_SRC_STG_PRODUCT → LNK_STG
        ↓
LKP_DIM_PRODUCT_CURRENT (reference link)
        ↓
TRF_SCD2_PRODUCT → LNK_EXPIRE → ORA_TGT_EXPIRE_PRODUCT
                 → LNK_INSERT → ORA_TGT_INSERT_PRODUCT
```

| Stage | Tipo | Nombre |
|---|---|---|
| Source | Oracle Connector | `ORA_SRC_STG_PRODUCT` |
| Lookup | Oracle Connector reference + Lookup | `LKP_DIM_PRODUCT_CURRENT` |
| Transform | Parallel Transformer | `TRF_SCD2_PRODUCT` |
| Target expire | Oracle Connector PL/SQL/Update | `ORA_TGT_EXPIRE_PRODUCT` |
| Target insert | Oracle Connector Insert | `ORA_TGT_INSERT_PRODUCT` |

### 5.2 Source SQL

```sql
SELECT
  BATCH_RUN_ID,
  PRODUCT_ID,
  SKU,
  PRODUCT_NAME,
  CATEGORY,
  BRAND,
  UNIT_PRICE,
  UNIT_COST,
  IS_ACTIVE,
  SRC_CREATED_AT,
  SRC_UPDATED_AT,
  STANDARD_HASH(
    NVL(UPPER(TRIM(PRODUCT_NAME)), '~') || '|' ||
    NVL(UPPER(TRIM(CATEGORY)),     '~') || '|' ||
    NVL(UPPER(TRIM(BRAND)),        '~') || '|' ||
    TO_CHAR(UNIT_PRICE, 'FM9999999990.00') || '|' ||
    TO_CHAR(UNIT_COST,  'FM9999999990.00') || '|' ||
    IS_ACTIVE, 'SHA256') AS ROW_HASH
FROM NEXUS_STG.S_PRODUCT
WHERE BATCH_RUN_ID = #RUN_ID#
ORDER BY PRODUCT_ID;
```

### 5.3 Lookup

```sql
SELECT PRODUCT_KEY, PRODUCT_ID, VERSION_NO, ROW_HASH, VALID_FROM, VALID_TO
  FROM NEXUS_DW.DIM_PRODUCT
 WHERE IS_CURRENT = 'Y';
```

Key: `PRODUCT_ID`.

### 5.4 Transformer

| Variable | Expresión |
|---|---|
| `V_EXISTS` | `NOT IsNull(LKP_PRODUCT_KEY)` |
| `V_CHANGED` | `V_EXISTS And LKP_ROW_HASH <> ROW_HASH` |
| `V_ACTION` | `If V_EXISTS Then (If V_CHANGED Then 'EXPIRE_INSERT' Else 'NOOP') Else 'INSERT'` |
| `V_VERSION` | `If V_EXISTS Then LKP_VERSION_NO + 1 Else 1` |
| `V_VALID_FROM` | `If V_EXISTS Then SRC_UPDATED_AT Else SRC_CREATED_AT` |

Salidas:

- Expire: `PRODUCT_KEY=LKP_PRODUCT_KEY`, `SRC_UPDATED_AT`.
- Insert: atributos, `ROW_HASH`, `VALID_FROM=V_VALID_FROM`, `VERSION_NO=V_VERSION`, `IS_CURRENT='Y'`; no mapear `PRODUCT_KEY` ni `VALID_TO`.
- `NOOP`: no enrutar o a un `Peek` de control.

### 5.5 Expire target

```sql
BEGIN
  UPDATE NEXUS_DW.DIM_PRODUCT
     SET IS_CURRENT = 'N',
         VALID_TO   = GREATEST(:SRC_UPDATED_AT - INTERVAL '1' SECOND,
                               VALID_FROM)
   WHERE PRODUCT_KEY = :PRODUCT_KEY;
END;
```

Misma advertencia que cliente: dos targets paralelos pueden violar `UX_DIM_PRODUCT_ONE_CURRENT`. Use dos jobs secuenciales, un bloque PL/SQL por fila o una tabla temporal + MERGE. Por eso se recomienda el paquete.

## 6. Modos full e incremental

- El paquete procesa solo las filas del lote.
- **Full:** todos los productos; los no cambiados no generan versión.
- **Incremental:** solo productos con `updated_at >= WM_PRODUCT`; los ausentes no se expiran.
- **Sin deletes:** no hay propagación de bajas; limitación conocida.

## 7. Claves, idempotencia y transacción

- Clave de negocio: `PRODUCT_ID`; `SKU` es único en la fuente, pero el SCD2 se keyea por `PRODUCT_ID`.
- Clave técnica: `PRODUCT_KEY` identity.
- Único: `(PRODUCT_ID, VERSION_NO)`; una sola `IS_CURRENT='Y'` por `PRODUCT_ID`.
- Hash: atributos normalizados; cambio de timestamp sin cambio de atributos no crea versión.
- `COMMIT` del paquete. Reejecutar el mismo `RUN_ID` no crea versiones si el hash no cambió.
- No ejecute dos instancias para el mismo `RUN_ID` en paralelo.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| `RUN_ID` sin filas | 0 versiones; paso SUCCESS con 0 |
| `UNIT_PRICE`/`UNIT_COST` negativos | DQ `ERP_PRODUCT_NEGATIVE_PRICE` es CRITICAL y aborta antes de este job; si se saltara, el paquete no valida el signo y el DW quedaría mal. No omita DQ |
| `IS_ACTIVE` distinto de Y/N | El staging debería haber fallado; si llega, el hash/atributo queda inconsistente. Valide en staging/DQ |
| Violación de unique current | Job falla; revisar concurrencia o variante nativa |
| `VALID_FROM > VALID_TO` | Job falla por check |
| Falla de `END_STEP` tras commit | Job falla, datos consistentes; reejecutar |

No hay reject link; la dimensión no rechaza filas.

## 9. Criterios de aceptación

```sql
-- 1. Una current por producto.
SELECT PRODUCT_ID, COUNT(*) AS N
  FROM NEXUS_DW.DIM_PRODUCT
 WHERE IS_CURRENT = 'Y'
 GROUP BY PRODUCT_ID
HAVING COUNT(*) > 1;

-- 2. Fechas coherentes.
SELECT COUNT(*) AS BAD_DATES
  FROM NEXUS_DW.DIM_PRODUCT
 WHERE VALID_FROM > VALID_TO;

-- 3. Versiones de los productos del lote.
SELECT PRODUCT_ID, VERSION_NO, IS_CURRENT, VALID_FROM, VALID_TO,
       UNIT_PRICE, UNIT_COST, ROW_HASH
  FROM NEXUS_DW.DIM_PRODUCT
 WHERE PRODUCT_ID IN (SELECT PRODUCT_ID FROM NEXUS_STG.S_PRODUCT
                       WHERE BATCH_RUN_ID = &run_id)
 ORDER BY PRODUCT_ID, VERSION_NO;

-- 4. Paso auditado.
SELECT STEP_NAME, STATUS, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id AND STEP_NAME = 'LOAD_DIM_PRODUCT';

-- 5. Hash de la current vs. staging.
SELECT COUNT(*) AS HASH_MISMATCH
  FROM NEXUS_DW.DIM_PRODUCT D
  JOIN NEXUS_STG.S_PRODUCT S
    ON S.PRODUCT_ID = D.PRODUCT_ID
   AND S.BATCH_RUN_ID = &run_id
 WHERE D.IS_CURRENT = 'Y'
   AND D.ROW_HASH <> STANDARD_HASH(
     NVL(UPPER(TRIM(S.PRODUCT_NAME)), '~') || '|' ||
     NVL(UPPER(TRIM(S.CATEGORY)),     '~') || '|' ||
     NVL(UPPER(TRIM(S.BRAND)),        '~') || '|' ||
     TO_CHAR(S.UNIT_PRICE, 'FM9999999990.00') || '|' ||
     TO_CHAR(S.UNIT_COST,  'FM9999999990.00') || '|' ||
     S.IS_ACTIVE, 'SHA256');
```

Criterios:

- Current duplicadas = 0; `BAD_DATES` = 0; `HASH_MISMATCH` = 0.
- Producto modificado: versión anterior `N` cerrada, nueva `Y` con `VERSION_NO+1` y `VALID_FROM=SRC_UPDATED_AT`.
- `ROWS_PROCESSED` = versiones insertadas.
- Reejecutar el mismo `RUN_ID` no crea versiones nuevas si el hash no cambió.
- El fact usa `UNIT_COST` de la versión point-in-time; verifique que un pedido histórico no tome el costo nuevo.

## 10. Evidencia a capturar

1. Captura del wrapper y del bloque PL/SQL.
2. `dsjob -jobinfo`/`-logsum`/`-logdetail`.
3. Consultas de la sección 9 para un producto con cambio de precio/costo.
4. Captura de la versión anterior `N` y la nueva `Y`.
5. Si se usó la variante nativa, canvas y explicación de la secuenciación expire/insert.
6. Export compilado y hash.

## 11. Notas de construcción

- `NEXUS_DW.PKG_DWH_LOAD` es definer-rights; el usuario DataStage solo necesita `EXECUTE`.
- No cambie el hash ni el formato de precio/costo; la comparación con Bash/ODI se rompe.
- No mapee `PRODUCT_KEY`, `VALID_TO` ni `LAST_LOADED_AT`; son identity/default.
- Ejecute después de `JOB_UTL_DQ_CHECKS` y antes de `JOB_DW_FACT_SALES`.
