const http = require('node:http');
const { Pool } = require('pg');

const port = Number(process.env.PORT || 3000);
let pool;

function getPool() {
  if (!pool) {
    if (!process.env.DATABASE_URL) {
      throw new Error('DATABASE_URL is not set');
    }
    pool = new Pool({ connectionString: process.env.DATABASE_URL });
  }
  return pool;
}

function sendJson(res, status, body) {
  const payload = JSON.stringify(body);
  res.writeHead(status, {
    'content-type': 'application/json; charset=utf-8',
    'content-length': Buffer.byteLength(payload),
  });
  res.end(payload);
}

const server = http.createServer(async (req, res) => {
  const path = new URL(req.url || '/', 'http://localhost').pathname;
  if (req.method === 'GET' && path === '/') {
    sendJson(res, 200, {
      service: 'testbox-sampleapp',
      status: 'ok',
      endpoints: { health: '/health' },
    });
    return;
  }
  if (req.method === 'GET' && path === '/health') {
    try {
      await getPool().query('SELECT 1');
      sendJson(res, 200, { status: 'ok', database: 'up' });
    } catch (err) {
      sendJson(res, 503, {
        status: 'degraded',
        database: 'down',
        error: err instanceof Error ? err.message : String(err),
      });
    }
    return;
  }
  sendJson(res, 404, { error: 'not found' });
});

server.listen(port, '0.0.0.0', () => {
  console.log(`testbox-sampleapp listening on 0.0.0.0:${port}`);
});

function shutdown() {
  server.close(() => {
    if (pool) {
      pool.end().finally(() => process.exit(0));
    } else {
      process.exit(0);
    }
  });
}
process.on('SIGTERM', shutdown);
process.on('SIGINT', shutdown);
