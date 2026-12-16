import test from 'node:test';
import assert from 'node:assert/strict';
import express from 'express';
import { createServer } from 'node:http';
import { applyPublicCorsMiddleware } from './cors.js';

test('public client routes emit CORS headers for cross-origin iframes without exposing admin/metrics', async t => {
  const app = express();
  applyPublicCorsMiddleware(app);
  app.get('/healthcheck', (_req, res) => res.json({ status: 'ok' }));
  app.post('/api/admission', (_req, res) => res.json({ token: 't' }));
  app.get('/internal/metrics', (_req, res) => res.json({ metrics: true }));

  const server = createServer(app);
  await new Promise<void>(resolve => server.listen(0, '127.0.0.1', resolve));
  const addr = server.address() as { port: number };
  const base = `http://127.0.0.1:${addr.port}`;
  t.after(async () => {
    await new Promise<void>(resolve => server.close(() => resolve()));
  });

  const preflight = await fetch(`${base}/api/admission`, {
    method: 'OPTIONS',
    headers: { Origin: 'https://games.crazygames.com', 'Access-Control-Request-Method': 'POST' },
  });
  assert.equal(preflight.status, 204);
  assert.equal(preflight.headers.get('access-control-allow-origin'), 'https://games.crazygames.com');

  const health = await fetch(`${base}/healthcheck`, {
    headers: { Origin: 'https://www.crazygames.com' },
  });
  assert.equal(health.status, 200);
  assert.equal(health.headers.get('access-control-allow-origin'), 'https://www.crazygames.com');

  const metrics = await fetch(`${base}/internal/metrics`, {
    headers: { Origin: 'https://www.crazygames.com' },
  });
  assert.equal(metrics.headers.get('access-control-allow-origin'), null);
});
