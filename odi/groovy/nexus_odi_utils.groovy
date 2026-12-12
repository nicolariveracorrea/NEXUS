/*
 * nexus_odi_utils.groovy
 *
 * Utilidad Groovy para Oracle Data Integrator 12c/21c:
 *   - listar escenarios del work repository
 *   - ejecutar un escenario en un agente remoto (síncrono o asíncrono)
 *   - consultar el estado de una sesión
 *
 * ADVERTENCIA DE VERSIÓN
 * ----------------------
 * Este script usa la API pública del SDK de ODI:
 *   oracle.odi.core.OdiInstance
 *   oracle.odi.domain.runtime.scenario.OdiScenario
 *   oracle.odi.domain.runtime.scenario.finder.IOdiScenarioFinder
 *   oracle.odi.runtime.agent.invocation.RemoteRuntimeAgentInvoker
 *   oracle.odi.runtime.agent.invocation.StartupParams
 *   oracle.odi.runtime.agent.invocation.SessionStatusInfo
 *   oracle.odi.runtime.agent.invocation.ExecutionInfo
 *
 * Las firmas fueron contrastadas con la referencia Java de ODI 12.2.1.4.
 * Pueden existir diferencias en 12.1.x, 12.2.1.1/2/3 o 21c; verificar contra
 * la referencia de la versión instalada antes de usarlo en producción.
 *
 * NO EJECUTADO: este entorno no tiene ODI instalado ni licencia. No se afirma
 * que el script haya corrido. Es un artefacto de diseño reproducible.
 *
 * USO
 * ---
 * En ODI Studio (Tools > Groovy > New Script), la variable `odiInstance` ya
 * está ligada al repositorio actual. El script la detecta y no vuelve a
 * conectar.
 *
 * Fuera de Studio, definir variables de entorno (nunca hardcodear):
 *   ODI_MASTER_URL, ODI_MASTER_DRIVER (default oracle.jdbc.OracleDriver),
 *   ODI_MASTER_USER, ODI_MASTER_PASSWORD, ODI_WORK_REPO,
 *   ODI_USER, ODI_PASSWORD, ODI_AGENT_URL
 *
 * Comandos:
 *   list [filtro]
 *   run <scenario> <version> <context> [--async] [--var K=V]...
 *       [--agent-url URL] [--session-name NAME] [--keywords K]
 *       [--log-level N] [--timeout-ms N] [--poll-ms N]
 *   status <sessionId>
 *
 * Ejemplos:
 *   list MAP_
 *   run MAP_CUSTOMER_CRM 001 DEV --var RUN_ID=123 --var RUN_MODE=INCREMENTAL
 *   status 456789
 *
 * En Studio, un error lanza una excepción para no cerrar la aplicación.
 * Fuera de Studio, el script termina con código distinto de cero.
 */

import oracle.odi.core.OdiInstance
import oracle.odi.core.config.MasterRepositoryDbInfo
import oracle.odi.core.config.WorkRepositoryDbInfo
import oracle.odi.core.config.OdiInstanceConfig
import oracle.odi.core.config.PoolingAttributes
import oracle.odi.core.security.Authentication
import oracle.odi.domain.runtime.scenario.OdiScenario
import oracle.odi.domain.runtime.scenario.finder.IOdiScenarioFinder
import oracle.odi.runtime.agent.invocation.RemoteRuntimeAgentInvoker
import oracle.odi.runtime.agent.invocation.StartupParams
import oracle.odi.runtime.agent.invocation.SessionStatusInfo
import oracle.odi.runtime.agent.invocation.ExecutionInfo
import oracle.odi.runtime.agent.invocation.InvocationException

// ---------------------------------------------------------------------------
// Configuración y utilidades
// ---------------------------------------------------------------------------

def env = System.getenv()
def out = System.out
def err = System.err

boolean studioMode = binding.hasVariable('odiInstance') && binding.getVariable('odiInstance') != null
OdiInstance odi = studioMode ? (OdiInstance) binding.getVariable('odiInstance') : null
boolean ownsInstance = false

