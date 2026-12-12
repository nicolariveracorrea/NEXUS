# Modelo de datos

El modelo separa **operacional** (MySQL/PostgreSQL/CSV), **staging** (Oracle `NEXUS_STG`) y **analítico** (Oracle `NEXUS_DW`). La auditoría vive en `NEXUS_CTL`.

## Diagrama lógico

```mermaid
erDiagram
  CUSTOMERS ||--o{ ORDERS : "customer_id (dominio CRM)"
  STORES ||--o{ ORDERS : store_id
  ORDERS ||--|{ ORDER_LINES : order_id
  PRODUCTS ||--o{ ORDER_LINES : product_id

  DIM_CUSTOMER ||--o{ FCT_SALES : customer_key
  DIM_PRODUCT ||--o{ FCT_SALES : product_key
  DIM_STORE ||--o{ FCT_SALES : store_key
  DIM_DATE ||--o{ FCT_SALES : date_key

  ETL_RUN ||--o{ ETL_STEP : run_id
  ETL_RUN ||--o{ DQ_RESULT : run_id
  ETL_RUN ||--o{ ETL_ERROR : run_id
  ETL_RUN ||--o{ FILE_REGISTRY : run_id

  CUSTOMERS {
    bigint customer_id PK
    varchar doc_type
    varchar doc_number UK
    varchar first_name
    varchar last_name
    varchar email
    varchar phone
    varchar city
    varchar region
    varchar segment
    datetime created_at
    datetime updated_at
  }
  STORES {
    int store_id PK
    varchar store_code UK
    varchar store_name
    varchar city
    varchar region
    varchar channel
    timestamp created_at
    timestamp updated_at
  }
  PRODUCTS {
    int product_id PK
    varchar sku UK
    varchar product_name
    varchar category
    varchar brand
    numeric unit_price
    numeric unit_cost
    boolean is_active
    timestamp created_at
    timestamp updated_at
  }
  ORDERS {
    bigint order_id PK
    int store_id FK
    bigint customer_id
    timestamp order_ts
    varchar status
    char currency
    numeric gross_amount
    numeric discount_amount
    numeric net_amount
    timestamp created_at
    timestamp updated_at
  }
  ORDER_LINES {
    bigint order_line_id PK
    bigint order_id FK
    int product_id FK
    int quantity
    numeric unit_price
    numeric discount_amount
    numeric line_net
    timestamp updated_at
  }
  FCT_SALES {
    number sale_key PK
    number date_key FK
    number customer_key FK
    number product_key FK
    number store_key FK
    varchar source_system
    varchar source_doc_id UK
    number quantity
    number gross_amount
    number discount_amount
    number net_amount
    number cost_amount
    char currency
    number run_id
    timestamp loaded_at
  }
```

## Sistemas fuente

### MySQL `crm.customers`

| Columna | Tipo | Regla |
|---|---|---|
| `customer_id` | BIGINT PK | Identificador estable |
| `doc_type` | VARCHAR(10) | `RUT` en los datos generados |
| `doc_number` | VARCHAR(20) UNIQUE | Documento normalizado; regla DQ de duplicados |
| `first_name`, `last_name` | VARCHAR(60) | No nulos |
| `email` | VARCHAR(120) NULL | Se valida formato; los inválidos generan WARN |
| `phone` | VARCHAR(30) NULL | Opcional |
| `city`, `region` | VARCHAR(60) | No nulos |
| `segment` | VARCHAR(20) DEFAULT `RETAIL` | Puede venir vacío; se convierte en NULL y genera WARN |
| `created_at`, `updated_at` | DATETIME | `updated_at` es la marca incremental |

### PostgreSQL `erp`

- `stores`: 40 tiendas, `store_code` único (`ST001`…`ST040`), canal `RETAIL`/`OUTLET`/`EXPRESS`.
- `products`: 800 productos, `sku` único, precio/costo `NUMERIC(12,2)`, `is_active` booleano.
- `orders`: 4.000 pedidos en 60 días; estado `PAID`/`PENDING`/`CANCELLED`; montos de cabecera iguales a la suma de líneas.
- `order_lines`: 12.058 líneas; `quantity > 0`, `line_net >= 0`.
- `customer_id` en `orders` **no tiene FK** porque el cliente pertenece a otro dominio (CRM). La integridad se valida en DQ y se resuelve con `DIM_CUSTOMER`.
- Invariante de extracción: `orders.updated_at >= MAX(order_lines.updated_at)` del pedido, para que una modificación de línea siempre arrastre la cabecera en modo incremental.

### Legacy POS

