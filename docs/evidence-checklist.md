# Checklist de evidencia

El objetivo es poder demostrar, sin exagerar, qué se ejecutó y qué solo se diseñó. Guarda la evidencia en `evidence/<RUN_ID>/` (no la subas si contiene credenciales).

## 1. Evidencia de la ruta local (la que sí se puede ejecutar)

### 1.1 Identificación de la corrida

```bash
RUN_ID=<id>
mkdir -p "evidence/$RUN_ID"
```

Captura:

```sql
SELECT RUN_ID, RUN_UUID, PIPELINE, RUN_MODE, STATUS, STARTED_AT, FINISHED_AT,
       DURATION_SEC, TRIGGERED_BY, HOST_NAME, OS_PID, GIT_COMMIT, ROWS_LOADED, ERROR_MESSAGE
  FROM NEXUS_CTL.VW_RUNS
 WHERE RUN_ID = &run_id;
```

Guarda la salida como `run.txt`.

### 1.2 Pasos y errores

```sql
SELECT STEP_ORDER, STEP_NAME, STATUS, STARTED_AT, FINISHED_AT, ROWS_PROCESSED, MESSAGE
  FROM NEXUS_CTL.VW_RUN_STEPS
 WHERE RUN_ID = &run_id
 ORDER BY STEP_ORDER;

SELECT * FROM NEXUS_CTL.ETL_ERROR WHERE RUN_ID = &run_id ORDER BY CREATED_AT;
```

Guarda `steps.txt` y `errors.txt`.

### 1.3 Calidad

```sql
SELECT RULE_CODE, ENTITY, SEVERITY, STATUS, RECORDS_CHECKED, RECORDS_FAILED, SAMPLE_KEYS
  FROM NEXUS_CTL.VW_DQ_RESULTS
 WHERE RUN_ID = &run_id
 ORDER BY RULE_CODE;

SELECT * FROM NEXUS_STG.STG_REJECT WHERE RUN_ID = &run_id ORDER BY REJECT_ID;
```

Guarda `dq.txt` y `rejects.txt`. Si hay reglas WARN, explica por qué son aceptables y qué registros quedaron en cuarentena.

### 1.4 Reconciliación

```bash
scripts/verify.sh "$RUN_ID" | tee "evidence/$RUN_ID/verify.txt"
```

Debe terminar con `VERIFICATION PASSED`. Adjunta también la salida de:

```sql
SELECT SOURCE_SYSTEM, COUNT(*) AS FILAS, SUM(NET_AMOUNT) AS NETO
  FROM NEXUS_DW.FCT_SALES
 WHERE RUN_ID = &run_id
 GROUP BY SOURCE_SYSTEM
 ORDER BY SOURCE_SYSTEM;
```

### 1.5 Archivos y hashes

```sql
SELECT FILE_ID, SOURCE_SYSTEM, FILE_NAME, DIRECTION, SHA256, SIZE_BYTES, ROW_COUNT, STATUS, REGISTERED_AT
  FROM NEXUS_CTL.VW_FILE_REGISTRY
 WHERE RUN_ID = &run_id
 ORDER BY FILE_ID;
```

Guarda `files.txt`. Adjunta:

```bash
sha256sum data/archive/$RUN_ID/* 2>/dev/null | tee "evidence/$RUN_ID/sha256.txt"
cat "data/archive/$RUN_ID/manifest.txt" | tee "evidence/$RUN_ID/manifest.txt"
```

### 1.6 Dimensiones e historia

```sql
SELECT CUSTOMER_ID, COUNT(*) AS VERSIONES,
       SUM(CASE WHEN IS_CURRENT = 'Y' THEN 1 ELSE 0 END) AS ACTUALES
  FROM NEXUS_DW.DIM_CUSTOMER
 GROUP BY CUSTOMER_ID
HAVING COUNT(*) > 1
 ORDER BY VERSIONES DESC;

SELECT CUSTOMER_KEY, CUSTOMER_ID, VALID_FROM, VALID_TO, IS_CURRENT, VERSION_NO
  FROM NEXUS_DW.DIM_CUSTOMER
 WHERE CUSTOMER_ID IN (101, 2500)
 ORDER BY CUSTOMER_ID, VERSION_NO;
```

Repite para `DIM_PRODUCT` con productos modificados por el incremental. Demuestra que una actualización creó una versión nueva y que la anterior quedó cerrada.

### 1.7 Watermarks

