# JOB_LD_ORDER_ERP

**Tipo:** Parallel job con **cuatro flujos independientes** (no es una secuencia de jobs)  
**Carpeta sugerida:** `Jobs/10_Staging`  
**Origen:** PostgreSQL 16 `erp.products`, `erp.stores`, `erp.orders`, `erp.order_lines`  
**Destinos:** `NEXUS_STG.S_PRODUCT`, `NEXUS_STG.S_STORE`, `NEXUS_STG.S_ORDER`, `NEXUS_STG.S_ORDER_LINE`  
**Parámetros:** `RUN_ID`, `RUN_MODE`, `WM_PRODUCT`, `WM_STORE`, `WM_ORDER`, `WM_ORDER_LINE`  
**Estado:** especificación construible; no ejecutada en este repo.

## 1. Propósito

Cargar los cuatro maestros/transaccionales del ERP en staging con un solo job paralelo. Cada flujo tiene su propio source, Transformer y target Oracle; los cuatro comparten el `RUN_ID` y el modo full/incremental, pero avanzan con watermarks independientes.

### 1.1 Decisión: un job con cuatro flujos vs. cuatro jobs

Se elige **un job paralelo con cuatro flujos** porque:

- Reduce el número de objetos y de actividades de la secuencia.
- Aprovecha el parallel engine: los cuatro flujos pueden ejecutarse concurrentemente.
- Mantiene un único punto de fallo de la extracción ERP: si un flujo falla, la secuencia no sigue a DQ/dimensiones/hechos.

Trade-off: el reinicio es a nivel de job; si falla un solo flujo, se reejecutan los cuatro. Es seguro porque cada target borra su lote por `RUN_ID` antes de insertar. Si la organización exige reinicio independiente por entidad, divida en `JOB_LD_ERP_PRODUCT`, `JOB_LD_ERP_STORE`, `JOB_LD_ERP_ORDER` y `JOB_LD_ERP_ORDER_LINE`, manteniendo exactamente las mismas queries, mappings y `Before SQL`; la secuencia invoca los cuatro en orden. No se entregan ambos juegos de jobs para no duplicar mantenimiento.

## 2. Contrato exacto

### 2.1 `erp.products` → `NEXUS_STG.S_PRODUCT`

| Origen PostgreSQL | Tipo | Destino Oracle | Tipo | Derivación |
|---|---|---|---|---|
| `product_id` | `integer` PK | `PRODUCT_ID` | `NUMBER(12)` | directo |
| `sku` | `varchar(20)` UK | `SKU` | `VARCHAR2(20)` | directo |
| `product_name` | `varchar(120)` | `PRODUCT_NAME` | `VARCHAR2(120)` | directo |
| `category` | `varchar(40)` | `CATEGORY` | `VARCHAR2(40)` | directo |
| `brand` | `varchar(60)` nullable | `BRAND` | `VARCHAR2(60)` | NULL se preserva |
| `unit_price` | `numeric(12,2)` | `UNIT_PRICE` | `NUMBER(12,2)` | directo |
| `unit_cost` | `numeric(12,2)` | `UNIT_COST` | `NUMBER(12,2)` | directo |
| `is_active` | `boolean` | `IS_ACTIVE` | `CHAR(1)` | `CASE WHEN is_active THEN 'Y' ELSE 'N' END` |
| `created_at` | `timestamp(0)` | `SRC_CREATED_AT` | `TIMESTAMP` | directo |
| `updated_at` | `timestamp(0)` | `SRC_UPDATED_AT` | `TIMESTAMP` | directo |
| — | — | `BATCH_RUN_ID` | `NUMBER` | parámetro `RUN_ID` |
| — | — | `LOADED_AT` | `TIMESTAMP` | default Oracle; **no mapear** |

### 2.2 `erp.stores` → `NEXUS_STG.S_STORE`

