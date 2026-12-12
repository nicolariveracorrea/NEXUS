# Modelos y datastores ODI para NEXUS

Este documento define los modelos, datastores, columnas, claves y estrategias incrementales que deben existir en ODI para el pipeline NEXUS. Las columnas y tipos están copiados de los DDL reales del repositorio; no son una aproximación.

> **Estado:** diseñado y revisado estáticamente contra:
> - `docker/mysql/initdb/00_schema.sql` y `10_data.sql`
> - `docker/postgres/initdb/00_schema.sql` y `10_data.sql`
> - `sql/oracle/setup/11_stg_ddl.sql`, `11b_ext_tables.sql`, `12_dw_ddl.sql`
> - `sql/oracle/packages/22_pkg_dw_load.sql`, `24_pkg_stg_load.sql`, `21_pkg_dq.sql`
>
> No ejecutado en ODI.

---

## 1. Modelos

| Modelo ODI | Tecnología | Logical schema | Contenido |
|---|---|---|---|
| `NEXUS_CRM` | MySQL | `NEXUS_CRM_LS` | `crm.customers` |
| `NEXUS_ERP` | PostgreSQL | `NEXUS_ERP_LS` | `erp.stores`, `erp.products`, `erp.orders`, `erp.order_lines` |
| `NEXUS_STG` | Oracle | `NEXUS_STG_LS` | `S_CUSTOMER`, `S_PRODUCT`, `S_STORE`, `S_ORDER`, `S_ORDER_LINE`, `S_POS_SALES`, `STG_REJECT` |
| `NEXUS_DW` | Oracle | `NEXUS_DW_LS` | `DIM_DATE`, `DIM_CUSTOMER`, `DIM_PRODUCT`, `DIM_STORE`, `FCT_SALES` |
| `NEXUS_CTL` | Oracle | `NEXUS_CTL_LS` | `ETL_RUN`, `ETL_STEP`, `ETL_ERROR`, `DQ_RESULT`, `FILE_REGISTRY`, `WATERMARK` (y vistas) |
| `NEXUS_POS_FILE` | File | `NEXUS_FILE_LS` | archivo `sales_pos_YYYY-MM-DD.csv` / `pos_sales_YYYY-MM-DD.dat` |

Regla de nombres: en Oracle los objetos y columnas se ven en mayúsculas; en MySQL/PostgreSQL el catálogo puede conservar minúsculas. ODI normaliza según la tecnología. En los mappings, referenciar por el nombre del datastore y no por SQL hardcodeado; si se usa SQL nativo, respetar el caso real de cada motor (`crm.customers`, `erp.orders`, `NEXUS_STG.S_CUSTOMER`).

---

## 2. Modelo `NEXUS_CRM` (MySQL)

### 2.1 Datastore `CUSTOMERS`

Tabla física: `crm.customers`.

| Columna | Tipo MySQL | Nulo | Clave/índice | Notas |
|---|---|---|---|---|
| `customer_id` | `BIGINT` | NO | PK `PRIMARY` | Entero de negocio; en Oracle se guarda `NUMBER(12)` |
| `doc_type` | `VARCHAR(10)` | NO | | `RUT`, etc. |
| `doc_number` | `VARCHAR(20)` | NO | UK `uk_customers_doc` | Documento único |
| `first_name` | `VARCHAR(60)` | NO | | |
| `last_name` | `VARCHAR(60)` | NO | | |
| `email` | `VARCHAR(120)` | SÍ | | DQ: email inválido es WARN |
| `phone` | `VARCHAR(30)` | SÍ | | |
| `city` | `VARCHAR(60)` | NO | | |
| `region` | `VARCHAR(60)` | NO | | |
| `segment` | `VARCHAR(20)` | NO | default `'RETAIL'` | En staging es nullable; DQ avisa si falta |
| `created_at` | `DATETIME` | NO | | → `SRC_CREATED_AT` |
| `updated_at` | `DATETIME` | NO | índice `ix_customers_updated` | Watermark incremental |

Claves ODI:

- Primary key: `customer_id`.
- Alternate key: `doc_number`.
- Índice de extracción: `updated_at`.

Estrategia incremental:

```sql
-- FULL
SELECT ... FROM crm.customers;

-- INCREMENTAL
SELECT ... FROM crm.customers
 WHERE updated_at >= STR_TO_DATE('#WM_CRM_CUSTOMERS', '%Y-%m-%d %H:%i:%s');
```

Se usa `>=`, no `>`, para no perder filas con la misma marca de tiempo que el watermark. La carga a staging es idempotente por merge sobre `BATCH_RUN_ID + CUSTOMER_ID`.

---

## 3. Modelo `NEXUS_ERP` (PostgreSQL)

### 3.1 Datastore `STORES`

Tabla física: `erp.stores`.

| Columna | Tipo PostgreSQL | Nulo | Clave/índice | Notas |
|---|---|---|---|---|
| `store_id` | `integer` | NO | PK | `NUMBER(10)` en staging |
| `store_code` | `varchar(10)` | NO | UK | `ST001`…`ST040` |
| `store_name` | `varchar(80)` | NO | | |
| `city` | `varchar(60)` | NO | | |
| `region` | `varchar(60)` | NO | | |
| `channel` | `varchar(20)` | NO | | `RETAIL`, `OUTLET`, `EXPRESS` |
| `created_at` | `timestamp(0)` | NO | | |
| `updated_at` | `timestamp(0)` | NO | índice `ix_stores_updated` | Watermark |

### 3.2 Datastore `PRODUCTS`

Tabla física: `erp.products`.

