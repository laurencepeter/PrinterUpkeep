import dotenv from 'dotenv';

dotenv.config();

function required(name: string, fallback?: string): string {
  const value = process.env[name] ?? fallback;
  if (value === undefined) {
    throw new Error(`Missing required environment variable: ${name}`);
  }
  return value;
}

function csv(value?: string): string[] {
  return (value ?? '').split(',').map((v) => v.trim()).filter(Boolean);
}

function withTrailingSlash(url: string): string {
  return url.endsWith('/') ? url : `${url}/`;
}

export const config = {
  env: process.env.NODE_ENV ?? 'development',
  port: parseInt(process.env.PORT ?? '8080', 10),

  db: {
    host: required('DB_HOST', 'localhost'),
    port: parseInt(process.env.DB_PORT ?? '5432', 10),
    database: required('DB_NAME', 'printerupkeep'),
    user: required('DB_USER', 'printerupkeep'),
    password: required('DB_PASSWORD', 'printerupkeep'),
    // All app objects live in a dedicated schema (isolated from Supabase's
    // public schema). Sanitised to a plain identifier since it's interpolated
    // into the connection's search_path.
    schema: (process.env.DB_SCHEMA ?? 'printerupkeep').replace(/[^a-zA-Z0-9_]/g, '') || 'printerupkeep',
    // ≤25 concurrent users; 10 pooled connections is generous headroom.
    maxConnections: parseInt(process.env.DB_POOL_SIZE ?? '10', 10),
  },

  auth: {
    jwtSecret: required('JWT_SECRET', 'change-me-in-production'),
    tokenTtl: process.env.JWT_TTL ?? '12h',
    // Username/password sign-in. Keep it on until SSO is confirmed working (it
    // is the break-glass way in if the identity provider is down).
    localLoginEnabled: (process.env.LOCAL_LOGIN_ENABLED ?? 'true').toLowerCase() !== 'false',
  },

  // Single sign-on via OpenID Connect (e.g. Authentik). Enabled when issuer +
  // client id + redirect URI are all set.
  oidc: {
    // Authentik: https://<authentik-host>/application/o/<app-slug>/
    issuer: process.env.OIDC_ISSUER ?? '',
    clientId: process.env.OIDC_CLIENT_ID ?? '',
    clientSecret: process.env.OIDC_CLIENT_SECRET ?? '',
    // Must match the Redirect URI registered in the IdP exactly, e.g.
    // https://<app-host>/api/auth/oidc/callback
    redirectUri: process.env.OIDC_REDIRECT_URI ?? '',
    scopes: process.env.OIDC_SCOPES ?? 'openid profile email',
    buttonLabel: process.env.OIDC_BUTTON_LABEL ?? 'Sign in with Authentik',
    // Claim holding the user's groups (Authentik's profile scope sends `groups`).
    groupsClaim: process.env.OIDC_GROUPS_CLAIM ?? 'groups',
    adminGroups: csv(process.env.OIDC_ADMIN_GROUPS),
    officerGroups: csv(process.env.OIDC_OFFICER_GROUPS),
    viewerGroups: csv(process.env.OIDC_VIEWER_GROUPS),
    defaultRole: (process.env.OIDC_DEFAULT_ROLE ?? 'viewer') as 'admin' | 'ict_officer' | 'viewer',
    // Create an account on first SSO sign-in (otherwise an admin must create it).
    autoCreate: (process.env.OIDC_AUTO_CREATE ?? 'true').toLowerCase() !== 'false',
  },

  // Public URL of the web app (with any path prefix, e.g. https://host/printerlogs/).
  // The SSO callback sends the browser back here.
  appBaseUrl: withTrailingSlash(process.env.APP_BASE_URL ?? '/'),

  uploads: {
    dir: process.env.UPLOAD_DIR ?? './uploads',
    maxFileSizeMb: parseInt(process.env.MAX_FILE_SIZE_MB ?? '20', 10),
  },

  // Where uploaded documents are stored. 'disk' keeps them on the local
  // UPLOAD_DIR volume (default); 'supabase' stores them in a Supabase Storage
  // bucket. When STORAGE_DRIVER is unset it auto-selects 'supabase' if a
  // SUPABASE_URL + service key are configured, else falls back to 'disk'.
  storage: {
    driver: (process.env.STORAGE_DRIVER as 'disk' | 'supabase' | undefined) ??
      (process.env.SUPABASE_URL && process.env.SUPABASE_SERVICE_KEY ? 'supabase' : 'disk'),
    supabase: {
      // Base URL of the Supabase (Kong) gateway, e.g. https://supabase.example.com
      url: (process.env.SUPABASE_URL ?? '').replace(/\/+$/, ''),
      // service_role key — required for the API to read/write Storage server-side.
      serviceKey: process.env.SUPABASE_SERVICE_KEY ?? '',
      bucket: process.env.SUPABASE_STORAGE_BUCKET ?? 'PrinterLogs',
    },
  },

  bootstrap: {
    adminUsername: process.env.ADMIN_USERNAME ?? 'admin',
    adminPassword: process.env.ADMIN_PASSWORD ?? 'ChangeMe123!',
    adminFullName: process.env.ADMIN_FULL_NAME ?? 'System Administrator',
  },
};