| Origen PostgreSQL | Tipo | Destino Oracle | Tipo | Derivación |
|---|---|---|---|---|
| `store_id` | `integer` PK | `STORE_ID` | `NUMBER(10)` | directo |
| `store_code` | `varchar(10)` UK | `STORE_CODE` | `VARCHAR2(10)` | directo |
| `store_name` | `varchar(80)` | `STORE_NAME` | `VARCHAR2(80)` | directo |
| `city` | `varchar(60)` | `CITY` | `VARCHAR2(60)` | directo |
| `region` | `varchar(60)` | `REGION` | `VARCHAR2(60)` | directo |
| `channel` | `varchar(20)` | `CHANNEL` | `VARCHAR2(20)` | directo |
| `created_at` | `timestamp(0)` | `SRC_CREATED_AT` | `TIMESTAMP` | directo |
| `updated_at` | `timestamp(0)` | `SRC_UPDATED_AT` | `TIMESTAMP` | directo |
| — | — | `BATCH_RUN_ID` | `NUMBER` | `RUN_ID` |
| — | — | `LOADED_AT` | `TIMESTAMP` | default; no mapear |

### 2.3 `erp.orders` + `erp.stores` → `NEXUS_STG.S_ORDER`

| Origen PostgreSQL | Tipo | Destino Oracle | Tipo | Derivación |
|---|---|---|---|---|
| `o.order_id` | `bigint` PK | `ORDER_ID` | `NUMBER(14)` | directo |
| `o.customer_id` | `bigint` | `CUSTOMER_ID` | `NUMBER(12)` | directo |
| `s.store_code` | `varchar(10)` | `STORE_CODE` | `VARCHAR2(10)` | `JOIN erp.stores s ON s.store_id = o.store_id` |
| `o.order_ts` | `timestamp(0)` | `ORDER_TS` | `TIMESTAMP` | directo |
| `o.status` | `varchar(20)` | `STATUS` | `VARCHAR2(20)` | directo |
| `o.currency` | `char(3)` | `CURRENCY` | `CHAR(3)` | directo |
| `o.gross_amount` | `numeric(14,2)` | `GROSS_AMOUNT` | `NUMBER(14,2)` | directo |
| `o.discount_amount` | `numeric(14,2)` | `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | directo |
| `o.net_amount` | `numeric(14,2)` | `NET_AMOUNT` | `NUMBER(14,2)` | directo |
| `o.created_at` | `timestamp(0)` | `SRC_CREATED_AT` | `TIMESTAMP` | directo |
| `o.updated_at` | `timestamp(0)` | `SRC_UPDATED_AT` | `TIMESTAMP` | directo |
| — | — | `BATCH_RUN_ID` | `NUMBER` | `RUN_ID` |
| — | — | `LOADED_AT` | `TIMESTAMP` | default; no mapear |

`store_code` es obligatorio en staging. Si el `JOIN` no encuentra la tienda, la fila no se debe cargar con `NULL`: el job debe fallar; la integridad referencial de PostgreSQL ya lo impide (`orders.store_id REFERENCES stores`).

### 2.4 `erp.order_lines` → `NEXUS_STG.S_ORDER_LINE`

| Origen PostgreSQL | Tipo | Destino Oracle | Tipo | Derivación |
|---|---|---|---|---|
| `order_line_id` | `bigint` PK | `ORDER_LINE_ID` | `NUMBER(14)` | directo |
| `order_id` | `bigint` FK | `ORDER_ID` | `NUMBER(14)` | directo |
| `product_id` | `integer` FK | `PRODUCT_ID` | `NUMBER(12)` | directo |
| `quantity` | `integer` > 0 | `QUANTITY` | `NUMBER(10)` | directo |
| `unit_price` | `numeric(12,2)` | `UNIT_PRICE` | `NUMBER(12,2)` | directo |
| `discount_amount` | `numeric(14,2)` | `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | directo |
| `line_net` | `numeric(14,2)` | `LINE_NET` | `NUMBER(14,2)` | directo |
| `updated_at` | `timestamp(0)` | `SRC_UPDATED_AT` | `TIMESTAMP` | directo |
| — | — | `BATCH_RUN_ID` | `NUMBER` | `RUN_ID` |
| — | — | `LOADED_AT` | `TIMESTAMP` | default; no mapear |

