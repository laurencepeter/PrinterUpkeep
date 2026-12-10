import crypto from 'crypto';
import bcrypt from 'bcryptjs';
import { Issuer, Client, generators } from 'openid-client';
import { config } from '../config';
import { query, queryOne } from '../db/pool';
import { RoleCode } from '../domain/types';
import { UnauthorizedError } from '../domain/errors';

/**
 * OpenID Connect sign-in (Authorization Code flow + PKCE), built for Authentik
 * but standard OIDC throughout.
 *
 *   1. /api/auth/oidc/login     → redirect to the IdP. state, nonce and the PKCE
 *                                 verifier travel in a short-lived, signed,
 *                                 HttpOnly cookie, so any API replica can finish
 *                                 the flow (nothing kept in process memory).
 *   2. /api/auth/oidc/callback  → validate state, exchange the code, verify the
 *                                 ID token (signature, issuer, audience, nonce),
 *                                 find or create the user, then redirect to the
 *                                 web app with a single-use 60-second code.
 *   3. /api/auth/oidc/exchange  → the web app swaps that code for the normal
 *                                 API token. The token itself never appears in a
 *                                 URL, browser history or proxy log.
 */

export const STATE_COOKIE = 'pu_oidc';
const STATE_TTL_SECONDS = 600;
const HANDOFF_TTL_SECONDS = 60;

export function oidcEnabled(): boolean {
  const o = config.oidc;
  return Boolean(o.issuer && o.clientId && o.redirectUri);
}

let clientPromise: Promise<Client> | null = null;

/** Discovered once per process; retried on the next sign-in if discovery fails. */
function getClient(): Promise<Client> {
  if (!clientPromise) {
    clientPromise = Issuer.discover(config.oidc.issuer)
      .then(
        (issuer) =>
          new issuer.Client({
            client_id: config.oidc.clientId,
            client_secret: config.oidc.clientSecret || undefined,
            redirect_uris: [config.oidc.redirectUri],
            response_types: ['code'],
            token_endpoint_auth_method: config.oidc.clientSecret ? 'client_secret_basic' : 'none',
          }),
      )
      .catch((err) => {
        clientPromise = null;
        throw err;
      });
  }
  return clientPromise;
}

// --- Signed state cookie -------------------------------------------------------

interface FlowState {
  s: string; // state
  n: string; // nonce
  v: string; // PKCE code verifier
  e: number; // expiry (unix seconds)
}

function cookieKey(): Buffer {
  // Derived from JWT_SECRET so no extra secret has to be configured.
  return crypto.createHmac('sha256', config.auth.jwtSecret).update('oidc-state-cookie').digest();
}

function sign(payload: string): string {
  return crypto.createHmac('sha256', cookieKey()).update(payload).digest('base64url');
}

function encodeState(state: FlowState): string {
  const payload = Buffer.from(JSON.stringify(state)).toString('base64url');
  return `${payload}.${sign(payload)}`;
}

function decodeState(raw: string | undefined): FlowState | null {
  if (!raw) return null;
  const [payload, mac] = raw.split('.');
  if (!payload || !mac) return null;
  const expected = sign(payload);
  if (mac.length !== expected.length || !crypto.timingSafeEqual(Buffer.from(mac), Buffer.from(expected))) {
    return null;
  }
  try {
    const state = JSON.parse(Buffer.from(payload, 'base64url').toString('utf8')) as FlowState;
    return state.e > Date.now() / 1000 ? state : null;
  } catch {
    return null;
  }
}

export function stateCookieOptions() {
  return {
    httpOnly: true,
    // Lax: the cookie must ride along on the top-level redirect back from the IdP.
    sameSite: 'lax' as const,
    secure: config.oidc.redirectUri.startsWith('https://'),
    // '/' works both directly and behind a path-prefix proxy (where the browser
    // sees /printerlogs/api/... and nginx may also rewrite cookie paths). The
    // cookie is signed, HttpOnly, single-purpose and expires in 10 minutes.
    path: process.env.OIDC_COOKIE_PATH ?? '/',
    maxAge: STATE_TTL_SECONDS * 1000,
  };
}

