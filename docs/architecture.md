# Arquitectura NEXUS

NEXUS es una plataforma de integración de datos por lotes con dos rutas de ejecución sobre el mismo modelo de datos:

1. **Ruta local reproducible (implementada y revisable en este repositorio):** Bash orquesta extracciones, Oracle 23ai Free carga staging con external tables, PL/SQL aplica calidad y modelado dimensional, y un dashboard Node.js lee el resultado.
2. **Ruta enterprise (diseñada para entornos licenciados):** DataStage y ODI implementan la misma lógica con sus conectores, mappings y jobs. Los artefactos están en `datastage/` y `odi/`; requieren un servidor licenciado y **no se ejecutaron en este sandbox**.

La ruta local no es una simulación: usa Oracle Database real, SQL y PL/SQL reales, archivos reales y un orquestador Bash real. DataStage y ODI no pueden ejecutarse sin sus productos, servidores y licencias.

## Vista de componentes

```mermaid
flowchart LR
  subgraph Sources["Sistemas fuente"]
    CRM[("MySQL 8.4<br/>crm.customers")]
    ERP[("PostgreSQL 16<br/>erp.stores/products/orders/order_lines")]
    POS["Archivos legacy<br/>data/pos/sales_pos_YYYY-MM-DD.csv"]
  end

  subgraph Extract["Extracción"]
    BASH["Bash<br/>scripts/orchestrate.sh"]
    DS["DataStage<br/>JSQ_NEXUS_DAILY"]
    ODI["ODI<br/>LOAD_NEXUS_DAILY"]
  end

  subgraph Landing["Landing"]
    FILES["data/landing/*.dat<br/>pipe-delimited, sin header"]
  end

  subgraph Oracle["Oracle 23ai Free - FREEPDB1"]
    EXT["External tables<br/>NEXUS_STG.EXT_*"]
    STG["Staging<br/>NEXUS_STG.S_*"]
    DQ["Calidad<br/>NEXUS_STG.PKG_DQ"]
    DW["Data Warehouse<br/>NEXUS_DW.DIM_* / FCT_SALES"]
    CTL["Auditoría y control<br/>NEXUS_CTL.*"]
  end

  subgraph Ops["Operación"]
    DASH["Dashboard Node.js<br/>NEXUS_RO, solo lectura"]
    ARCH["Archivo y manifiestos<br/>data/archive/RUN_ID"]
  end

  CRM --> BASH
  ERP --> BASH
  POS --> BASH
  BASH --> FILES
  FILES --> EXT
  EXT --> STG
  STG --> DQ
  DQ --> DW
  DQ --> CTL
  DW --> CTL
  CTL --> DASH
  DW --> DASH
  BASH --> ARCH

  CRM -. ruta enterprise .-> DS
  ERP -. ruta enterprise .-> DS
  POS -. ruta enterprise .-> DS
  CRM -. ruta enterprise .-> ODI
  ERP -. ruta enterprise .-> ODI
  POS -. ruta enterprise .-> ODI
  DS -. staging / packages .-> STG
  ODI -. staging / packages .-> STG
```

## Capas y responsabilidades

| Capa | Componente local | Responsabilidad |
|---|---|---|
| Fuentes | MySQL, PostgreSQL, CSV | Sistemas operacionales simulados con volúmenes realistas y dominios separados |
| Extracción | `scripts/steps.sh` | Consultas incrementales por `updated_at`, exportación pipe-delimited, validación de POS |
| Landing | `data/landing/` | Contrato de archivos estable para Oracle external tables y para conectores enterprise |
| Carga staging | `NEXUS_STG.PKG_STG_LOAD` | Casts, normalización y `BATCH_RUN_ID`; no confía en tipos del archivo |
| Calidad | `NEXUS_STG.PKG_DQ` | Reglas CRITICAL/WARN, cuarentena en `STG_REJECT`, aborto de la corrida ante críticos |
| Modelado | `NEXUS_DW.PKG_DWH_LOAD` | SCD1/SCD2, miembros desconocidos, hechos ERP y POS con MERGE idempotente |
| Control | `NEXUS_CTL.PKG_ETL_AUDIT` | `ETL_RUN`, `ETL_STEP`, `DQ_RESULT`, `FILE_REGISTRY`, `WATERMARK` en transacciones autónomas |
| Reconciliación | `sql/oracle/verify/90_verify_run.sql` | Cuadre de filas y montos staging vs. hechos, integridad SCD2 |
| Observabilidad | Dashboard Node.js | KPIs, corridas, pasos, DQ y ventas diarias para `NEXUS_RO` |
| Evidencia | Archivo + logs + manifiesto | sha256, conteos, IDs de archivo y resultados por corrida |

## Flujo de una corrida

```mermaid
sequenceDiagram
  participant O as orchestrate.sh
  participant A as NEXUS_CTL.PKG_ETL_AUDIT
  participant S as Fuentes
  participant L as Landing
  participant P as Paquetes PL/SQL
  participant V as Verify SQL
  participant D as Dashboard

  O->>A: START_RUN(pipeline, mode, host, pid, git)
  loop 20 pasos auditados
    O->>A: START_STEP(run_id, step, order)
    alt Extracción
      O->>S: SELECT incremental / COPY
      S-->>L: archivos .dat + validación
    else Carga y modelado
      O->>P: LOAD_* / RUN_ALL / LOAD_DIM_* / LOAD_FACT_SALES
      P-->>O: conteos
    end
    O->>A: END_STEP(status, rows, message)
  end
  O->>V: verificación de la corrida
  V-->>O: VERIFICATION PASSED o error
  O->>A: END_RUN(SUCCESS/FAILED, rows)
  D->>A: lee vistas de control
  D->>P: lee dimensiones y hechos
```