`S_ORDER_LINE` **no tiene** `SRC_CREATED_AT`. No la agregue ni la espere en el target.

## 3. Parámetros del job

| Parámetro | Tipo | Obligatorio | Default | Uso |
|---|---|---|---|---|
| `RUN_ID` | Integer | Sí | `0` | `BATCH_RUN_ID` en los cuatro targets |
| `RUN_MODE` | String | Sí | `INCREMENTAL` | `FULL`/`INCREMENTAL` en las cuatro queries |
| `WM_PRODUCT` | String | No | `1970-01-01 00:00:00` | corte de `erp.products.updated_at` |
| `WM_STORE` | String | No | `1970-01-01 00:00:00` | corte de `erp.stores.updated_at` |
| `WM_ORDER` | String | No | `1970-01-01 00:00:00` | corte de `erp.orders.updated_at` |
| `WM_ORDER_LINE` | String | No | `1970-01-01 00:00:00` | corte de `erp.order_lines.updated_at` |

## 4. Secuencia de stages

### 4.1 Flujo producto

```text
ODB_SRC_ERP_PRODUCTS → LNK_PRODUCT → TRF_PRODUCT → LNK_PRODUCT_OUT → ORA_TGT_STG_PRODUCT
```

| Stage | Tipo | Nombre | Propiedades clave |
|---|---|---|---|
| Source | ODBC Connector | `ODB_SRC_ERP_PRODUCTS` | `CONN_POSTGRES_ERP`, query 5.1, source |
| Transform | Parallel Transformer | `TRF_PRODUCT` | `BATCH_RUN_ID=RUN_ID`, `IS_ACTIVE` ya viene Y/N del SQL |
| Target | Oracle Connector | `ORA_TGT_STG_PRODUCT` | `NEXUS_STG.S_PRODUCT`, Insert, fail on row errors |

### 4.2 Flujo tienda

```text
ODB_SRC_ERP_STORES → LNK_STORE → TRF_STORE → LNK_STORE_OUT → ORA_TGT_STG_STORE
```

| Stage | Tipo | Nombre | Propiedades clave |
|---|---|---|---|
| Source | ODBC Connector | `ODB_SRC_ERP_STORES` | `CONN_POSTGRES_ERP`, query 5.2 |
| Transform | Parallel Transformer | `TRF_STORE` | `BATCH_RUN_ID=RUN_ID` |
| Target | Oracle Connector | `ORA_TGT_STG_STORE` | `NEXUS_STG.S_STORE`, Insert |

### 4.3 Flujo pedido

```text
ODB_SRC_ERP_ORDERS → LNK_ORDER → TRF_ORDER → LNK_ORDER_OUT → ORA_TGT_STG_ORDER
```

| Stage | Tipo | Nombre | Propiedades clave |
|---|---|---|---|
| Source | ODBC Connector | `ODB_SRC_ERP_ORDERS` | `CONN_POSTGRES_ERP`, query 5.3 con `JOIN erp.stores` |
| Transform | Parallel Transformer | `TRF_ORDER` | `BATCH_RUN_ID=RUN_ID`; `STORE_CODE` viene del JOIN |
| Target | Oracle Connector | `ORA_TGT_STG_ORDER` | `NEXUS_STG.S_ORDER`, Insert |

### 4.4 Flujo línea

```text
ODB_SRC_ERP_ORDER_LINES → LNK_ORDER_LINE → TRF_ORDER_LINE → LNK_ORDER_LINE_OUT → ORA_TGT_STG_ORDER_LINE
```

| Stage | Tipo | Nombre | Propiedades clave |
|---|---|---|---|
| Source | ODBC Connector | `ODB_SRC_ERP_ORDER_LINES` | `CONN_POSTGRES_ERP`, query 5.4 |
| Transform | Parallel Transformer | `TRF_ORDER_LINE` | `BATCH_RUN_ID=RUN_ID` |
| Target | Oracle Connector | `ORA_TGT_STG_ORDER_LINE` | `NEXUS_STG.S_ORDER_LINE`, Insert |