| Columna | Tipo PostgreSQL | Nulo | Clave/índice | Notas |
|---|---|---|---|---|
| `product_id` | `integer` | NO | PK | `NUMBER(12)` en staging |
| `sku` | `varchar(20)` | NO | UK | `ELE-0001`, etc. |
| `product_name` | `varchar(120)` | NO | | |
| `category` | `varchar(40)` | NO | | |
| `brand` | `varchar(60)` | SÍ | | |
| `unit_price` | `numeric(12,2)` | NO | CHECK `>= 0` | DQ crítica si negativa |
| `unit_cost` | `numeric(12,2)` | NO | CHECK `>= 0` | DQ crítica si negativa |
| `is_active` | `boolean` | NO | default `true` | Convertir a `CHAR(1)` `Y/N` |
| `created_at` | `timestamp(0)` | NO | | |
| `updated_at` | `timestamp(0)` | NO | índice `ix_products_updated` | Watermark |

### 3.3 Datastore `ORDERS`

Tabla física: `erp.orders`.

| Columna | Tipo PostgreSQL | Nulo | Clave/índice | Notas |
|---|---|---|---|---|
| `order_id` | `bigint` | NO | PK | `NUMBER(14)` en staging |
| `store_id` | `integer` | NO | FK → `erp.stores.store_id` | En staging se guarda `STORE_CODE`, no el id |
| `customer_id` | `bigint` | NO | | `NUMBER(12)` en staging |
| `order_ts` | `timestamp(0)` | NO | | Fecha/hora del pedido; se usa para `DATE_KEY` y point-in-time |
| `status` | `varchar(20)` | NO | CHECK `PAID/PENDING/CANCELLED` | El hecho sólo carga `PAID` |
| `currency` | `char(3)` | NO | default `'CLP'` | |
| `gross_amount` | `numeric(14,2)` | NO | | |
| `discount_amount` | `numeric(14,2)` | NO | default `0` | |
| `net_amount` | `numeric(14,2)` | NO | | |
| `created_at` | `timestamp(0)` | NO | | |
| `updated_at` | `timestamp(0)` | NO | índice `ix_orders_updated` | Watermark |

### 3.4 Datastore `ORDER_LINES`

Tabla física: `erp.order_lines`.

| Columna | Tipo PostgreSQL | Nulo | Clave/índice | Notas |
|---|---|---|---|---|
| `order_line_id` | `bigint` | NO | PK | `NUMBER(14)` en staging |
| `order_id` | `bigint` | NO | FK → `erp.orders.order_id` | |
| `product_id` | `integer` | NO | FK → `erp.products.product_id` | |
| `quantity` | `integer` | NO | CHECK `> 0` | |
| `unit_price` | `numeric(12,2)` | NO | | |
| `discount_amount` | `numeric(14,2)` | NO | default `0` | |
| `line_net` | `numeric(14,2)` | NO | | |
| `updated_at` | `timestamp(0)` | NO | índice `ix_order_lines_updated` | Watermark |

No hay `created_at` en `order_lines`. No inventar esa columna.

### 3.5 Estrategia incremental ERP

Watermarks independientes, tal como los usa `scripts/steps.sh`:

| Entidad | Watermark en `NEXUS_CTL.WATERMARK` | Columna de filtro |
|---|---|---|
| Productos | `POSTGRES`.`ERP.PRODUCTS` | `products.updated_at` |
| Tiendas | `POSTGRES`.`ERP.STORES` | `stores.updated_at` |
| Pedidos | `POSTGRES`.`ERP.ORDERS` | `orders.updated_at` |
| Líneas | `POSTGRES`.`ERP.ORDER_LINES` | `order_lines.updated_at` |

Filtros:

```sql
-- FULL: sin WHERE
-- INCREMENTAL:
WHERE updated_at >= TIMESTAMP '#WM_ERP_PRODUCTS'
WHERE updated_at >= TIMESTAMP '#WM_ERP_STORES'
WHERE o.updated_at >= TIMESTAMP '#WM_ERP_ORDERS'
WHERE l.updated_at >= TIMESTAMP '#WM_ERP_ORDER_LINES'
```

**Extracción bidireccional de pedidos/líneas:** el pipeline Bash actual ya incluye ambas direcciones:

- Si cambia una cabecera (`orders.updated_at >= watermark`), se extraen todas sus líneas aunque las líneas no hayan cambiado.
- Si cambia una línea (`order_lines.updated_at >= watermark`), se extrae su cabecera aunque la cabecera no haya cambiado.

Motivo: si un pedido pasa de `PENDING` a `PAID` pero sus líneas no se modifican, el hecho no vería las líneas; y si sólo cambia una línea, el hecho necesita la cabecera para `ORDER_TS`, `STATUS`, `CURRENCY` y `STORE_CODE`. La capa ODI debe replicar ambas condiciones:

```sql
-- Líneas: líneas cambiadas o líneas de un pedido cambiado
WHERE l.updated_at >= TIMESTAMP '#WM_ERP_ORDER_LINES'
   OR EXISTS (
        SELECT 1
          FROM erp.orders o
         WHERE o.order_id = l.order_id
           AND o.updated_at >= TIMESTAMP '#WM_ERP_ORDERS'
      )

-- Pedidos: pedidos cambiados o pedidos con alguna línea cambiada
WHERE o.updated_at >= TIMESTAMP '#WM_ERP_ORDERS'
   OR EXISTS (
        SELECT 1
          FROM erp.order_lines l
         WHERE l.order_id = o.order_id
           AND l.updated_at >= TIMESTAMP '#WM_ERP_ORDER_LINES'
      )
```

