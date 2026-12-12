import { createApp } from './src/app.js';
import { createDbPool, createQuery } from './src/db.js';
import { createRepo } from './src/repo.js';

function requiredEnv(name) {
  const value = process.env[name];
  if (!value) {
    console.error(`missing required environment variable: ${name}`);
    process.exit(1);
  }
  return value;
}

function readPort() {
  const raw = process.env.PORT ?? '8090';
  if (!/^\d{1,5}$/.test(raw)) {
    console.error(`invalid PORT: ${raw}`);
    process.exit(1);
  }
  const port = Number(raw);
  if (port < 1 || port > 65535) {
    console.error(`invalid PORT: ${raw}`);
    process.exit(1);
  }
  return port;
}

const port = readPort();
const bind = process.env.BIND ?? '0.0.0.0';
const pool = await createDbPool({
  user: requiredEnv('ORACLE_USER'),
  password: requiredEnv('ORACLE_PASSWORD'),
  connectString: requiredEnv('ORACLE_CONNECT_STRING')
});
const repo = createRepo(createQuery(pool));
const app = createApp({ repo });

const server = app.listen(port, bind, () => {
  console.log(JSON.stringify({ level: 'info', message: 'nexus dashboard listening', port, bind }));
});

server.on('error', async (error) => {
  console.error(JSON.stringify({ level: 'error', message: 'server error', detail: error.message }));
  try {
    await pool.close(5);
  } finally {
    process.exit(1);
  }
});

let shuttingDown = false;
function shutdown(signal) {
  if (shuttingDown) {
    return;
  }
  shuttingDown = true;
  console.log(JSON.stringify({ level: 'info', message: 'shutting down', signal }));

  const forceExit = setTimeout(() => {
    server.closeAllConnections();
    process.exit(1);
  }, 10_000);
  forceExit.unref();

  server.close(async () => {
    try {
      await pool.close(10);
    } catch (error) {
      console.error(JSON.stringify({ level: 'warn', message: 'pool close failed', detail: error.message }));
    } finally {
      clearTimeout(forceExit);
      process.exit(0);
    }
  });
}

process.on('SIGTERM', () => shutdown('SIGTERM'));
process.on('SIGINT', () => shutdown('SIGINT'));