Los cuatro flujos están desconectados entre sí a propósito: no hay un `Join` en DataStage que pueda bloquear el pipeline. La integridad `order_lines.order_id → orders.order_id` se resuelve en PostgreSQL y se verifica en DQ después de staging.

### 4.5 Propiedades comunes de los targets

- Connection: `CONN_ORACLE_NEXUS`.
- Write mode: **Insert**.
- `Generate SQL at runtime`: **Yes**; no mapear `LOADED_AT`.
- `Fail on row errors`: **Yes**.
- `Record count`: **0** (transacción completa por target) o alto; no deje commits cada 1 fila.
- Partitioning: `Same`/`Auto`.

`Before SQL` por target:

```sql
-- ORA_TGT_STG_PRODUCT
DELETE FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = #RUN_ID#;

-- ORA_TGT_STG_STORE
DELETE FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = #RUN_ID#;

-- ORA_TGT_STG_ORDER
DELETE FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = #RUN_ID#;

-- ORA_TGT_STG_ORDER_LINE
DELETE FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = #RUN_ID#;
```

Si un target falla, los otros pueden haber hecho commit; la secuencia aborta y la reejecución con el mismo `RUN_ID` borra los cuatro lotes y recarga. No se avanza a DQ hasta que el job completo termine bien.

## 5. SQL de referencia

### 5.1 Productos

```sql
SELECT
  product_id,
  sku,
  product_name,
  category,
  brand,
  unit_price,
  unit_cost,
  CASE WHEN is_active THEN 'Y' ELSE 'N' END AS is_active,
  created_at,
  updated_at
FROM erp.products
WHERE ('#RUN_MODE#' = 'FULL'
       OR updated_at >= TO_TIMESTAMP('#WM_PRODUCT#', 'YYYY-MM-DD HH24:MI:SS'))
ORDER BY product_id;
```

### 5.2 Tiendas

```sql
SELECT
  store_id,
  store_code,
  store_name,
  city,
  region,
  channel,
  created_at,
  updated_at
FROM erp.stores
WHERE ('#RUN_MODE#' = 'FULL'
       OR updated_at >= TO_TIMESTAMP('#WM_STORE#', 'YYYY-MM-DD HH24:MI:SS'))
ORDER BY store_id;
```

### 5.3 Pedidos

```sql
SELECT
  o.order_id,
  o.customer_id,
  s.store_code,
  o.order_ts,
  o.status,
  o.currency,
  o.gross_amount,
  o.discount_amount,
  o.net_amount,
  o.created_at,
  o.updated_at
FROM erp.orders o
JOIN erp.stores s ON s.store_id = o.store_id
WHERE ('#RUN_MODE#' = 'FULL'
       OR o.updated_at >= TO_TIMESTAMP('#WM_ORDER#', 'YYYY-MM-DD HH24:MI:SS'))
ORDER BY o.order_id;
```

### 5.4 Líneas

```sql
SELECT
  order_line_id,
  order_id,
  product_id,
  quantity,
  unit_price,
  discount_amount,
  line_net,
  updated_at
FROM erp.order_lines
WHERE ('#RUN_MODE#' = 'FULL'
       OR updated_at >= TO_TIMESTAMP('#WM_ORDER_LINE#', 'YYYY-MM-DD HH24:MI:SS'))
ORDER BY order_line_id;
```

Notas:

- `TO_TIMESTAMP` es PostgreSQL. No use `STR_TO_DATE` aquí.
- `#RUN_MODE#`, `#WM_*#` son parámetros de DataStage. En el SQL se interpolan dentro de las comillas simples.
- El `ORDER BY` no garantiza orden global en paralelo; es solo reproducibilidad de la extracción de una partición.

## 6. Modos full e incremental

- **FULL:** las cuatro queries usan `OR '#RUN_MODE#' = 'FULL'` y extraen todo. Los watermarks pueden venir con default.
- **INCREMENTAL:** cada entidad usa su propio watermark. El límite es inclusivo (`>=`), igual que Bash.
- **Invariante de pedidos/líneas:** la fuente mantiene `orders.updated_at >= MAX(order_lines.updated_at)` del pedido. Si una línea cambia y la cabecera no se actualiza, el incremental puede dejar una línea huérfana en staging; `PKG_DQ` la marca CRITICAL y la corrida aborta. No “arregle” esto en DataStage: corríjalo en la fuente o extraiga la cabecera por `order_id` de las líneas modificadas. Esta dependencia se documenta en `docs/data-model.md`.
- Si un watermark llega vacío, el wrapper lo reemplaza por `1970-01-01 00:00:00`; esa entidad se extrae completa. No es un incremental silencioso.