/** Read one cookie from the raw header (no cookie-parser dependency). */
export function readCookie(header: string | undefined, name: string): string | undefined {
  if (!header) return undefined;
  for (const part of header.split(';')) {
    const [k, ...rest] = part.trim().split('=');
    if (k === name) return decodeURIComponent(rest.join('='));
  }
  return undefined;
}

// --- Role mapping and account provisioning -------------------------------------------

function groupsFrom(claims: Record<string, unknown>): string[] {
  const raw = claims[config.oidc.groupsClaim];
  if (Array.isArray(raw)) return raw.map(String);
  if (typeof raw === 'string') return raw.split(',').map((g) => g.trim());
  return [];
}

/** Role from IdP groups, or null when no group mapping is configured. */
function roleFromGroups(groups: string[]): RoleCode | null {
  const { adminGroups, officerGroups, viewerGroups, defaultRole } = config.oidc;
  if (!adminGroups.length && !officerGroups.length && !viewerGroups.length) return null;
  const has = (list: string[]) => list.some((g) => groups.includes(g));
  if (has(adminGroups)) return 'admin';
  if (has(officerGroups)) return 'ict_officer';
  if (has(viewerGroups)) return 'viewer';
  return defaultRole;
}

async function uniqueUsername(base: string): Promise<string> {
  const clean = (base || 'user').toLowerCase().replace(/[^a-z0-9._-]+/g, '.').slice(0, 60) || 'user';
  for (let i = 0; i < 50; i++) {
    const candidate = i === 0 ? clean : `${clean}${i + 1}`;
    const taken = await queryOne(`SELECT 1 FROM users WHERE lower(username) = $1`, [candidate]);
    if (!taken) return candidate;
  }
  return `${clean}.${crypto.randomBytes(3).toString('hex')}`;
}

/**
 * Map IdP claims to a local user: by `sub` first; otherwise link an existing,
 * not-yet-linked account with the same email or username; otherwise create one.
 */
async function provisionUser(claims: Record<string, unknown>): Promise<string> {
  const sub = String(claims.sub ?? '');
  if (!sub) throw new UnauthorizedError('Identity provider returned no subject');
  const email = typeof claims.email === 'string' ? claims.email.trim() : '';
  const preferred = typeof claims.preferred_username === 'string' ? claims.preferred_username.trim() : '';
  const name = typeof claims.name === 'string' && claims.name.trim() ? claims.name.trim() : preferred || email || sub;
  const role = roleFromGroups(groupsFrom(claims));

  let user = await queryOne<{ id: string; is_active: boolean }>(
    `SELECT id, is_active FROM users WHERE oidc_subject = $1`,
    [sub],
  );

  if (!user && (email || preferred)) {
    user = await queryOne<{ id: string; is_active: boolean }>(
      `SELECT id, is_active FROM users
       WHERE oidc_subject IS NULL
         AND (($1 <> '' AND lower(email) = lower($1)) OR ($2 <> '' AND lower(username) = lower($2)))
       ORDER BY (lower(email) = lower($1)) DESC
       LIMIT 1`,
      [email, preferred],
    );
    if (user) await query(`UPDATE users SET oidc_subject = $2, updated_at = now() WHERE id = $1`, [user.id, sub]);
  }

  if (!user) {
    if (!config.oidc.autoCreate) {
      throw new UnauthorizedError('No account exists for you yet — ask an administrator to create one');
    }
    const username = await uniqueUsername(preferred || email.split('@')[0] || sub);
    const emailFree = email
      ? !(await queryOne(`SELECT 1 FROM users WHERE lower(email) = lower($1)`, [email]))
      : false;
    // SSO accounts get an unusable random password: they can only sign in via the IdP.
    const unusableHash = await bcrypt.hash(crypto.randomBytes(32).toString('hex'), 10);
    user = await queryOne<{ id: string; is_active: boolean }>(
      `INSERT INTO users (username, full_name, email, password_hash, role_id, oidc_subject, auth_provider)
       VALUES ($1, $2, $3, $4, (SELECT id FROM roles WHERE code = $5), $6, 'oidc')
       RETURNING id, is_active`,
      [username, name, emailFree ? email : null, unusableHash, role ?? config.oidc.defaultRole, sub],
    );
    console.log(`[sso] created user '${username}' (${role ?? config.oidc.defaultRole})`);
  } else if (role) {
    // Groups in the IdP are the source of truth for roles once mapping is configured.
    await query(
      `UPDATE users SET role_id = (SELECT id FROM roles WHERE code = $2), updated_at = now()
       WHERE id = $1 AND role_id <> (SELECT id FROM roles WHERE code = $2)`,
      [user.id, role],
    );
  }

  if (!user!.is_active) throw new UnauthorizedError('Your account is disabled');
  return user!.id;
}