Si el watermark correspondiente es NULL (primer run incremental), la condición `>= NULL` no filtra; el load plan debe tratar ese caso como full para la entidad, igual que el Bash. El watermark de líneas sigue siendo `MAX(order_lines.updated_at)`; la condición del padre es adicional.

---

## 4. Modelo `NEXUS_STG` (Oracle)

Las tablas de staging no tienen PK declarada. Se cargan por batch y se truncan al inicio de cada pipeline (`NEXUS_STG.PKG_STG_ADMIN.PRUNE_ALL(30)`). Para ODI se definen claves lógicas (no constraints) que permiten merge idempotente.

### 4.1 `S_CUSTOMER`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica (junto a `CUSTOMER_ID`) | `#RUN_ID` |
| `CUSTOMER_ID` | `NUMBER(12)` | NO | PK lógica | `customers.customer_id` |
| `DOC_TYPE` | `VARCHAR2(10 CHAR)` | NO | | `doc_type` |
| `DOC_NUMBER` | `VARCHAR2(20 CHAR)` | NO | AK | `doc_number` |
| `FIRST_NAME` | `VARCHAR2(60 CHAR)` | NO | | `first_name` |
| `LAST_NAME` | `VARCHAR2(60 CHAR)` | NO | | `last_name` |
| `EMAIL` | `VARCHAR2(120 CHAR)` | SÍ | | `email` |
| `PHONE` | `VARCHAR2(30 CHAR)` | SÍ | | `phone` |
| `CITY` | `VARCHAR2(60 CHAR)` | NO | | `city` |
| `REGION` | `VARCHAR2(60 CHAR)` | NO | | `region` |
| `SEGMENT` | `VARCHAR2(20 CHAR)` | SÍ | | `segment` (default `RETAIL` en DW) |
| `SRC_CREATED_AT` | `TIMESTAMP` | NO | | `created_at` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | NO | índice de batch | `updated_at` |
| `LOADED_AT` | `TIMESTAMP` | NO | default `SYSTIMESTAMP` | literal |

Índice: `IX_S_CUSTOMER_BATCH (BATCH_RUN_ID)`.

### 4.2 `S_PRODUCT`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica | `#RUN_ID` |
| `PRODUCT_ID` | `NUMBER(12)` | NO | PK lógica | `products.product_id` |
| `SKU` | `VARCHAR2(20 CHAR)` | NO | AK | `sku` |
| `PRODUCT_NAME` | `VARCHAR2(120 CHAR)` | NO | | `product_name` |
| `CATEGORY` | `VARCHAR2(40 CHAR)` | NO | | `category` |
| `BRAND` | `VARCHAR2(60 CHAR)` | SÍ | | `brand` |
| `UNIT_PRICE` | `NUMBER(12,2)` | NO | | `unit_price` |
| `UNIT_COST` | `NUMBER(12,2)` | NO | | `unit_cost` |
| `IS_ACTIVE` | `CHAR(1)` | NO | | `CASE WHEN is_active THEN 'Y' ELSE 'N' END` |
| `SRC_CREATED_AT` | `TIMESTAMP` | NO | | `created_at` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | NO | | `updated_at` |
| `LOADED_AT` | `TIMESTAMP` | NO | default | literal |

Índice: `IX_S_PRODUCT_BATCH (BATCH_RUN_ID)`.

### 4.3 `S_STORE`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica | `#RUN_ID` |
| `STORE_ID` | `NUMBER(10)` | NO | PK lógica | `stores.store_id` |
| `STORE_CODE` | `VARCHAR2(10 CHAR)` | NO | AK | `stores.store_code` |
| `STORE_NAME` | `VARCHAR2(80 CHAR)` | NO | | `store_name` |
| `CITY` | `VARCHAR2(60 CHAR)` | NO | | `city` |
| `REGION` | `VARCHAR2(60 CHAR)` | NO | | `region` |
| `CHANNEL` | `VARCHAR2(20 CHAR)` | NO | | `channel` |
| `SRC_CREATED_AT` | `TIMESTAMP` | NO | | `created_at` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | NO | | `updated_at` |
| `LOADED_AT` | `TIMESTAMP` | NO | default | literal |

Índice: `IX_S_STORE_BATCH (BATCH_RUN_ID)`.

### 4.4 `S_ORDER`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica | `#RUN_ID` |
| `ORDER_ID` | `NUMBER(14)` | NO | PK lógica | `orders.order_id` |
| `CUSTOMER_ID` | `NUMBER(12)` | NO | | `orders.customer_id` |
| `STORE_CODE` | `VARCHAR2(10 CHAR)` | NO | | `stores.store_code` (join por `store_id`) |
| `ORDER_TS` | `TIMESTAMP` | NO | | `orders.order_ts` |
| `STATUS` | `VARCHAR2(20 CHAR)` | NO | | `orders.status` |
| `CURRENCY` | `CHAR(3)` | NO | | `orders.currency` |
| `GROSS_AMOUNT` | `NUMBER(14,2)` | NO | | `orders.gross_amount` |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | NO | | `orders.discount_amount` |
| `NET_AMOUNT` | `NUMBER(14,2)` | NO | | `orders.net_amount` |
| `SRC_CREATED_AT` | `TIMESTAMP` | NO | | `orders.created_at` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | NO | | `orders.updated_at` |
| `LOADED_AT` | `TIMESTAMP` | NO | default | literal |

Índice: `IX_S_ORDER_BATCH (BATCH_RUN_ID)`.

