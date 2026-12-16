import type { Application, NextFunction, Request, Response } from 'express';

export const PUBLIC_CLIENT_CORS_PATHS = ['/health', '/healthcheck', '/api/maps', '/api/admission', '/api/rooms'];

/**
 * Attaches standard cross-origin headers to public client matchmaking/admission
 * endpoints so hosted web platforms (CrazyGames, itch.io, standalone SPAs) can
 * query rooms and request admission tickets without exposing admin/metrics routes.
 */
export function applyPublicCorsMiddleware(app: Application): void {
  app.use(PUBLIC_CLIENT_CORS_PATHS, (req: Request, res: Response, next: NextFunction) => {
    const origin = String(req.headers?.origin ?? '').trim();
    res.setHeader('Access-Control-Allow-Origin', origin || '*');
    res.setHeader('Vary', 'Origin');
    res.setHeader('Access-Control-Allow-Methods', 'GET, POST, OPTIONS');
    res.setHeader('Access-Control-Allow-Headers', 'Origin, X-Requested-With, Content-Type, Accept, Authorization');
    res.setHeader('Access-Control-Max-Age', '86400');
    if (req.method === 'OPTIONS') {
      res.sendStatus(204);
      return;
    }
    next();
  });
}