Archivo diario `data/pos/sales_pos_YYYY-MM-DD.csv`, sin cabecera, 9 campos separados por `|`:

```text
sale_date|store_code|sku|quantity|gross_amount|discount_amount|net_amount|currency|txn_count
2026-12-11|ST001|ELE-0001|2|59980|0|59980|CLP|1
```

El ingest valida: 9 campos, fecha igual al nombre del archivo, cantidades/montos numéricos, moneda de 3 letras mayúsculas, `txn_count` entero y `net = gross - discount`. Un archivo inválido detiene la corrida antes de Oracle.

## Staging Oracle (`NEXUS_STG`)

Todas las tablas `S_*` llevan `BATCH_RUN_ID NOT NULL` y `LOADED_AT`. Se cargan desde external tables `EXT_*` con `ORACLE_LOADER`, campos `VARCHAR2` y casts explícitos en `PKG_STG_LOAD`. Esto desacopla el formato de archivo del tipo final y permite rechazar/aislar datos.

| Tabla | Grano | Columnas clave |
|---|---|---|
| `S_CUSTOMER` | Cliente | `CUSTOMER_ID`, documento, nombre, email, ciudad, segmento, `SRC_CREATED_AT`, `SRC_UPDATED_AT` |
| `S_PRODUCT` | Producto | `PRODUCT_ID`, `SKU`, nombre, categoría, marca, precio, costo, `IS_ACTIVE` (`Y`/`N`) |
| `S_STORE` | Tienda | `STORE_ID`, `STORE_CODE`, nombre, ciudad, región, canal |
| `S_ORDER` | Cabecera de pedido | `ORDER_ID`, cliente, `STORE_CODE`, `ORDER_TS`, estado, moneda, montos |
| `S_ORDER_LINE` | Línea de pedido | `ORDER_LINE_ID`, `ORDER_ID`, producto, cantidad, precio, descuento, neto |
| `S_POS_SALES` | Venta agregada POS por día/tienda/SKU | fecha, tienda, SKU, cantidad, montos, `TXN_COUNT`, `SOURCE_FILE` |
| `STG_REJECT` | Registro rechazado | entidad, regla, severidad, clave de origen, payload |

`STG_REJECT` conserva los registros POS que las reglas WARN sacan de staging. Los críticos no se cargan al DW y abortan la corrida.

## Data Warehouse (`NEXUS_DW`)

### Dimensiones

| Dimensión | Tipo | Clave de negocio | Clave técnica | Notas |
|---|---|---|---|---|
| `DIM_DATE` | Estática | `DATE_KEY` (`YYYYMMDD`) | `DATE_KEY` | 2015-01-01 a 2035-12-31; miembro `-1` = 1900-01-01; lunes = 1 |
| `DIM_CUSTOMER` | SCD2 | `CUSTOMER_ID` | `CUSTOMER_KEY` identity | `ROW_HASH` SHA-256; una sola versión `IS_CURRENT='Y'` por cliente (índice único funcional) |
| `DIM_PRODUCT` | SCD2 | `PRODUCT_ID` / `SKU` | `PRODUCT_KEY` identity | Igual que cliente; incluye precio/costo para análisis histórico |
| `DIM_STORE` | SCD1 | `STORE_ID` / `STORE_CODE` | `STORE_KEY` identity | MERGE; los cambios sobrescriben atributos |

SCD2:

- `VALID_FROM` = `SRC_CREATED_AT` en la primera versión y `SRC_UPDATED_AT` en versiones nuevas.
- `VALID_TO` = `9999-12-31 23:59:59` mientras `IS_CURRENT='Y'`; al expirar, `GREATEST(SRC_UPDATED_AT - 1 segundo, VALID_FROM)`.
- `VERSION_NO` incrementa por cliente/producto.
- Solo se crea una versión si cambió `ROW_HASH` (atributos relevantes); un cambio de timestamp sin cambio de atributos no genera ruido.
- Restricciones `VALID_FROM <= VALID_TO` y `IS_CURRENT IN ('Y','N')`.

Miembros desconocidos insertados explícitamente:

- `DIM_CUSTOMER` key `-1`, `CUSTOMER_ID = -1`, nombre `UNKNOWN`.
- `DIM_PRODUCT` key `-1`, `PRODUCT_ID = -1`, `SKU = 'UNKNOWN'`.
- `DIM_STORE` key `-1`, `STORE_CODE = 'UNKNOWN'`.
- `DIM_DATE` key `-1`, fecha 1900-01-01.

### Hechos

`FCT_SALES` tiene grano **línea de pedido ERP** o **venta agregada POS día/tienda/SKU**:

