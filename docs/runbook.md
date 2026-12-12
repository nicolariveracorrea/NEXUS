# Runbook operativo

## Requisitos

- Docker Engine 24+ con Docker Compose v2 (`docker compose version`).
- 8 GB de RAM recomendados (Oracle Free + MySQL + PostgreSQL + Node).
- 10 GB de disco libre; la imagen Oracle lite pesa ~1,8 GB y los volúmenes crecen.
- `make`, `bash`, `python3`, `node` 22+ y `npm` (para validaciones y dashboard).
- Arquitectura `linux/amd64` para la imagen Oracle Free. En Apple Silicon puede requerir emulación y ser considerablemente más lento.
- Puertos locales libres: 1521, 3306, 5432, 8090.

## Primer arranque

```bash
cd /home/nicolas/nexus
make bootstrap          # crea .env si no existe y los directorios de runtime
$EDITOR .env            # cambia TODAS las contraseñas de ejemplo
make up                 # Oracle, MySQL y PostgreSQL
make wait               # espera healthchecks; Oracle puede tardar varios minutos
make db-install         # usuarios, directorios, DDL, paquetes, grants y dimensiones
make pipeline           # carga full + verificación + archivo
```

`make pipeline` ejecuta `up`, `wait`, `db-install` y luego:

```bash
scripts/orchestrate.sh --mode full --triggered-by make-pipeline
```

Al finalizar imprime el `RUN_ID`, la ruta del log, el resultado de la verificación y la URL del dashboard.

### Dashboard

```bash
make dashboard
# http://127.0.0.1:8090
```

El dashboard arranca con `NEXUS_RO` y solo lectura. Si Oracle está sano pero el dashboard devuelve 503, revisa que los grants de `30_grants.sql` se hayan aplicado y que el contenedor tenga `ORACLE_PASSWORD` correcto.

### Carga incremental de demostración

```bash
make incremental
```

Este target:

1. Aplica `data/incremental/crm_updates.sql` (25 clientes) y `data/incremental/erp_updates.sql` (precios, tienda nueva, productos nuevos y pedidos nuevos).
2. Regenera el archivo POS de hoy con el generador determinista.
3. Ejecuta `scripts/orchestrate.sh --mode incremental --date <hoy>`.
4. Actualiza dimensiones SCD2, inserta hechos nuevos y registra watermarks.

Se puede repetir; los `INSERT` incrementales usan `ON CONFLICT DO NOTHING` y los precios se incrementan otro 5% en cada ejecución. Para una demostración limpia, recrea el entorno con `make db-reinstall` y vuelve a ejecutar `make pipeline` antes del incremental.

## Comandos útiles

| Comando | Efecto |
|---|---|
| `make ps` | Estado de contenedores |
| `make logs` | Logs de todos los servicios |
| `make verify` | Reconciliación de la última corrida |
| `make verify RUN_ID=12` | Reconciliación de una corrida concreta |
| `scripts/orchestrate.sh --mode full --dry-run` | Valida entorno y muestra el resumen sin escribir en Oracle |
| `scripts/orchestrate.sh --mode incremental --date 2026-12-11` | Incremental de una fecha POS concreta |
| `scripts/orchestrate.sh --mode incremental --skip-pos` | Solo CRM/ERP; elimina cualquier landing POS viejo |
| `make seed` | Recarga destructivamente las fuentes MySQL/PostgreSQL desde los seeds; no toca Oracle |
| `make down` | Detiene contenedores, conserva volúmenes |
| `make clean` | Detiene y **borra** los volúmenes de bases |
| `make db-reinstall` | `clean` + arranque + reinstalación Oracle con `--force` |

## Semántica de modos y fechas

- `--mode full`: ignora `--date` (emite advertencia), extrae todos los maestros/pedidos y carga archivos POS con fecha **menor o igual a ayer**. No carga el POS de hoy para no mezclar un día potencialmente incompleto.
- `--mode incremental`: usa `POS_DATE` del `.env` si está definido; si no, la fecha de hoy. Si el archivo exacto no existe, el paso POS se marca `SKIPPED` y la corrida sigue con CRM/ERP. Si se pasó `--date` explícito y el archivo no existe, falla.
- Los watermarks solo se actualizan **después** de que la verificación pasa. Un fallo de DQ crítica o de reconciliación no avanza la marca.
- `--skip-prune` evita borrar staging con antigüedad mayor a 30 días. `--keep-landing` conserva los `.dat` en `data/landing` después de archivar.

## Códigos de salida

| Código | Significado |
|---|---|
| 0 | Corrida exitosa (puede incluir pasos `SKIPPED`) |
| 1 | Error operativo, de conexión, extracción o SQL |
| 2 | Regla DQ CRITICAL fallida; la corrida queda `FAILED` |
| 3 | Reconciliación de filas/montos o integridad SCD2 fallida |