```sql
SELECT SOURCE_SYSTEM, ENTITY, WATERMARK_VALUE, RUN_ID, UPDATED_AT
  FROM NEXUS_CTL.VW_WATERMARKS
 ORDER BY SOURCE_SYSTEM, ENTITY;
```

Guarda `watermarks.txt` antes y después del incremental para probar el avance.

### 1.8 Dashboard

- Captura de la vista principal con KPIs, gráfico y tabla de corridas.
- Captura del detalle de pasos y del panel DQ para la corrida.
- `curl -s http://127.0.0.1:8090/healthz` guardado como `healthz.json`.
- No edites las capturas. Si ocultas datos, dilo.

### 1.9 Log del pipeline

Adjunta el archivo `logs/pipeline_*.log` de la corrida. Si es muy grande, incluye las líneas de inicio, pasos, DQ, verificación y cierre; no solo el final.

## 2. Evidencia de DataStage (requiere entorno licenciado)

Guarda en `evidence/datastage/`:

1. **XML export** del proyecto o de los jobs (`JOB_LD_*`, `JOB_DW_*`, `JSQ_NEXUS_DAILY`).
2. **Captura de Designer** de al menos dos jobs: uno de extracción y uno SCD2/fact.
3. **Captura de Director** con la última ejecución y estado.
4. **Log de `dsjob`**:

   ```bash
   dsjob -jobinfo "$DS_PROJECT" JSQ_NEXUS_DAILY > jobinfo.txt
   dsjob -logsum "$DS_PROJECT" JSQ_NEXUS_DAILY > logsum.txt
   ```

   Ajusta la sintaxis si tu versión usa otros parámetros; verifica con `dsjob -help`.
5. **Salida del script** `datastage/scripts/dsjob_run_nexus.sh`, con `RUN_ID` y fecha.
6. **Conteos Oracle** de la misma corrida (`VW_RUNS`, `VW_RUN_STEPS`, `FCT_SALES` por fuente).
7. **Checklist de aceptación** de `datastage/job-specs/` firmada por ti, indicando qué se probó y qué no.

No presentes capturas de otro proyecto, diagramas sin ejecución ni logs inventados. Si el job falla, guarda el fallo y explica la corrección: también es evidencia válida.

## 3. Evidencia de ODI (requiere entorno licenciado)

Guarda en `evidence/odi/`:

1. **Export XML** del repositorio o de los objetos: topology, models, mappings, load plan, scenarios.
2. **Captura de Topology** con los data servers y el agente.
3. **Captura de Designer** de un mapping de staging y uno SCD2/fact.
4. **Captura de Operator** con la ejecución del load plan/escenario y el estado.
5. **Log del agente** y salida de `odi/scripts/run_scenario.sh`.
6. **Identificador de sesión/escenario** y timestamp.
7. **Conteos Oracle** y reconciliación de la misma corrida.
8. **Variables** `RUN_ID`, `RUN_MODE`, `RUN_DATE` visibles en el log o en Operator.

Los nombres exactos de las tablas del repositorio ODI (`SNP_*`) y de los comandos pueden variar por versión. No los inventes en la entrevista: muestra el log real de tu instalación.

## 4. Qué NO cuenta como evidencia

- Un script Python que imprima "DataStage job completed".
- Un diagrama sin job/mapping ni ejecución.
- Capturas recortadas o sin `RUN_ID`/timestamp.
- Consultas a una base distinta de la que se cargó.
- Decir "funciona" sin mostrar logs ni reconciliación.
- Adjuntar `.env`, contraseñas, tokens o dumps con PII.

## 5. Paquete mínimo para entrevista

Si solo tienes 10 minutos, lleva:

1. Diagrama de arquitectura (`docs/architecture.md`).
2. `run.txt` + `steps.txt` de una corrida real.
3. `verify.txt` con `VERIFICATION PASSED`.
4. `dq.txt` con reglas WARN/FAIL explicadas.
5. `files.txt` + `manifest.txt` con sha256.
6. Captura del dashboard.
7. Para DataStage/ODI: XML export + log de ejecución + captura de Director/Operator. Si aún no tienes entorno, dilo y muestra el diseño y el plan de ejecución; no lo presentes como ejecutado.

## 6. Frase honesta para la entrevista

> "La ruta Oracle + Bash + dashboard la ejecuté y aquí están los logs, la reconciliación y los hashes. DataStage y ODI los implementé como artefactos reproducibles en este repositorio, pero no tengo licencia en mi entorno personal; el diseño, los jobs/mappings y los scripts de operación están listos para ejecutarse en el entorno de la empresa. Prefiero mostrarle exactamente qué corrí y qué falta, antes que simular una ejecución."
