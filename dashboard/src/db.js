import oracledb from 'oracledb';

export async function createDbPool({ user, password, connectString }) {
  return oracledb.createPool({
    user,
    password,
    connectString,
    poolMin: 0,
    poolMax: 5,
    poolIncrement: 1,
    poolTimeout: 60,
    queueTimeout: 15_000
  });
}

export function createQuery(pool) {
  if (!pool || typeof pool.getConnection !== 'function') {
    throw new TypeError('createQuery requires an Oracle pool');
  }

  return async function query(sql, binds = {}) {
    const connection = await pool.getConnection();
    try {
      const result = await connection.execute(sql, binds, {
        outFormat: oracledb.OUT_FORMAT_OBJECT,
        fetchArraySize: 100
      });
      return result.rows ?? [];
    } finally {
      await connection.close();
    }
  };
}
