# Mapeo de integración: Bash ↔ DataStage ↔ ODI

Esta tabla es el contrato común. Cualquiera de las tres rutas debe producir las mismas filas en `NEXUS_STG`/`NEXUS_DW` para los mismos archivos y corridas.

## Extracción y staging

| Entidad | Fuente | Destino staging | Bash | DataStage | ODI |
|---|---|---|---|---|---|
| Cliente | MySQL `crm.customers` | `NEXUS_STG.S_CUSTOMER` | `step_extract_crm` → `crm_customer.dat` → `LOAD_CUSTOMER` | `JOB_LD_CUSTOMER_CRM` | `MAP_CUSTOMER_CRM` |
| Producto | PostgreSQL `erp.products` | `NEXUS_STG.S_PRODUCT` | `step_extract_erp` → `erp_product.dat` → `LOAD_PRODUCT` | `JOB_LD_ORDER_ERP` (flujo producto) | `MAP_PRODUCT_ERP` |
| Tienda | PostgreSQL `erp.stores` | `NEXUS_STG.S_STORE` | `step_extract_erp` → `erp_store.dat` → `LOAD_STORE` | `JOB_LD_ORDER_ERP` (flujo tienda) | `MAP_STORE_ERP` |
| Pedido | PostgreSQL `erp.orders` + `stores` | `NEXUS_STG.S_ORDER` | `step_extract_erp` → `erp_order.dat` → `LOAD_ORDER` | `JOB_LD_ORDER_ERP` (flujo pedido) | `MAP_ORDER_ERP` |
| Línea | PostgreSQL `erp.order_lines` | `NEXUS_STG.S_ORDER_LINE` | `step_extract_erp` → `erp_order_line.dat` → `LOAD_ORDER_LINE` | `JOB_LD_ORDER_ERP` (flujo línea) | `MAP_ORDER_LINE_ERP` |
| POS | CSV legacy | `NEXUS_STG.S_POS_SALES` | `step_ingest_pos` → `pos_sales.dat` → `LOAD_POS` | `JOB_LD_SALES_LEGACY` | `MAP_POS_SALES` |

### Contrato de columnas

**S_CUSTOMER** (`crm_customer.dat`):

```text
customer_id|doc_type|doc_number|first_name|last_name|email|phone|city|region|segment|created_at|updated_at
```

Transformaciones: `NULL` → campo vacío; timestamps `YYYY-MM-DD HH24:MI:SS`; el paquete convierte vacíos a `NULL` con `NULLIF` cuando corresponde. `BATCH_RUN_ID` no viene en el archivo: lo inyecta el paquete/parámetro.

**S_PRODUCT** (`erp_product.dat`):

```text
product_id|sku|product_name|category|brand|unit_price|unit_cost|is_active|created_at|updated_at
```

`is_active` se exporta como `Y`/`N` (PostgreSQL `CASE WHEN is_active THEN 'Y' ELSE 'N' END`).

**S_STORE** (`erp_store.dat`):

```text
store_id|store_code|store_name|city|region|channel|created_at|updated_at
```

**S_ORDER** (`erp_order.dat`):

```text
order_id|customer_id|store_code|order_ts|status|currency|gross_amount|discount_amount|net_amount|created_at|updated_at
```

`store_code` requiere `JOIN erp.stores`; `order_ts` se formatea sin zona horaria (los contenedores comparten `TZ`).

**S_ORDER_LINE** (`erp_order_line.dat`):

```text
order_line_id|order_id|product_id|quantity|unit_price|discount_amount|line_net|updated_at
```

**S_POS_SALES** (`pos_sales.dat`): exactamente los 9 campos del CSV, en el mismo orden. `SOURCE_FILE` lo agrega el paquete/`LOAD_POS` a partir del nombre del archivo o de la corrida.

### Filtros incrementales

| Entidad | Fuente | Filtro |
|---|---|---|
| Cliente | MySQL | `updated_at >= STR_TO_DATE(watermark, '%Y-%m-%d %H:%i:%s')` |
| Producto | PostgreSQL | `updated_at >= watermark::timestamp` |
| Tienda | PostgreSQL | `updated_at >= watermark::timestamp` |
| Pedido | PostgreSQL | `updated_at >= watermark::timestamp` |
| Línea | PostgreSQL | `updated_at >= watermark::timestamp` |
| POS | Archivo | fecha exacta de la corrida; full usa archivos ≤ ayer |

Los watermarks se leen de `NEXUS_CTL.VW_WATERMARKS` con claves:

- `MYSQL` / `CRM.CUSTOMERS`
- `POSTGRES` / `ERP.PRODUCTS`, `ERP.STORES`, `ERP.ORDERS`, `ERP.ORDER_LINES`
- `LEGACY_POS` / `POS.SALES`

## Modelado dimensional