### Pasos del orquestador

1. `PREFLIGHT`
2. `PRUNE_STAGING`
3. `EXTRACT_CRM`
4. `EXTRACT_ERP`
5. `INGEST_POS`
6. `REGISTER_FILES`
7. `LOAD_STG_CUSTOMER`
8. `LOAD_STG_PRODUCT`
9. `LOAD_STG_STORE`
10. `LOAD_STG_ORDER`
11. `LOAD_STG_ORDER_LINE`
12. `LOAD_STG_POS`
13. `DQ_CHECKS`
14. `LOAD_DIM_CUSTOMER`
15. `LOAD_DIM_PRODUCT`
16. `LOAD_DIM_STORE`
17. `LOAD_FACT_SALES`
18. `VERIFY_RECONCILIATION`
19. `UPDATE_WATERMARKS`
20. `ARCHIVE_FILES`

Los pasos sin datos se registran como `SKIPPED` y la corrida continúa. Un fallo de regla crítica termina con código 2; un fallo de reconciliación termina con código 3; un error operativo termina con código 1.

## Modos de carga

- **Full:** extrae todos los maestros y pedidos, carga todos los archivos POS disponibles hasta ayer y recarga dimensiones/hechos con MERGE (sin truncar el DW). Al finalizar, los watermarks quedan en el máximo observado.
- **Incremental:** filtra por watermark (`updated_at >= watermark`) en CRM/ERP y usa el archivo POS de la fecha solicitada o de hoy. Los hechos se insertan/actualizan por clave de negocio. En ERP, si cambia solo el header se re-extraen sus líneas; si cambia solo una línea se re-extrae su header, evitando hechos incompletos.
- **Idempotencia:** las claves únicas de hechos (`SOURCE_SYSTEM`, `SOURCE_DOC_ID`) y el MERGE permiten reprocesar sin duplicar. Las dimensiones SCD2 expiran la versión anterior y crean una nueva solo si cambió el hash.
- **Punto en el tiempo:** los hechos ERP se asocian a la versión de cliente/producto vigente en `ORDER_TS`, no a la versión actual. POS usa las dimensiones actuales porque el archivo no trae fecha histórica de cliente/producto.

## Dominios y límites de confianza

- Los puertos de MySQL, PostgreSQL, Oracle y dashboard se publican solo en `127.0.0.1`.
- El dashboard usa `NEXUS_RO`, un usuario sin privilegios de escritura, y consultas con binds.
- El usuario `NEXUS_ETL` solo puede ejecutar los paquetes y leer staging/vistas; no es propietario del DW.
- Los esquemas propietarios `NEXUS_CTL`, `NEXUS_STG` y `NEXUS_DW` no tienen autenticación; se accede a ellos mediante grants y código definer-rights.
- Las credenciales de desarrollo viven en `.env`, ignorado por Git. En producción deben venir de un secret manager, no del repositorio.
- Los archivos de landing se comparten con Oracle en modo lectura/escritura porque el access driver crea `.log`/`.bad`; los `.dat` los escribe únicamente el extractor Bash. El directorio es local y no se expone a la red.

## Decisiones técnicas

| Decisión | Motivo | Trade-off |
|---|---|---|
| External tables en vez de SQL*Loader | La imagen Oracle Free lite incluye `sqlplus` y soporta `ORACLE_LOADER`; evita depender de `sqlldr` en el host | Requiere directorio Oracle y archivos con permisos correctos; no hay rechazos finos de SQL*Loader |
| PL/SQL para DQ y SCD2 | Set-based, cerca del dato, reutilizable por Bash, DataStage y ODI | La lógica no es portable a otro motor sin reescritura |
| Bash como orquestador local | Demuestra Shell real, traps, flock, logs, manejo de exit codes | No reemplaza un scheduler enterprise; el job sequence/load plan es la ruta productiva |
| DataStage y ODI como rutas paralelas | Acredita las herramientas pedidas sin fingir que están instaladas | Requieren licencia, servidor y evidencia capturada por el usuario |
| Node.js + oracledb thin | Sin cliente Oracle nativo, imagen pequeña, consultas read-only | Menos ecosistema que un framework completo; suficiente para operaciones |

## Estado de verificación

En este sandbox se ejecutaron realmente Oracle 23ai Free, MySQL 8.4 y PostgreSQL 16 en Docker: instalación de 5 usuarios/5 paquetes válidos, pipeline full (run 5, 42.492 hechos, reconciliación PASSED), incremental (run 4, 2.203 hechos, reconciliación PASSED), DQ, dashboard contra Oracle y `scripts/verify.sh` en ambos runs. También pasaron `bash -n`, `py_compile`, `make lint`, `docker compose config` y 13/13 pruebas del dashboard. **DataStage y ODI no se ejecutaron**: requieren licencia, servidor y agente; sus artefactos son de construcción/operación, no una simulación. Ver `docs/runbook.md`, `docs/evidence-checklist.md` y `docs/environments.md`.
