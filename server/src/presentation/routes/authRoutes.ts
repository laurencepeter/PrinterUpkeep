import { Router } from 'express';
import { z } from 'zod';
import { authService } from '../../application/authService';
import { asyncHandler, requireAuth } from '../middleware';
import { userRepo } from '../../infrastructure/repositories/userRepo';
import { ValidationError, UnauthorizedError } from '../../domain/errors';
import bcrypt from 'bcryptjs';
import { config } from '../../config';
import { oidcEnabled, oidcService, readCookie, STATE_COOKIE, stateCookieOptions } from '../../application/oidcService';

export const authRoutes = Router();

const loginSchema = z.object({ username: z.string().min(1), password: z.string().min(1) });

authRoutes.post(
  '/login',
  asyncHandler(async (req, res) => {
    const { username, password } = loginSchema.parse(req.body);
    res.json(await authService.login(username, password));
  }),
);

// --- Single sign-on (OIDC / Authentik) --------------------------------------

// Public: tells the login screen which sign-in options to show.
authRoutes.get('/providers', (_req, res) => {
  res.json({
    local: config.auth.localLoginEnabled,
    sso: oidcEnabled() ? { label: config.oidc.buttonLabel, loginPath: '/api/auth/oidc/login' } : null,
  });
});

/** Back to the web app's login screen with one query parameter. */
function toLogin(res: import('express').Response, param: 'sso_code' | 'sso_error', value: string) {
  res.clearCookie(STATE_COOKIE, { path: stateCookieOptions().path });
  res.redirect(303, `${config.appBaseUrl}login?${param}=${encodeURIComponent(value)}`);
}

authRoutes.get(
  '/oidc/login',
  asyncHandler(async (_req, res) => {
    if (!oidcEnabled()) throw new ValidationError('Single sign-on is not configured');
    try {
      const { url, cookie } = await oidcService.beginLogin();
      res.cookie(STATE_COOKIE, cookie, stateCookieOptions());
      res.redirect(302, url);
    } catch (err) {
      console.error('[sso] could not start sign-in', err);
      toLogin(res, 'sso_error', 'Single sign-on is unavailable right now');
    }
  }),
);

authRoutes.get(
  '/oidc/callback',
  asyncHandler(async (req, res) => {
    if (!oidcEnabled()) throw new ValidationError('Single sign-on is not configured');
    try {
      const code = await oidcService.finishLogin(req.originalUrl, readCookie(req.headers.cookie, STATE_COOKIE));
      toLogin(res, 'sso_code', code);
    } catch (err) {
      // Only our own (user-safe) messages are shown; library errors are logged.
      const message = err instanceof UnauthorizedError ? err.message : 'Single sign-on failed — please try again';
      if (!(err instanceof UnauthorizedError)) console.error('[sso] callback failed', err);
      toLogin(res, 'sso_error', message);
    }
  }),
);

authRoutes.post(
  '/oidc/exchange',
  asyncHandler(async (req, res) => {
    const { code } = z.object({ code: z.string().min(20).max(200) }).parse(req.body);
    const userId = await oidcService.redeem(code);
    res.json(await authService.loginById(userId));
  }),
);

authRoutes.get(
  '/me',
  requireAuth,
  asyncHandler(async (req, res) => {
    res.json(await userRepo.byId(req.user!.id));
  }),
);

authRoutes.post(
  '/change-password',
  requireAuth,
  asyncHandler(async (req, res) => {
    const schema = z.object({ currentPassword: z.string().min(1), newPassword: z.string().min(8) });
    const { currentPassword, newPassword } = schema.parse(req.body);
    const record = await userRepo.byUsernameWithHash(req.user!.username);
    if (!record || !(await bcrypt.compare(currentPassword, record.password_hash as string))) {
      throw new UnauthorizedError('Current password is incorrect');
    }
    if (currentPassword === newPassword) throw new ValidationError('New password must differ');
    await userRepo.update(req.user!.id, { passwordHash: await authService.hashPassword(newPassword) });
    res.json({ ok: true });
  }),
);