// --- Flow ---------------------------------------------------------------------------

export const oidcService = {
  /** Authorization URL plus the signed cookie value that must accompany it. */
  async beginLogin(): Promise<{ url: string; cookie: string }> {
    const client = await getClient();
    const state = generators.state();
    const nonce = generators.nonce();
    const verifier = generators.codeVerifier();
    const url = client.authorizationUrl({
      scope: config.oidc.scopes,
      state,
      nonce,
      code_challenge: generators.codeChallenge(verifier),
      code_challenge_method: 'S256',
    });
    const cookie = encodeState({ s: state, n: nonce, v: verifier, e: Math.floor(Date.now() / 1000) + STATE_TTL_SECONDS });
    return { url, cookie };
  },

  /** Complete the flow; returns a single-use hand-off code for the web app. */
  async finishLogin(callbackUrl: string, cookieValue: string | undefined): Promise<string> {
    const flow = decodeState(cookieValue);
    if (!flow) throw new UnauthorizedError('Sign-in session expired — please try again');
    const client = await getClient();
    const params = client.callbackParams(callbackUrl);
    if (params.error) throw new UnauthorizedError(`Sign-in was refused: ${params.error_description ?? params.error}`);

    const tokenSet = await client.callback(config.oidc.redirectUri, params, {
      state: flow.s,
      nonce: flow.n,
      code_verifier: flow.v,
    });
    const claims: Record<string, unknown> = { ...tokenSet.claims() };
    // Groups/email may only be in userinfo, depending on the IdP's scope mappings.
    if (tokenSet.access_token) {
      try {
        const info = await client.userinfo(tokenSet);
        if (info.sub === claims.sub) {
          for (const [k, v] of Object.entries(info)) if (claims[k] === undefined) claims[k] = v;
        }
      } catch {
        /* the ID token alone is enough */
      }
    }

    const userId = await provisionUser(claims);
    const code = crypto.randomBytes(32).toString('base64url');
    await query(`DELETE FROM auth_handoff_codes WHERE expires_at < now()`);
    await query(
      `INSERT INTO auth_handoff_codes (code_hash, user_id, expires_at)
       VALUES ($1, $2, now() + make_interval(secs => $3))`,
      [crypto.createHash('sha256').update(code).digest('hex'), userId, HANDOFF_TTL_SECONDS],
    );
    return code;
  },

  /** Redeem a hand-off code (single use). Returns the user id. */
  async redeem(code: string): Promise<string> {
    const row = await queryOne<{ user_id: string }>(
      `DELETE FROM auth_handoff_codes WHERE code_hash = $1 AND expires_at > now() RETURNING user_id`,
      [crypto.createHash('sha256').update(code).digest('hex')],
    );
    if (!row) throw new UnauthorizedError('Sign-in link expired — please try again');
    return row.user_id;
  },
};