Los estados de corrida son `RUNNING`, `SUCCESS`, `FAILED` y `ABORTED`. Los traps `ERR`, `INT` y `TERM` intentan cerrar el paso y la corrida antes de salir.

## Logs y evidencia

- Logs: `logs/pipeline_YYYYmmdd_HHMMSS_PID.log`, además de stdout.
- Archivos procesados: `data/archive/<RUN_ID>/`, con `manifest.txt` que contiene modo, fecha, conteos, checksums, IDs de `FILE_REGISTRY` y rutas.
- Registro en Oracle: `NEXUS_CTL.VW_RUNS`, `VW_RUN_STEPS`, `VW_DQ_RESULTS`, `VW_WATERMARKS`, `VW_FILE_REGISTRY`.
- El manifiesto y los checksums permiten demostrar qué archivo entró en cada corrida.

## Diagnóstico

### Oracle no llega a healthy

```bash
docker logs --tail=200 nexus-oracle
docker inspect --format '{{json .State.Health}}' nexus-oracle
```

La primera inicialización crea la PDB `FREEPDB1` y puede tardar 2–5 minutos. `make wait` espera hasta 600 s. Si el contenedor reinicia por memoria, aumenta la memoria de Docker.

### `ORA-01017: invalid username/password`

- Las contraseñas de `.env` deben ser alfanuméricas (sin `@`, `/`, `"` ni `$`) por el contrato de este proyecto.
- Si cambiaste una contraseña después de crear los usuarios, los usuarios Oracle conservan la anterior. Ejecuta `make db-reinstall` para recrear el entorno.
- No cambies `ORACLE_SERVICE` sin ajustar el healthcheck y `ORACLE_CONNECT_STRING`.

### `ORA-29913` / error de external table

- Los archivos deben estar en `data/landing/` con nombres exactos: `crm_customer.dat`, `erp_product.dat`, `erp_store.dat`, `erp_order.dat`, `erp_order_line.dat`, `pos_sales.dat`.
- Permisos de archivo `644` y directorio `755`; el contenedor Oracle los lee a través de `/nexus/landing`.
- El directorio Oracle `NEXUS_LANDING` se crea en `05_directory.sql`; si falta, `make db-reinstall`.
- Revisa que el archivo no tenga CRLF ni cabecera. POS no lleva header.

### DQ crítica

```sql
SELECT RULE_CODE, ENTITY, STATUS, RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS
  FROM NEXUS_CTL.VW_DQ_RESULTS
 WHERE RUN_ID = <RUN_ID>
 ORDER BY RULE_CODE;

SELECT * FROM NEXUS_STG.STG_REJECT WHERE RUN_ID = <RUN_ID>;
```

Corrige la fuente o el archivo y reprocesa. Una corrida con crítica no actualiza watermarks ni hechos.

### Reconciliación fallida (exit 3)

El script `sql/oracle/verify/90_verify_run.sql` imprime el detalle de `RECON` antes de fallar. Causas típicas:

- Hechos ERP con `PRODUCT_KEY = -1`: falta cargar un producto o la fecha del pedido es anterior a `VALID_FROM`.
- Conteo de filas distinto: una línea pagada no generó hecho o el MERGE no actualizó el `RUN_ID`.
- Monto neto distinto: redondeo o `LINE_NET` inconsistente en la fuente.

No avances el watermark manualmente. Corrige la fuente/staging y repite la corrida.

### Dashboard sin datos

- Comprueba `curl -s http://127.0.0.1:8090/healthz`.
- Si responde 503, Oracle o los grants de `NEXUS_RO` fallan.
- Si el healthcheck está OK pero las tablas están vacías, ejecuta `make pipeline` y refresca.
- El dashboard nunca escribe; no requiere grants de DML.

## Recrear desde cero

```bash
make clean          # borra volúmenes de MySQL, PostgreSQL y Oracle
make pipeline       # vuelve a crear todo
```

Para regenerar los seeds y los archivos POS deterministas:

```bash
python3 data/generator/generate.py --seed 42 --anchor 2026-12-12
make clean
make pipeline
```

Los seeds generados se escriben en `docker/*/initdb/10_data.sql` y los POS en `data/pos/`. Si cambias el `anchor`, las fechas de pedidos/POS cambian y debes regenerar todo el conjunto, no solo un archivo.

## Limitaciones conocidas

- El pipeline local no implementa un scheduler; se invoca manualmente o desde cron/CI.
- No hay autenticación en el dashboard; está pensado para `127.0.0.1`. No lo expongas a Internet sin poner un reverse proxy con autenticación.
- Oracle Free tiene límites de CPU/memoria y no es un entorno productivo.
- DataStage y ODI no se ejecutan aquí; sus guías requieren un entorno licenciado. Ver `docs/environments.md`.