### 4.5 `S_ORDER_LINE`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica | `#RUN_ID` |
| `ORDER_LINE_ID` | `NUMBER(14)` | NO | PK lógica | `order_lines.order_line_id` |
| `ORDER_ID` | `NUMBER(14)` | NO | | `order_lines.order_id` |
| `PRODUCT_ID` | `NUMBER(12)` | NO | | `order_lines.product_id` |
| `QUANTITY` | `NUMBER(10)` | NO | | `order_lines.quantity` |
| `UNIT_PRICE` | `NUMBER(12,2)` | NO | | `order_lines.unit_price` |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | NO | | `order_lines.discount_amount` |
| `LINE_NET` | `NUMBER(14,2)` | NO | | `order_lines.line_net` |
| `SRC_UPDATED_AT` | `TIMESTAMP` | NO | | `order_lines.updated_at` |
| `LOADED_AT` | `TIMESTAMP` | NO | default | literal |

Índices: `IX_S_ORDER_LINE_BATCH (BATCH_RUN_ID)`, `IX_S_ORDER_LINE_ORDER (ORDER_ID)`.

### 4.6 `S_POS_SALES`

| Columna | Tipo Oracle | Nulo | Clave lógica | Origen |
|---|---|---|---|---|
| `BATCH_RUN_ID` | `NUMBER` | NO | PK lógica | `#RUN_ID` |
| `SALE_DATE` | `DATE` | NO | PK lógica | campo 1 del archivo `YYYY-MM-DD` |
| `STORE_CODE` | `VARCHAR2(10 CHAR)` | NO | PK lógica | campo 2 |
| `SKU` | `VARCHAR2(20 CHAR)` | NO | PK lógica | campo 3 |
| `QUANTITY` | `NUMBER(10)` | NO | | campo 4 |
| `GROSS_AMOUNT` | `NUMBER(14,2)` | NO | | campo 5 |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | NO | | campo 6 |
| `NET_AMOUNT` | `NUMBER(14,2)` | NO | | campo 7 |
| `CURRENCY` | `CHAR(3)` | NO | | campo 8 |
| `TXN_COUNT` | `NUMBER(8)` | NO | | campo 9 |
| `SOURCE_FILE` | `VARCHAR2(255)` | NO | | nombre del archivo / etiqueta |
| `LOADED_AT` | `TIMESTAMP` | NO | default | literal |

Índice: `IX_S_POS_BATCH (BATCH_RUN_ID)`.

La clave lógica `BATCH_RUN_ID + SALE_DATE + STORE_CODE + SKU` es la misma que usa la regla DQ `POS_DUPLICATE_BUSINESS_KEY`; si hay duplicados en el batch, la regla es CRITICAL y el pipeline debe abortar antes del hecho.

### 4.7 `STG_REJECT`

| Columna | Tipo Oracle | Nulo | Notas |
|---|---|---|---|
| `REJECT_ID` | `NUMBER` identity | NO | PK real |
| `RUN_ID` | `NUMBER` | NO | run de auditoría |
| `ENTITY` | `VARCHAR2(40 CHAR)` | NO | `POS_SALES`, etc. |
| `RULE_CODE` | `VARCHAR2(60 CHAR)` | NO | regla DQ |
| `SEVERITY` | `VARCHAR2(10 CHAR)` | NO | `INFO/WARN/CRITICAL` |
| `SOURCE_KEY` | `VARCHAR2(200 CHAR)` | NO | clave de la fila rechazada |
| `PAYLOAD` | `VARCHAR2(1000 CHAR)` | SÍ | detalle |
| `CREATED_AT` | `TIMESTAMP` | NO | default |

Índice: `IX_STG_REJECT_RUN (RUN_ID)`.

---

## 5. Modelo `NEXUS_DW` (Oracle)

### 5.1 `DIM_DATE`

| Columna | Tipo | Nulo | Clave |
|---|---|---|---|
| `DATE_KEY` | `NUMBER(8)` | NO | PK |
| `FULL_DATE` | `DATE` | NO | |
| `YEAR_NUMBER` | `NUMBER(4)` | NO | |
| `QUARTER_NUMBER` | `NUMBER(1)` | NO | |
| `MONTH_NUMBER` | `NUMBER(2)` | NO | |
| `MONTH_NAME` | `VARCHAR2(12 CHAR)` | NO | |
| `DAY_NUMBER` | `NUMBER(2)` | NO | |
| `DAY_OF_WEEK` | `NUMBER(1)` | NO | |
| `DAY_NAME` | `VARCHAR2(12 CHAR)` | NO | |
| `ISO_WEEK` | `NUMBER(2)` | NO | |
| `IS_WEEKEND` | `CHAR(1)` | NO | CHECK `Y/N` |

Poblada por `40_seed_dim_date.sql`: desde `2015-01-01` hasta `2035-12-31`, más el miembro `-1` (`1900-01-01`, `UNKNOWN`). No se carga por ODI; es una dimensión estática. El preflight del pipeline exige más de 3.000 filas.

### 5.2 `DIM_CUSTOMER` (SCD2)