## 7. Claves, idempotencia y transacción

| Entidad | Clave de negocio | Clave de lote | Antes de insertar |
|---|---|---|---|
| Producto | `PRODUCT_ID` / `SKU` | `(BATCH_RUN_ID, PRODUCT_ID)` | `DELETE ... S_PRODUCT WHERE BATCH_RUN_ID=RUN_ID` |
| Tienda | `STORE_ID` / `STORE_CODE` | `(BATCH_RUN_ID, STORE_ID)` | `DELETE ... S_STORE WHERE BATCH_RUN_ID=RUN_ID` |
| Pedido | `ORDER_ID` | `(BATCH_RUN_ID, ORDER_ID)` | `DELETE ... S_ORDER WHERE BATCH_RUN_ID=RUN_ID` |
| Línea | `ORDER_LINE_ID` | `(BATCH_RUN_ID, ORDER_LINE_ID)` | `DELETE ... S_ORDER_LINE WHERE BATCH_RUN_ID=RUN_ID` |

No hay constraints únicas en staging; la unicidad se valida en DQ y en las claves del DW. No use `TRUNCATE` en los targets: borraría otras corridas.

## 8. Errores y rechazos

| Situación | Comportamiento |
|---|---|
| PostgreSQL no responde / usuario sin SELECT | Falla el flujo; el job completo falla; no se ejecuta DQ |
| `orders` sin tienda en el JOIN | Imposible por FK en PostgreSQL; si se rompe, la fila no se carga y el job falla |
| `is_active` distinto de boolean | Falla la conversión en PostgreSQL/ODBC; revisar driver |
| `quantity <= 0` | PostgreSQL tiene `CHECK`; si se saltara, DQ de POS no aplica, pero la lógica de hechos asumiría datos inválidos. Falle en la fuente |
| `unit_price`/montos negativos | PostgreSQL tiene `CHECK` en `products.unit_price/unit_cost`; los pedidos se validan en DQ/reconciliación |
| Target Oracle falla por tipo/nulidad | `Fail on row errors=Yes`; el job falla y Director muestra la fila |
| Un flujo falla y otros hicieron commit | La secuencia aborta; reejecutar el mismo `RUN_ID` borra los cuatro lotes y recarga |

No hay `STG_REJECT` para ERP en este job. Las reglas `ERP_PRODUCT_NEGATIVE_PRICE`, `ERP_ORDER_LINE_ORPHAN_PRODUCT`, `ERP_ORDER_LINE_ORPHAN_ORDER` y `ERP_ORDER_ORPHAN_CUSTOMER` se evalúan en `JOB_UTL_DQ_CHECKS`.

## 9. Criterios de aceptación