def usage = {
    out.println """
Uso: nexus_odi_utils.groovy <comando> [opciones]

Comandos:
  list [filtro]                 Lista escenarios (nombre, versión, id).
  run <nombre> <version> <contexto> [opciones]
                                Ejecuta un escenario en el agente.
  status <sessionId>            Consulta el estado de una sesión.

Opciones de run:
  --async                       No espera el fin; imprime el sessionId.
  --var CLAVE=VALOR             Variable de escenario (repetible).
  --agent-url URL               URL del agente (default: ODI_AGENT_URL).
  --session-name NOMBRE         Nombre de la sesión en Operator.
  --keywords K1,K2              Keywords de la sesión.
  --log-level N                 0..6 (default 5).
  --timeout-ms N                Timeout de espera (default 0 = sin límite).
  --poll-ms N                   Intervalo de polling (default 2000).

Variables de entorno fuera de Studio:
  ODI_MASTER_URL, ODI_MASTER_DRIVER, ODI_MASTER_USER, ODI_MASTER_PASSWORD,
  ODI_WORK_REPO, ODI_USER, ODI_PASSWORD, ODI_AGENT_URL

Notas:
  - No se hardcodean credenciales.
  - En Studio no se llama System.exit(); un error se propaga como excepción.
  - La API es version-sensitive; verificar contra la versión instalada.
"""
}

def fail = { String message ->
    err.println("ERROR: ${message}")
    if (studioMode) {
        throw new RuntimeException(message)
    }
    System.exit(2)
}

def requireEnv = { String name ->
    def value = env[name]
    if (value == null || value.trim().isEmpty()) {
        fail("falta la variable de entorno ${name}")
    }
    value
}

def connectStandalone = {
    def masterUrl = requireEnv('ODI_MASTER_URL')
    def masterDriver = env['ODI_MASTER_DRIVER'] ?: 'oracle.jdbc.OracleDriver'
    def masterUser = requireEnv('ODI_MASTER_USER')
    def masterPass = requireEnv('ODI_MASTER_PASSWORD')
    def workRepo = requireEnv('ODI_WORK_REPO')
    def odiUser = requireEnv('ODI_USER')
    def odiPass = requireEnv('ODI_PASSWORD')

    def masterInfo = new MasterRepositoryDbInfo(
        masterUrl,
        masterDriver,
        masterUser,
        masterPass.toCharArray(),
        new PoolingAttributes()
    )
    def workInfo = new WorkRepositoryDbInfo(workRepo, new PoolingAttributes())
    def instance = OdiInstance.createInstance(new OdiInstanceConfig(masterInfo, workInfo))
    def auth = instance.getSecurityManager().createAuthentication(odiUser, odiPass.toCharArray())
    instance.getSecurityManager().setCurrentThreadAuthentication(auth)
    instance
}

def ensureInstance = {
    if (odi == null) {
        odi = connectStandalone()
        ownsInstance = true
    }
    odi
}

def scenarioFinder = {
    (IOdiScenarioFinder) ensureInstance().getTransactionalEntityManager().getFinder(OdiScenario.class)
}

def listScenarios = { String filter ->
    def finder = scenarioFinder()
    def all = finder.findAll()
    def filtered = all.findAll { OdiScenario s ->
        filter == null || filter.isEmpty() ||
            (s.getName() != null && s.getName().toUpperCase().contains(filter.toUpperCase()))
    }.sort { OdiScenario s -> "${s.getName()}|${s.getVersion()}" }

    if (filtered.isEmpty()) {
        out.println("No se encontraron escenarios${filter ? ' con filtro ' + filter : ''}.")
        return
    }
    out.println(String.format("%-40s %-8s %s", 'ESCENARIO', 'VERSION', 'SCENARIO_ID'))
    out.println('-' * 70)
    filtered.each { OdiScenario s ->
        out.println(String.format("%-40s %-8s %s",
            s.getName(), s.getVersion(), String.valueOf(s.getScenarioId())))
    }
    out.println("\nTotal: ${filtered.size()} escenario(s).")
}

def parseVars = { List<String> argv ->
    Map<String, String> vars = new LinkedHashMap<>()
    for (int i = 0; i < argv.size(); i++) {
        if (argv[i] == '--var') {
            if (i + 1 >= argv.size()) fail('--var requiere CLAVE=VALOR')
            def pair = argv[++i]
            def idx = pair.indexOf('=')
            if (idx <= 0) fail("--var inválido: ${pair}; usar CLAVE=VALOR")
            vars[pair.substring(0, idx)] = pair.substring(idx + 1)
        }
    }
    vars
}