| Columna | Tipo | Nulo | Clave/nota |
|---|---|---|---|
| `CUSTOMER_KEY` | `NUMBER` identity | NO | PK surrogate |
| `CUSTOMER_ID` | `NUMBER(12)` | NO | clave de negocio |
| `DOC_TYPE` | `VARCHAR2(10 CHAR)` | NO | |
| `DOC_NUMBER` | `VARCHAR2(20 CHAR)` | NO | |
| `FULL_NAME` | `VARCHAR2(140 CHAR)` | NO | `TRIM(FIRST_NAME || ' ' || LAST_NAME)` |
| `EMAIL` | `VARCHAR2(120 CHAR)` | SÍ | |
| `PHONE` | `VARCHAR2(30 CHAR)` | SÍ | |
| `CITY` | `VARCHAR2(60 CHAR)` | NO | |
| `REGION` | `VARCHAR2(60 CHAR)` | NO | |
| `SEGMENT` | `VARCHAR2(20 CHAR)` | NO | `NVL(SEGMENT,'RETAIL')` |
| `VALID_FROM` | `TIMESTAMP` | NO | primera versión: `SRC_CREATED_AT`; nueva: `SRC_UPDATED_AT` |
| `VALID_TO` | `TIMESTAMP` | NO | default `9999-12-31 23:59:59` |
| `IS_CURRENT` | `CHAR(1)` | NO | `Y/N` |
| `VERSION_NO` | `NUMBER(4)` | NO | empieza en 1; +1 por cambio |
| `ROW_HASH` | `VARCHAR2(64)` | NO | SHA256 del paquete |
| `LAST_LOADED_AT` | `TIMESTAMP` | NO | default `SYSTIMESTAMP` |

Constraints reales:

- PK `PK_DIM_CUSTOMER (CUSTOMER_KEY)`.
- UK `UK_DIM_CUSTOMER_VER (CUSTOMER_ID, VERSION_NO)`.
- CHECK `IS_CURRENT IN ('Y','N')`, `VALID_FROM <= VALID_TO`.
- Índice único funcional `UX_DIM_CUSTOMER_ONE_CURRENT` sobre `CASE WHEN IS_CURRENT='Y' THEN CUSTOMER_ID END`: garantiza una sola versión corriente por cliente.

Miembro desconocido: `CUSTOMER_KEY = -1`, `CUSTOMER_ID = -1`, `FULL_NAME='UNKNOWN'`, `SEGMENT='UNKNOWN'`, `VERSION_NO=0`.

Hash exacto del paquete (`22_pkg_dw_load.sql`):

```sql
RAWTOHEX(STANDARD_HASH(
  NVL(UPPER(TRIM(DOC_TYPE)),   '~') || '|' ||
  NVL(UPPER(TRIM(DOC_NUMBER)), '~') || '|' ||
  NVL(UPPER(TRIM(FIRST_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(LAST_NAME)),  '~') || '|' ||
  NVL(UPPER(TRIM(EMAIL)),      '~') || '|' ||
  NVL(TRIM(PHONE),             '~') || '|' ||
  NVL(UPPER(TRIM(CITY)),       '~') || '|' ||
  NVL(UPPER(TRIM(REGION)),     '~') || '|' ||
  NVL(UPPER(TRIM(SEGMENT)),    '~'),
  'SHA256'
))
```

`DOC_TYPE` y `DOC_NUMBER` **sí** entran en el hash (el paquete actualizado los incluye). Un cambio de documento genera una nueva versión SCD2; no es una limitación. El hash se devuelve como `RAWTOHEX(...)` de 64 caracteres para que quepa en `ROW_HASH VARCHAR2(64)`.

### 5.3 `DIM_PRODUCT` (SCD2)

| Columna | Tipo | Nulo | Clave/nota |
|---|---|---|---|
| `PRODUCT_KEY` | `NUMBER` identity | NO | PK surrogate |
| `PRODUCT_ID` | `NUMBER(12)` | NO | clave de negocio |
| `SKU` | `VARCHAR2(20 CHAR)` | NO | |
| `PRODUCT_NAME` | `VARCHAR2(120 CHAR)` | NO | |
| `CATEGORY` | `VARCHAR2(40 CHAR)` | NO | |
| `BRAND` | `VARCHAR2(60 CHAR)` | SÍ | |
| `UNIT_PRICE` | `NUMBER(12,2)` | NO | |
| `UNIT_COST` | `NUMBER(12,2)` | NO | |
| `IS_ACTIVE` | `CHAR(1)` | NO | `Y/N` |
| `VALID_FROM` | `TIMESTAMP` | NO | |
| `VALID_TO` | `TIMESTAMP` | NO | default `9999-12-31 23:59:59` |
| `IS_CURRENT` | `CHAR(1)` | NO | |
| `VERSION_NO` | `NUMBER(4)` | NO | |
| `ROW_HASH` | `VARCHAR2(64)` | NO | SHA256 |
| `LAST_LOADED_AT` | `TIMESTAMP` | NO | |

Constraints: PK `PRODUCT_KEY`; UK `(PRODUCT_ID, VERSION_NO)`; CHECK `IS_CURRENT`, fechas; índice único funcional `UX_DIM_PRODUCT_ONE_CURRENT`.

Hash exacto:

```sql
RAWTOHEX(STANDARD_HASH(
  NVL(UPPER(TRIM(SKU)),          '~') || '|' ||
  NVL(UPPER(TRIM(PRODUCT_NAME)), '~') || '|' ||
  NVL(UPPER(TRIM(CATEGORY)),     '~') || '|' ||
  NVL(UPPER(TRIM(BRAND)),        '~') || '|' ||
  TO_CHAR(UNIT_PRICE, 'FM9999999990.00') || '|' ||
  TO_CHAR(UNIT_COST,  'FM9999999990.00') || '|' ||
  IS_ACTIVE,
  'SHA256'
))
```

`SKU` **sí** entra en el hash (el paquete actualizado lo incluye). Un cambio de SKU genera una nueva versión SCD2.