```sql
-- Conteos por entidad en el lote.
SELECT 'PRODUCT' AS ENTITY, COUNT(*) AS N FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = &run_id
UNION ALL
SELECT 'STORE', COUNT(*) FROM NEXUS_STG.S_STORE WHERE BATCH_RUN_ID = &run_id
UNION ALL
SELECT 'ORDER', COUNT(*) FROM NEXUS_STG.S_ORDER WHERE BATCH_RUN_ID = &run_id
UNION ALL
SELECT 'ORDER_LINE', COUNT(*) FROM NEXUS_STG.S_ORDER_LINE WHERE BATCH_RUN_ID = &run_id;

-- Duplicados de claves de negocio (deben ser 0).
SELECT PRODUCT_ID, COUNT(*) FROM NEXUS_STG.S_PRODUCT
 WHERE BATCH_RUN_ID = &run_id GROUP BY PRODUCT_ID HAVING COUNT(*) > 1;
SELECT STORE_ID, COUNT(*) FROM NEXUS_STG.S_STORE
 WHERE BATCH_RUN_ID = &run_id GROUP BY STORE_ID HAVING COUNT(*) > 1;
SELECT ORDER_ID, COUNT(*) FROM NEXUS_STG.S_ORDER
 WHERE BATCH_RUN_ID = &run_id GROUP BY ORDER_ID HAVING COUNT(*) > 1;
SELECT ORDER_LINE_ID, COUNT(*) FROM NEXUS_STG.S_ORDER_LINE
 WHERE BATCH_RUN_ID = &run_id GROUP BY ORDER_LINE_ID HAVING COUNT(*) > 1;

-- IS_ACTIVE solo Y/N.
SELECT IS_ACTIVE, COUNT(*) FROM NEXUS_STG.S_PRODUCT
 WHERE BATCH_RUN_ID = &run_id GROUP BY IS_ACTIVE;

-- Líneas cuyo pedido no está en el mismo lote (debe ser 0; DQ lo exige).
SELECT COUNT(*) AS ORPHAN_LINES
  FROM NEXUS_STG.S_ORDER_LINE L
 WHERE L.BATCH_RUN_ID = &run_id
   AND NOT EXISTS (SELECT 1 FROM NEXUS_STG.S_ORDER O
                    WHERE O.BATCH_RUN_ID = L.BATCH_RUN_ID
                      AND O.ORDER_ID = L.ORDER_ID);

-- Montos de cabecera coherentes (si la fuente lo garantiza, debe ser 0 diferencias).
SELECT COUNT(*) AS BAD_HEADERS
  FROM NEXUS_STG.S_ORDER
 WHERE BATCH_RUN_ID = &run_id
   AND ABS(NET_AMOUNT - (GROSS_AMOUNT - DISCOUNT_AMOUNT)) > 0.05;

-- LOADED_AT poblado.
SELECT COUNT(*) AS SIN_LOADED_AT
  FROM NEXUS_STG.S_PRODUCT WHERE BATCH_RUN_ID = &run_id AND LOADED_AT IS NULL;
```

Criterios:

- Los conteos deben coincidir con las queries fuente ejecutadas con el mismo modo/watermark; guarde ambos.
- Duplicados = 0 en las cuatro entidades.
- `IS_ACTIVE` solo `Y`/`N`.
- `ORPHAN_LINES` = 0; si no, DQ crítica abortará la corrida.
- Reejecutar el mismo `RUN_ID` no cambia los conteos.
- En full, `S_STORE` debe contener todas las tiendas; en incremental puede contener solo las cambiadas. No exija que `S_ORDER.store_code` esté en `S_STORE` del mismo lote; el hecho resuelve `DIM_STORE` por `STORE_CODE`.

## 10. Evidencia a capturar

1. Captura de Designer con los cuatro flujos y los 12 stages.
2. Capturas de las cuatro queries y de los cuatro `Before SQL` (sin password).
3. `dsjob -jobinfo`/`-logsum` del job; `-logdetail` con conteos por link.
4. Conteos fuente en PostgreSQL (una consulta por entidad) y conteos staging.
5. Resultado de las consultas de la sección 9 con `RUN_ID` y timestamp.
6. Captura de Director mostrando los cuatro links sin filas rechazadas.
7. Hash del export/manifiesto; no incluir credenciales.

## 11. Notas de construcción

- Si usa un solo ODBC Connector para las cuatro queries, no es posible: cada flujo necesita su propio source stage. Mantenga cuatro conexiones lógicas al mismo DSN.
- No una los cuatro flujos con un `Funnel` ni un `Join` artificial; perdería el paralelismo y podría bloquear.
- Si el conector nativo PostgreSQL no está disponible, ODBC con psqlODBC 16 es la ruta documentada. Verifique el mapeo de `timestamp(0)` y `numeric`.
- Si su versión de DataStage no permite cuatro flujos en un job, divida en cuatro jobs como se indica en 1.1; no cambie los contratos.
- El job no registra archivos ni hace archive; eso queda en el scheduler/wrapper (ver README principal, diferencias con Bash).