def argValue = { List<String> argv, String option, String defaultValue = null ->
    int idx = argv.indexOf(option)
    if (idx < 0) return defaultValue
    if (idx + 1 >= argv.size()) fail("${option} requiere un valor")
    argv[idx + 1]
}

def printExecution = { ExecutionInfo info ->
    out.println("sessionId      : ${info.getSessionId()}")
    out.println("status         : ${info.getSessionStatus()}")
    out.println("statusRepo     : ${info.getSessionStatusInRepository()}")
    out.println("returnCode     : ${info.getReturnCode()}")
    out.println("message        : ${info.getStatusMessage()}")
}

def isTerminal = { String status ->
    if (status == null) return false
    def s = status.toLowerCase()
    s.contains('done') || s.contains('error') || s.contains('warning') ||
        s.contains('aborted') || s.contains('stopped')
}

def pollSession = { RemoteRuntimeAgentInvoker invoker, long sessionId, String workRepo,
                    long timeoutMs, long pollMs ->
    long start = System.currentTimeMillis()
    while (true) {
        List<SessionStatusInfo> statuses
        try {
            statuses = (List<SessionStatusInfo>) invoker.invokeGetSessionStatus([sessionId], workRepo)
        } catch (InvocationException e) {
            fail("no se pudo consultar la sesión ${sessionId}: ${e.message}")
        }
        if (statuses == null || statuses.isEmpty()) {
            fail("el agente no devolvió estado para la sesión ${sessionId}")
        }
        def st = statuses.get(0)
        out.println("session ${st.getSessionId()}: ${st.getSessionStatus()} " +
                    "(rc=${st.getSessionReturnCode()}) ${st.getSessionMessage() ?: ''}")
        if (isTerminal(st.getSessionStatus())) {
            def rc = st.getSessionReturnCode()
            return (rc == null || rc == '0' || rc == '') ? 0 : 4
        }
        if (timeoutMs > 0 && (System.currentTimeMillis() - start) > timeoutMs) {
            err.println("TIMEOUT esperando la sesión ${sessionId}; sigue en estado ${st.getSessionStatus()}")
            return 5
        }
        Thread.sleep(pollMs)
    }
}

def runScenario = { List<String> argv ->
    if (argv.size() < 4) {
        fail('run requiere <scenario> <version> <contexto>')
    }
    def scenarioName = argv[1]
    def scenarioVersion = argv[2]
    def context = argv[3]
    def async = argv.contains('--async')
    def agentUrl = argValue(argv, '--agent-url', env['ODI_AGENT_URL'])
    if (agentUrl == null || agentUrl.trim().isEmpty()) {
        fail('falta --agent-url o ODI_AGENT_URL')
    }
    def sessionName = argValue(argv, '--session-name', scenarioName)
    def keywords = argValue(argv, '--keywords', null)
    def logLevelStr = argValue(argv, '--log-level', '5')
    def timeoutStr = argValue(argv, '--timeout-ms', '0')
    def pollStr = argValue(argv, '--poll-ms', '2000')
    def odiUser = env['ODI_USER']
    def odiPass = env['ODI_PASSWORD']
    def workRepo = env['ODI_WORK_REPO']

    if (odiUser == null || odiPass == null || workRepo == null) {
        fail('faltan ODI_USER, ODI_PASSWORD u ODI_WORK_REPO para invocar el agente')
    }
    int logLevel
    long timeoutMs
    long pollMs
    try {
        logLevel = Integer.parseInt(logLevelStr)
        timeoutMs = Long.parseLong(timeoutStr)
        pollMs = Long.parseLong(pollStr)
    } catch (NumberFormatException e) {
        fail('--log-level, --timeout-ms y --poll-ms deben ser numéricos')
    }
    if (logLevel < 0 || logLevel > 6) fail('--log-level debe estar entre 0 y 6')
    if (pollMs <= 0) fail('--poll-ms debe ser > 0')

    def vars = parseVars(argv)
    def invoker = new RemoteRuntimeAgentInvoker(agentUrl, odiUser, odiPass.toCharArray())
    def params = new StartupParams(vars as Map)

    try {
        // Firma de 9 argumentos (12.2.1.4): nombre, versión, variables, keywords,
        // contexto, log level, session name, síncrono, work repository.
        ExecutionInfo info = invoker.invokeStartScenario(
            scenarioName,
            scenarioVersion,
            params,
            keywords,
            context,
            logLevel,
            sessionName,
            !async,
            workRepo
        )
        out.println("Escenario ${scenarioName} versión ${scenarioVersion} en contexto ${context}")
        printExecution(info)

        if (async) {
            out.println("Ejecución asíncrona; consultar con: status ${info.getSessionId()}")
            return 0
        }

        def rc = info.getReturnCode()
        if (rc != null && rc != 0) {
            err.println("El escenario terminó con return code ${rc}")
            return 4
        }
        if (info.getSessionStatus() != null && isTerminal(info.getSessionStatus().toString()) &&
            info.getSessionStatus().toString().toLowerCase().contains('error')) {
            err.println("El escenario terminó en error: ${info.getStatusMessage()}")
            return 4
        }
        return 0
    } catch (InvocationException e) {
        err.println("InvocationException: ${e.message}")
        return 4
    } catch (Exception e) {
        err.println("Error ejecutando el escenario: ${e.class.name}: ${e.message}")
        return 4
    }
}

