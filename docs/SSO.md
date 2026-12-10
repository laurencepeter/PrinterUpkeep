# Single sign-on with Authentik (OIDC)

The API implements the OpenID Connect Authorization Code flow with PKCE. The
login screen shows **Sign in with Authentik** once SSO is configured; password
sign-in stays available until you turn it off.

## 1. Authentik

1. **Applications → Applications → Create with provider** (or create an
   *OAuth2/OpenID Provider* first, then an *Application* that uses it).
2. Provider settings:
   - **Client type:** Confidential
   - **Redirect URI** (strict): the app's public URL + `/api/auth/oidc/callback`,
     e.g. `https://apps.example.gov.tt/printerlogs/api/auth/oidc/callback`
   - **Signing key:** pick a certificate (e.g. the self-signed one) so ID tokens
     are signed with RS256.
   - **Scopes:** keep `openid`, `email`, `profile` (Authentik's default
     `profile` mapping includes the user's `groups`).
3. Note the **Client ID**, **Client Secret** and the **OpenID Configuration
   Issuer** (`https://<authentik-host>/application/o/<app-slug>/`).
4. Restrict who can use the app: bind a group or policy to the application in
   Authentik. Anyone Authentik lets through gets an account here.
5. Optional: create groups such as `printerupkeep-admins` and
   `printerupkeep-officers` for role mapping.

## 2. Coolify environment variables

| Variable | Example |
|---|---|
| `OIDC_ISSUER` | `https://auth.example.gov.tt/application/o/printerupkeep/` |
| `OIDC_CLIENT_ID` | from Authentik |
| `OIDC_CLIENT_SECRET` | from Authentik (secret — set it in Coolify, never in git) |
| `OIDC_REDIRECT_URI` | exactly the Redirect URI registered in Authentik |
| `APP_BASE_URL` | `https://apps.example.gov.tt/printerlogs/` (where the web app is served) |
| `OIDC_ADMIN_GROUPS` | `printerupkeep-admins` |
| `OIDC_OFFICER_GROUPS` | `printerupkeep-officers` |
| `OIDC_DEFAULT_ROLE` | `viewer` (users in none of the groups) |

Redeploy. The API must be able to reach Authentik over HTTPS (it fetches the
discovery document, keys and tokens server-side).

## 3. How accounts are matched

On each SSO sign-in the user is found by Authentik's subject (`sub`). The first
time, an existing account with the same **email** or **username** is linked;
otherwise a new account is created (`OIDC_AUTO_CREATE=false` to require an admin
to create accounts first). When any `OIDC_*_GROUPS` variable is set, the role is
updated from Authentik groups on every sign-in; otherwise roles are managed in
the app. Disabled accounts cannot sign in either way.

## 4. Going SSO-only

Once SSO works for an administrator, set `LOCAL_LOGIN_ENABLED=false` to hide and
refuse password sign-in. Set it back to `true` (and redeploy) as the break-glass
route if Authentik is unavailable.

## Security notes

- state, nonce and the PKCE verifier travel in a signed, HttpOnly, 10-minute
  cookie, so any API replica can complete the flow.
- The API token is never put in a URL: the callback hands the browser a
  single-use, 60-second code that the app exchanges for the token.
- The ID token's signature, issuer, audience and nonce are verified by
  `openid-client`.