### 5.4 `DIM_STORE` (SCD1)

| Columna | Tipo | Nulo | Clave/nota |
|---|---|---|---|
| `STORE_KEY` | `NUMBER` identity | NO | PK surrogate |
| `STORE_ID` | `NUMBER(10)` | NO | UK |
| `STORE_CODE` | `VARCHAR2(10 CHAR)` | NO | UK |
| `STORE_NAME` | `VARCHAR2(80 CHAR)` | NO | |
| `CITY` | `VARCHAR2(60 CHAR)` | NO | |
| `REGION` | `VARCHAR2(60 CHAR)` | NO | |
| `CHANNEL` | `VARCHAR2(20 CHAR)` | NO | |
| `LAST_LOADED_AT` | `TIMESTAMP` | NO | default |

Constraints: PK `STORE_KEY`; `UK_DIM_STORE_CODE (STORE_CODE)`; `UK_DIM_STORE_ID (STORE_ID)`. El paquete hace merge por `STORE_ID`, actualiza todos los atributos y `LAST_LOADED_AT`. No borra tiendas ausentes en el origen.

Miembro desconocido: `STORE_KEY=-1`, `STORE_ID=-1`, `STORE_CODE='UNKNOWN'`.

### 5.5 `FCT_SALES`

| Columna | Tipo | Nulo | Clave/nota |
|---|---|---|---|
| `SALE_KEY` | `NUMBER` identity | NO | PK surrogate |
| `DATE_KEY` | `NUMBER(8)` | NO | FK `DIM_DATE`; `YYYYMMDD` |
| `CUSTOMER_KEY` | `NUMBER` | NO | default `-1`; FK |
| `PRODUCT_KEY` | `NUMBER` | NO | FK |
| `STORE_KEY` | `NUMBER` | NO | FK |
| `SOURCE_SYSTEM` | `VARCHAR2(20 CHAR)` | NO | `ERP` o `LEGACY_POS` |
| `SOURCE_DOC_ID` | `VARCHAR2(100 CHAR)` | NO | `ORDER_LINE_ID` o `fecha|store|sku` |
| `QUANTITY` | `NUMBER(12,2)` | NO | |
| `GROSS_AMOUNT` | `NUMBER(14,2)` | NO | |
| `DISCOUNT_AMOUNT` | `NUMBER(14,2)` | NO | |
| `NET_AMOUNT` | `NUMBER(14,2)` | NO | |
| `COST_AMOUNT` | `NUMBER(14,2)` | NO | |
| `CURRENCY` | `CHAR(3)` | NO | |
| `RUN_ID` | `NUMBER` | NO | auditoría |
| `LOADED_AT` | `TIMESTAMP` | NO | default |

Constraints: PK `SALE_KEY`; UK `UK_FCT_SALES_DOC (SOURCE_SYSTEM, SOURCE_DOC_ID)`; FKs a `DIM_DATE`, `DIM_CUSTOMER`, `DIM_PRODUCT`, `DIM_STORE`. Índices por `DATE_KEY`, `(SOURCE_SYSTEM, DATE_KEY)`, `RUN_ID`.

Reglas de negocio del paquete:

- ERP: sólo pedidos `STATUS='PAID'`; una fila por línea de pedido; `SOURCE_DOC_ID = TO_CHAR(ORDER_LINE_ID)`.
- ERP `GROSS_AMOUNT = UNIT_PRICE * QUANTITY`; `NET_AMOUNT = LINE_NET`; `COST_AMOUNT = NVL(DIM_PRODUCT.UNIT_COST,0) * QUANTITY`.
- ERP point-in-time: cliente y producto se buscan con `ORDER_TS BETWEEN VALID_FROM AND VALID_TO`; tienda por `STORE_CODE`.
- POS: `SOURCE_DOC_ID = TO_CHAR(SALE_DATE,'YYYY-MM-DD') || '|' || STORE_CODE || '|' || SKU`; `CUSTOMER_KEY=-1`; producto corriente por `SKU` e `IS_CURRENT='Y'`; tienda por `STORE_CODE`.
- POS `COST_AMOUNT = NVL(DIM_PRODUCT.UNIT_COST,0) * QUANTITY`.
- `TXN_COUNT` del POS no se guarda en `FCT_SALES`; el esquema no tiene esa columna. No inventarla.
- El hecho se actualiza por merge sobre `(SOURCE_SYSTEM, SOURCE_DOC_ID)`; un reproceso no duplica.

---

## 6. Modelo File `NEXUS_POS_FILE`

### 6.1 Formato

Archivo `sales_pos_YYYY-MM-DD.csv` (o la copia preparada `pos_sales_YYYY-MM-DD.dat`):

```text
2026-12-11|ST024|MUE-0354|1|275810.00|0.00|275810.00|CLP|21
```

- 9 campos, separador `|`, sin cabecera, newline al final.
- Campos vacíos = NULL (aunque en POS los 9 son obligatorios).
- Codificación UTF-8.
- `SALE_DATE` `YYYY-MM-DD`.
- `CURRENCY` 3 letras mayúsculas.
- `QUANTITY`, `GROSS_AMOUNT`, `DISCOUNT_AMOUNT`, `NET_AMOUNT`, `TXN_COUNT` numéricos.

### 6.2 Datastore ODI