| Columna | ERP | POS |
|---|---|---|
| `DATE_KEY` | fecha de `ORDER_TS` | `SALE_DATE` |
| `CUSTOMER_KEY` | versión vigente en `ORDER_TS` | `-1` (el archivo no identifica cliente) |
| `PRODUCT_KEY` | versión vigente en `ORDER_TS` | dimensión actual por SKU |
| `STORE_KEY` | por `STORE_CODE` | por `STORE_CODE` |
| `SOURCE_SYSTEM` | `ERP` | `LEGACY_POS` |
| `SOURCE_DOC_ID` | `ORDER_LINE_ID` | `YYYY-MM-DD\|STORE_CODE\|SKU` |
| `QUANTITY` | cantidad de línea | cantidad agregada |
| `COST_AMOUNT` | `UNIT_COST` histórico × cantidad | costo actual × cantidad |
| `RUN_ID` | corrida que insertó/actualizó | corrida que insertó/actualizó |

Clave única `(SOURCE_SYSTEM, SOURCE_DOC_ID)`. El MERGE actualiza filas existentes y asigna el `RUN_ID` de la corrida actual, lo que hace que la reconciliación por corrida sea reproducible incluso en recargas full.

Vistas:

- `VW_SALES_DAILY`: fecha, sistema, líneas, unidades, bruto, descuento, neto y margen bruto.
- `VW_SALES_BY_CATEGORY`: año, mes, categoría, líneas, unidades y neto.

## Control (`NEXUS_CTL`)

| Tabla | Propósito |
|---|---|
| `ETL_RUN` | Una fila por corrida: UUID, pipeline, modo, estado, tiempos, duración, host, PID, commit Git, filas, error |
| `ETL_STEP` | Pasos de la corrida: orden, nombre, estado, tiempos, filas, mensaje |
| `ETL_ERROR` | Errores con severidad, código y detalle |
| `DQ_RESULT` | Resultado por regla: severidad, estado, registros chequeados/fallidos, muestra de claves |
| `FILE_REGISTRY` | Archivos de landing/POS: fuente, nombre, dirección, sha256, tamaño, filas, estado |
| `WATERMARK` | Último valor procesado por sistema/entidad |

Vistas de lectura: `VW_RUNS`, `VW_RUN_STEPS`, `VW_DQ_RESULTS`, `VW_WATERMARKS`, `VW_FILE_REGISTRY`, `VW_LAST_RUN`.

## Reglas de calidad

| Código | Entidad | Severidad | Efecto |
|---|---|---|---|
| `CRM_CUSTOMER_DUPLICATE_DOC` | CRM | CRITICAL | Aborta |
| `CRM_CUSTOMER_INVALID_EMAIL` | CRM | WARN | Reporta |
| `CRM_CUSTOMER_MISSING_SEGMENT` | CRM | WARN | Reporta; el DW usa `UNKNOWN` |
| `ERP_PRODUCT_NEGATIVE_PRICE` | ERP | CRITICAL | Aborta |
| `ERP_ORDER_LINE_ORPHAN_PRODUCT` | ERP | CRITICAL | Aborta |
| `ERP_ORDER_LINE_ORPHAN_ORDER` | ERP | CRITICAL | Aborta |
| `ERP_ORDER_ORPHAN_CUSTOMER` | ERP | WARN | Reporta; se usa miembro `-1` |
| `POS_DUPLICATE_BUSINESS_KEY` | POS | CRITICAL | Aborta |
| `POS_UNKNOWN_SKU` | POS | WARN | Cuarentena |
| `POS_UNKNOWN_STORE` | POS | WARN | Cuarentena |
| `POS_NONPOSITIVE_QUANTITY` | POS | WARN | Cuarentena |
| `POS_NEGATIVE_AMOUNT` | POS | WARN | Cuarentena |
| `POS_AMOUNT_MISMATCH` | POS | WARN | Cuarentena |
| `POS_FUTURE_SALE_DATE` | POS | WARN | Cuarentena |

`PKG_DQ.RUN_ALL` devuelve el número de reglas CRITICAL fallidas. El orquestador termina con código 2 si es mayor que cero.

## Volúmenes de los datos semilla

- 40 tiendas, 800 productos, 2.500 clientes.
- 4.000 pedidos y 12.058 líneas en 60 días; aproximadamente 92% pagados.
- 15 archivos POS diarios con 33.641 filas agregadas.
- 25 clientes y 12 productos modificados en el batch incremental de demostración; 1 tienda nueva, 3 productos nuevos y 2 pedidos nuevos.

Los seeds son deterministas (`--seed 42`) y se pueden regenerar con `python3 data/generator/generate.py`.
