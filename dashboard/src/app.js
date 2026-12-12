import path from 'node:path';
import { fileURLToPath } from 'node:url';
import express from 'express';
import helmet from 'helmet';
import rateLimit from 'express-rate-limit';
import { HttpError, parseDays, parseLimit, parseRunId, parseStatus } from './validate.js';

const here = path.dirname(fileURLToPath(import.meta.url));
const defaultPublicDir = path.resolve(here, '..', 'public');

const wrap = (handler) => (req, res, next) => {
  Promise.resolve(handler(req, res, next)).catch(next);
};

export function createApp({ repo, enableRateLimit = true, logger = console, publicDir = defaultPublicDir } = {}) {
  if (!repo || typeof repo !== 'object') {
    throw new TypeError('createApp requires a repo');
  }

  const app = express();
  app.disable('x-powered-by');
  app.set('trust proxy', false);

  app.use(
    helmet({
      contentSecurityPolicy: {
        directives: {
          'default-src': ["'self'"],
          'script-src': ["'self'"],
          'style-src': ["'self'"],
          'img-src': ["'self'", 'data:'],
          'connect-src': ["'self'"],
          'font-src': ["'self'"],
          'object-src': ["'none'"],
          'base-uri': ["'self'"],
          'form-action': ["'self'"],
          'frame-ancestors': ["'none'"],
          'upgrade-insecure-requests': null
        }
      },
      referrerPolicy: { policy: 'no-referrer' }
    })
  );

  if (enableRateLimit) {
    app.use(
      '/api',
      rateLimit({
        windowMs: 60_000,
        limit: 240,
        standardHeaders: 'draft-7',
        legacyHeaders: false,
        message: { error: 'rate_limited', message: 'too many requests' }
      })
    );
  }

  const api = express.Router();
  api.use((req, res, next) => {
    res.setHeader('Cache-Control', 'no-store');
    next();
  });

  api.get(
    '/summary',
    wrap(async (req, res) => {
      res.json(await repo.summary());
    })
  );

  api.get(
    '/runs',
    wrap(async (req, res) => {
      const limit = parseLimit(req.query.limit);
      const status = parseStatus(req.query.status);
      const runs = await repo.runs({ limit, status });
      res.json({ runs });
    })
  );

  api.get(
    '/runs/:id/steps',
    wrap(async (req, res) => {
      const runId = parseRunId(req.params.id);
      const result = await repo.runWithSteps(runId);
      if (!result) {
        res.status(404).json({ error: 'run_not_found', message: `run ${runId} was not found` });
        return;
      }
      res.json(result);
    })
  );

  api.get(
    '/dq',
    wrap(async (req, res) => {
      const runId = req.query.run_id === undefined ? null : parseRunId(req.query.run_id);
      const result = await repo.dq(runId);
      if (!result) {
        res.status(404).json({ error: 'run_not_found', message: `run ${runId} was not found` });
        return;
      }
      res.json(result);
    })
  );

  api.get(
    '/sales/daily',
    wrap(async (req, res) => {
      const days = parseDays(req.query.days);
      const daily = await repo.salesDaily(days);
      res.json({ days, daily });
    })
  );

  api.use((req, res) => {
    res.status(404).json({ error: 'not_found' });
  });

  app.use('/api', api);

  app.get('/healthz', async (req, res) => {
    res.setHeader('Cache-Control', 'no-store');
    try {
      await repo.health();
      res.status(200).json({ status: 'ok', db: 'up' });
    } catch (error) {
      logger.error('health check failed', { message: error.message });
      res.status(503).json({ status: 'degraded', db: 'down' });
    }
  });

  app.use(
    express.static(publicDir, {
      index: 'index.html',
      maxAge: '1h',
      setHeaders(res, filePath) {
        if (filePath.endsWith('.html')) {
          res.setHeader('Cache-Control', 'no-cache');
        }
      }
    })
  );

  app.use((req, res) => {
    res.status(404).type('text/plain').send('Not found');
  });

  app.use((error, req, res, next) => {
    if (res.headersSent) {
      next(error);
      return;
    }

    if (error instanceof HttpError) {
      res.status(error.status).json({ error: error.code, message: error.message });
      return;
    }

    logger.error('request failed', {
      path: req.path,
      message: error.message,
      code: error.code ?? null
    });
    res.status(500).json({ error: 'internal_error', message: 'unexpected server error' });
  });

  return app;
}