def statusSession = { List<String> argv ->
    if (argv.size() < 2) fail('status requiere <sessionId>')
    long sessionId
    try {
        sessionId = Long.parseLong(argv[1])
    } catch (NumberFormatException e) {
        fail("sessionId inválido: ${argv[1]}")
    }
    def odiUser = env['ODI_USER']
    def odiPass = env['ODI_PASSWORD']
    def workRepo = env['ODI_WORK_REPO']
    def agentUrl = env['ODI_AGENT_URL']
    if (odiUser == null || odiPass == null || workRepo == null || agentUrl == null) {
        fail('faltan ODI_USER, ODI_PASSWORD, ODI_WORK_REPO u ODI_AGENT_URL')
    }
    def invoker = new RemoteRuntimeAgentInvoker(agentUrl, odiUser, odiPass.toCharArray())
    try {
        List<SessionStatusInfo> statuses =
            (List<SessionStatusInfo>) invoker.invokeGetSessionStatus([sessionId], workRepo)
        if (statuses == null || statuses.isEmpty()) {
            fail("el agente no devolvió estado para la sesión ${sessionId}")
        }
        statuses.each { SessionStatusInfo st ->
            out.println("sessionId      : ${st.getSessionId()}")
            out.println("status         : ${st.getSessionStatus()}")
            out.println("returnCode     : ${st.getSessionReturnCode()}")
            out.println("message        : ${st.getSessionMessage()}")
        }
        return 0
    } catch (InvocationException e) {
        err.println("InvocationException: ${e.message}")
        return 4
    }
}

// ---------------------------------------------------------------------------
// Main
// ---------------------------------------------------------------------------

def argv = (args as List<String>)
if (argv.isEmpty() || argv[0] in ['-h', '--help', 'help']) {
    usage()
    return
}

def command = argv[0]
int exitCode = 0
try {
    switch (command) {
        case 'list':
            listScenarios(argv.size() > 1 ? argv[1] : null)
            break
        case 'run':
            exitCode = runScenario(argv)
            break
        case 'status':
            exitCode = statusSession(argv)
            break
        default:
            err.println("Comando desconocido: ${command}")
            usage()
            exitCode = 2
    }
} catch (Throwable t) {
    err.println("ERROR no controlado: ${t.class.name}: ${t.message}")
    if (env['ODI_DEBUG'] == '1') {
        t.printStackTrace(err)
    }
    exitCode = 4
} finally {
    if (ownsInstance && odi != null) {
        try {
            odi.close()
        } catch (Exception e) {
            err.println("Aviso: no se pudo cerrar OdiInstance: ${e.message}")
        }
    }
}

if (studioMode && exitCode != 0) {
    throw new RuntimeException("nexus_odi_utils terminó con código ${exitCode}")
}
if (!studioMode && exitCode != 0) {
    System.exit(exitCode)
}