| Columna ODI | Tipo ODI | Nulo | Mapeo |
|---|---|---|---|
| `SALE_DATE_STR` | `VARCHAR2(10)` | NO | campo 1 |
| `STORE_CODE` | `VARCHAR2(10)` | NO | campo 2 |
| `SKU` | `VARCHAR2(20)` | NO | campo 3 |
| `QUANTITY_STR` | `VARCHAR2(20)` | NO | campo 4 |
| `GROSS_AMOUNT_STR` | `VARCHAR2(30)` | NO | campo 5 |
| `DISCOUNT_AMOUNT_STR` | `VARCHAR2(30)` | NO | campo 6 |
| `NET_AMOUNT_STR` | `VARCHAR2(30)` | NO | campo 7 |
| `CURRENCY` | `VARCHAR2(3)` | NO | campo 8 |
| `TXN_COUNT_STR` | `VARCHAR2(20)` | NO | campo 9 |

Leer todo como texto y convertir en el mapping con `TO_DATE`/`TO_NUMBER` permite controlar errores y rechazos; si se deja que ODI infiera tipos, un valor inválido puede abortar la sesión sin una fila de rechazo clara.

### 6.3 Estrategia de archivos

- **FULL:** archivos con fecha `<= ayer` (misma regla que `scripts/steps.sh`: `cutoff=$(date -d 'yesterday' +%F)`).
- **INCREMENTAL:** archivo `sales_pos_#RUN_DATE.csv`.
- Si no existe archivo en incremental y `RUN_DATE` no fue explícito, el pipeline Bash marca el paso como `SKIP`; ODI debe usar `POS_AVAILABLE=N` y un Case step, no un error.
- Si `RUN_DATE` fue explícito y no hay archivo, es error.
- Registrar `SHA256`, tamaño y filas en `NEXUS_CTL.FILE_REGISTRY`; archivar el archivo y escribir `manifest.txt`.

---

## 7. Reverse engineering

### 7.1 MySQL

1. Designer > Models > New Model.
2. Name `NEXUS_CRM`, technology `MySQL`, logical schema `NEXUS_CRM_LS`.
3. Reverse Engineer > Standard > seleccionar `customers`.
4. Verificar que `customer_id` sea PK y `doc_number` UK; si ODI no marca el UK, definirlo como alternate key.
5. Revisar que `DATETIME` se mapee a `DATE`/`TIMESTAMP`; en ODI suele aparecer como `DATE`. El mapping hará la conversión explícita.
6. Probar `SELECT COUNT(*)` desde el datastore (View Data) para confirmar 2.500 filas.

### 7.2 PostgreSQL

1. Modelo `NEXUS_ERP`, tecnología PostgreSQL, logical schema `NEXUS_ERP_LS`.
2. JDBC URL con `currentSchema=erp` o seleccionar el esquema `erp` en el reverse.
3. Reverse Engineer > Standard > seleccionar las cuatro tablas.
4. Verificar PKs y FKs; ODI puede reverse-engineer las FKs. No confiar en que las FKs se usen para el orden de carga: el load plan las controla explícitamente.
5. Revisar `boolean` (`is_active`), `numeric`, `char(3)` y `timestamp(0)`.
6. Probar conteos: 40/800/4.000/12.058.

### 7.3 Oracle staging/DW

1. Modelos `NEXUS_STG` y `NEXUS_DW`, tecnología Oracle, logical schemas correspondientes.
2. Reverse Engineer > Standard > seleccionar tablas. Incluir `STG_REJECT` si se usa para rechazos.
3. Las tablas de staging no tienen PK: ODI las mostrará sin clave. Crear claves lógicas (alternate keys) en el datastore:
   - `S_CUSTOMER (BATCH_RUN_ID, CUSTOMER_ID)`
   - `S_PRODUCT (BATCH_RUN_ID, PRODUCT_ID)`
   - `S_STORE (BATCH_RUN_ID, STORE_ID)`
   - `S_ORDER (BATCH_RUN_ID, ORDER_ID)`
   - `S_ORDER_LINE (BATCH_RUN_ID, ORDER_LINE_ID)`
   - `S_POS_SALES (BATCH_RUN_ID, SALE_DATE, STORE_CODE, SKU)`
4. En DW, verificar PKs, UKs, identity y el índice único funcional. ODI puede no reverse-engineer el índice funcional; no hace falta para el mapping, pero sí para entender la restricción de una sola versión corriente.
5. Confirmar que `DIM_DATE` tiene más de 3.000 filas y el miembro `-1`.

### 7.4 File

1. Crear modelo `NEXUS_POS_FILE`, tecnología `File`, logical schema `NEXUS_FILE_LS`.
2. Crear datastore `POS_SALES_FILE` manualmente si el reverse de archivos delimitados no está disponible en la versión.
3. Definir las 9 columnas como texto, en el orden del archivo.
4. En las opciones del datastore/archivo:
   - File name: `sales_pos_#RUN_DATE.csv` o `pos_sales_#RUN_DATE.dat` (verificar que la versión permita variables en el nombre; si no, usar un nombre fijo preparado por un paso previo).
   - Delimiter: `|`.
   - Header: 0.
   - Encoding: UTF-8.
   - Record delimiter: newline.
5. Probar la lectura con un archivo real y `COUNT(*)`; si el agente no ve el archivo, revisar la ruta.

---

## 8. Estrategia incremental y watermarks

### 8.1 Watermarks existentes

`NEXUS_CTL.WATERMARK` tiene PK `(SOURCE_SYSTEM, ENTITY)` y columnas `WATERMARK_VALUE`, `LAST_RUN_ID`, `UPDATED_AT`. El pipeline Bash usa:

| `SOURCE_SYSTEM` | `ENTITY` | Valor |
|---|---|---|
| `MYSQL` | `CRM.CUSTOMERS` | `MAX(SRC_UPDATED_AT)` con formato `YYYY-MM-DD HH24:MI:SS` |
| `POSTGRES` | `ERP.PRODUCTS` | idem |
| `POSTGRES` | `ERP.STORES` | idem |
| `POSTGRES` | `ERP.ORDERS` | idem |
| `POSTGRES` | `ERP.ORDER_LINES` | idem |
| `LEGACY_POS` | `POS.SALES` | `MAX(SALE_DATE)` con formato `YYYY-MM-DD` |

### 8.2 Lectura en ODI

Dos opciones:

1. **Variable de load plan con Refresh SQL** (recomendada):
   ```sql
   SELECT WATERMARK_VALUE
     FROM NEXUS_CTL.WATERMARK
    WHERE SOURCE_SYSTEM = 'MYSQL'
      AND ENTITY = 'CRM.CUSTOMERS'
   ```
   La variable `WM_CRM_CUSTOMERS` se refresca antes del mapping. Repetir para cada entidad. Ver [`../load-plans/README.md`](../load-plans/README.md).
2. **Subquery en el mapping**: no recomendable si la fuente es MySQL/PostgreSQL, porque obligaría a un join cross-server o a una lectura previa. Mejor variable.

### 8.3 Actualización

Al final del run, un procedimiento ODI calcula:

```sql
SELECT TO_CHAR(MAX(SRC_UPDATED_AT), 'YYYY-MM-DD HH24:MI:SS')
  FROM NEXUS_STG.S_CUSTOMER
 WHERE BATCH_RUN_ID = #RUN_ID;
```

y llama:

```sql
NEXUS_CTL.PKG_ETL_AUDIT.SET_WATERMARK(
  'MYSQL', 'CRM.CUSTOMERS', '<valor>', #RUN_ID);
```

Sólo actualizar si el paso cargó filas (`ROWS_* > 0`), igual que `steps.sh`. Para POS, `MAX(SALE_DATE)` con `YYYY-MM-DD`. Además, **nunca retroceder** el watermark: comparar con `GET_WATERMARK` y actualizar sólo si el valor nuevo es mayor que el actual; si es igual o menor, conservar el anterior. Esto evita que una reextracción de cabeceras con timestamps viejos haga que el próximo run vuelva a escanear las mismas filas.

No avanzar el watermark si el run falló o si la verificación de reconciliación falló. El orden del load plan lo garantiza: watermarks después de `VERIFY_RECONCILIATION`.

### 8.4 Journalizing/CDC

La alternativa a `updated_at` es journalizing de ODI. Consideraciones:

- Requiere JKM compatible con la tecnología y privilegios para crear tablas de journal/triggers en el esquema fuente. En MySQL/PostgreSQL esto no siempre está disponible o no es deseable en un origen de sólo lectura.
- Los seeds no tienen infraestructura de CDC.
- Para este proyecto, el watermark por `updated_at` es suficiente y es el mismo mecanismo del pipeline Bash. Si se implementa journalizing, documentar el JKM exacto, las tablas `J$` y el proceso de purga; no asumir que el nombre del JKM es el mismo en 12c y 21c.
- No mezclar journalizing y watermark para la misma entidad en el mismo run.

---

## 9. Conteos de aceptación (seed actual)

| Entidad | Filas esperadas en full |
|---|---:|
| `crm.customers` → `S_CUSTOMER` | 250 |
| `erp.stores` → `S_STORE` | 40 |
| `erp.products` → `S_PRODUCT` | 800 |
| `erp.orders` → `S_ORDER` | 4.000 |
| `erp.order_lines` → `S_ORDER_LINE` | 12.058 |
| POS (15 archivos del seed) | 33.641 |
| `DIM_CUSTOMER` corriente tras full | 250 + 1 unknown (`-1`) |
| `DIM_PRODUCT` corriente tras full | 800 + 1 unknown (`-1`) |
| `DIM_STORE` tras full | 40 + 1 unknown (`-1`) |
| `FCT_SALES` ERP full | una fila por línea de pedido `PAID` (no necesariamente 12.058; depende de estados) |
| `FCT_SALES` POS full | filas de POS válidas; las reglas DQ pueden quarantinear algunas |

El full de POS carga los archivos con fecha `<= ayer`, no necesariamente los 15. El conteo exacto depende de la fecha de ejecución; registrar el corte usado.

---

## 10. Errores de modelado típicos

| Error | Efecto | Corrección |
|---|---|---|
| No definir clave lógica en `S_*` | IKM Merge no sabe qué actualizar; duplicados | Definir `BATCH_RUN_ID + clave de negocio` |
| Mapear `order_lines.created_at` | La columna no existe | Usar sólo `updated_at` |
| Guardar `store_id` en `S_ORDER` | El staging espera `STORE_CODE` | Join `erp.stores` por `store_id` |
| Usar `o.gross_amount` para el hecho ERP | El paquete usa `unit_price * quantity` | Replicar la fórmula del paquete |
| Convertir `is_active` a `TRUE/FALSE` | `CHAR(1)` espera `Y/N` | `CASE WHEN ... THEN 'Y' ELSE 'N' END` |
| Leer POS con tipos inferidos | Un valor inválido aborta sin rechazo | Leer todo como texto y convertir con validación |
| Asumir PK en staging | ODI genera MERGE sin clave | Crear alternate keys |
| Usar `>` en el watermark | Se pierden filas del mismo segundo | Usar `>=` y merge idempotente |
| Apuntar File a `/nexus/landing` | El agente no ve la ruta del contenedor | Montar/copiar a la ruta del agente |