| Destino | Lógica | Bash | DataStage | ODI |
|---|---|---|---|---|
| `DIM_CUSTOMER` | SCD2 por `CUSTOMER_ID`, hash de atributos, expirar versión y crear nueva | `PKG_DWH_LOAD.LOAD_DIM_CUSTOMER` | `JOB_DW_DIM_CUSTOMER_SCD2` (Transformer + Oracle Connector MERGE o Stored Procedure) | `MAP_DIM_CUSTOMER_SCD2` (IKM Slowly Changing Dimension / Oracle Merge) |
| `DIM_PRODUCT` | SCD2 por `PRODUCT_ID`, incluye precio/costo | `LOAD_DIM_PRODUCT` | `JOB_DW_DIM_PRODUCT_SCD2` | `MAP_DIM_PRODUCT_SCD2` |
| `DIM_STORE` | SCD1 por `STORE_ID`/`STORE_CODE` con MERGE | `LOAD_DIM_STORE` | `JOB_DW_DIM_STORE_SCD1` | `MAP_DIM_STORE_SCD1` |
| `FCT_SALES` ERP | Líneas de pedidos `PAID`; claves point-in-time; `SOURCE_DOC_ID = ORDER_LINE_ID` | `LOAD_FACT_SALES` | `JOB_DW_FACT_SALES` | `MAP_FACT_SALES` |
| `FCT_SALES` POS | Agregado día/tienda/SKU; claves actuales; `SOURCE_DOC_ID = fecha\|tienda\|sku` | `LOAD_FACT_SALES` | `JOB_DW_FACT_SALES` | `MAP_FACT_SALES` |

### Reglas que no se pueden perder en ninguna herramienta

1. **Miembros desconocidos:** `-1` para cliente/producto/tienda/fecha. Un lookup fallido no debe descartar la fila del hecho; debe usar `-1` cuando la regla lo permita (cliente POS, cliente huérfano ERP).
2. **SCD2:** una sola versión `IS_CURRENT='Y'`; `VALID_FROM <= VALID_TO`; `VERSION_NO` secuencial; no crear versión si el hash no cambió.
3. **Point-in-time ERP:** `ORDER_TS BETWEEN VALID_FROM AND VALID_TO` para cliente y producto. No usar la versión actual para pedidos históricos.
4. **POS:** no hay cliente; `CUSTOMER_KEY = -1`. El producto/tienda se resuelven por la versión actual.
5. **Idempotencia:** `MERGE` por `(SOURCE_SYSTEM, SOURCE_DOC_ID)`; actualizar `RUN_ID` en filas existentes.
6. **Solo `PAID`:** pedidos `PENDING`/`CANCELLED` no generan hechos.
7. **Auditoría:** cada paso debe registrar inicio/fin, filas y error. En DataStage/ODI, además de sus logs, se debe llamar a `PKG_ETL_AUDIT` o registrar una fila equivalente para que el dashboard vea la corrida.

## Secuencia de la corrida

| Orden | Bash step | DataStage | ODI |
|---|---|---|---|
| 1 | `PREFLIGHT` | Job sequence pre-check | Load plan precondition |
| 2 | `PRUNE_STAGING` | Before-job routine / SQL | `PKG_STG_ADMIN` step |
| 3 | `EXTRACT_CRM` | `JOB_LD_CUSTOMER_CRM` | `MAP_CUSTOMER_CRM` |
| 4 | `EXTRACT_ERP` | `JOB_LD_ORDER_ERP` | `MAP_PRODUCT_ERP` … `MAP_ORDER_LINE_ERP` |
| 5 | `INGEST_POS` | `JOB_LD_SALES_LEGACY` | `MAP_POS_SALES` |
| 6 | `REGISTER_FILES` | Routine/audit | `PKG_ETL_AUDIT.REGISTER_FILE` |
| 7–12 | `LOAD_STG_*` | Oracle Connector writes or package calls | Staging mappings |
| 13 | `DQ_CHECKS` | `PKG_DQ.RUN_ALL` | `PKG_DQ.RUN_ALL` |
| 14–16 | `LOAD_DIM_*` | SCD jobs | SCD mappings |
| 17 | `LOAD_FACT_SALES` | Fact job | Fact mapping |
| 18 | `VERIFY_RECONCILIATION` | Verify SQL / job | Verify SQL / package |
| 19 | `UPDATE_WATERMARKS` | SQL | SQL |
| 20 | `ARCHIVE_FILES` | Shell/routine | Shell/routine |

## Equivalencias de parámetros

| Parámetro | Bash | DataStage | ODI |
|---|---|---|---|
| Identificador de corrida | `RUN_ID` (`ETL_RUN.RUN_ID`) | `RUN_ID` | `RUN_ID` |
| Modo | `--mode full\|incremental` | `RUN_MODE` | `RUN_MODE` |
| Fecha POS | `--date` / `POS_DATE` | `RUN_DATE` | `RUN_DATE` |
| Pipeline | `NEXUS_DAILY` | `NEXUS_DAILY` | `LOAD_NEXUS_DAILY` |
| Usuario/disparador | `--triggered-by` | `TRIGGERED_BY` | `TRIGGERED_BY` |
| Commit | `git rev-parse` | `GIT_COMMIT` | `GIT_COMMIT` |

## Cómo defender el diseño en una entrevista

- **No digas que ejecutaste DataStage/ODI si no lo hiciste.** Di: "la ruta local la ejecuté en Oracle; la implementación DataStage/ODI está diseñada con jobs/mappings reproducibles y requiere el entorno licenciado. Aquí está la evidencia de la parte que sí corrí y el plan exacto para la otra."
- Explica por qué el modelado vive en PL/SQL: una sola fuente de verdad, set-based y reutilizable por Bash, DataStage y ODI. Si la empresa quiere todo en la herramienta, los mappings muestran cómo hacerlo.
- Explica el trade-off SCD2 en DataStage: Transformer + MERGE es transparente pero más trabajo; un Stored Procedure stage reutiliza el paquete y reduce riesgo. En ODI, el IKM SCD2 hace lo mismo con menos código, pero exige entender el repositorio y los KMs.
- Lleva siempre: `RUN_ID`, log del pipeline, resultado de `90_verify_run.sql`, consulta de conteos por fuente, manifest con sha256 y capturas del dashboard. Eso demuestra operación real, no solo diseño.
