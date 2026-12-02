import type { Env } from "./env";
import { APP_CALLBACK, GMAIL_SCOPE } from "./env";
import { b64url, deriveKeys, pkceChallenge, pkceVerifier, randomBytes, signBlob, verifyBlob } from "./crypto";
import { HttpError, isEmail, normEmail, redirect } from "./http";
import { authUrl, exchangeCode, GoogleError, primaryUnread, profile, rememberAccessToken, watch } from "./gmail";
import { saveConnectedAccount } from "./accounts";
import { refreshBadges } from "./notify";

interface Ticket {
  e: string;
  d: string;
  x: number;
}
interface State extends Ticket {
  n: string;
}

/** Step 1 (authenticated): the app asks for a short-lived link it can open in ASWebAuthenticationSession,
 *  because that browser can't carry the device secret. */
export async function connectLink(env: Env, deviceId: string, body: { email?: unknown; label?: unknown }, now = Date.now()): Promise<{ url: string }> {
  if (!isEmail(body.email)) throw new HttpError(400, "bad_email");
  const email = normEmail(body.email);
  const label = typeof body.label === "string" ? body.label.slice(0, 60) : "";
  await env.DB.prepare(
    `INSERT INTO device_accounts (device_id, email, label, alerts, position) VALUES (?, ?, ?, 1, 99)
     ON CONFLICT(device_id, email) DO NOTHING`,
  )
    .bind(deviceId, email, label)
    .run();
  const ticket = await signBlob(await deriveKeys(env.TOKEN_KEY), "ticket", { e: email, d: deviceId, x: now + 10 * 60 * 1000 } satisfies Ticket);
  const q = new URLSearchParams({ email, device: deviceId, ticket });
  return { url: `${env.PUBLIC_URL}/connect?${q}` };
}

/** Step 2: GET /connect?email=&device=&ticket= sends the browser to Google's consent page. */
export async function connectStart(env: Env, url: URL, now = Date.now()): Promise<Response> {
  const email = normEmail(url.searchParams.get("email") ?? "");
  const device = url.searchParams.get("device") ?? "";
  const keys = await deriveKeys(env.TOKEN_KEY);
  const t = await verifyBlob<Ticket>(keys, "ticket", url.searchParams.get("ticket") ?? "", now);
  if (!t || t.e !== email || t.d !== device) throw new HttpError(403, "link_expired");
  const nonce = b64url(randomBytes(16));
  const state = await signBlob(keys, "state", { e: email, d: device, n: nonce, x: now + 15 * 60 * 1000 } satisfies State);
  const challenge = await pkceChallenge(await pkceVerifier(keys, nonce));
  return redirect(authUrl(env, { email, state, challenge }));
}

function back(email: string, error?: string): Response {
  const q = new URLSearchParams({ email });
  if (error) q.set("error", error);
  else q.set("ok", "1");
  return redirect(`${APP_CALLBACK}?${q}`);
}

/** Step 3: Google sends the browser back here. Store the refresh token, start watching, return to the app. */
export async function oauthCallback(env: Env, url: URL, ctx: ExecutionContext, now = Date.now()): Promise<Response> {
  const keys = await deriveKeys(env.TOKEN_KEY);
  const state = await verifyBlob<State>(keys, "state", url.searchParams.get("state") ?? "", now);
  if (!state) throw new HttpError(403, "state");
  if (url.searchParams.get("error")) return back(state.e, "denied");
  const code = url.searchParams.get("code");
  if (!code || code.length > 2048) return back(state.e, "no_code");

  const device = await env.DB.prepare("SELECT id FROM devices WHERE id = ?").bind(state.d).first();
  if (!device) return back(state.e, "unknown_device");

  try {
    const tokens = await exchangeCode(env, code, await pkceVerifier(keys, state.n));
    if (!tokens.refresh_token) return back(state.e, "no_refresh_token");
    if (!(tokens.scope ?? "").split(" ").includes(GMAIL_SCOPE)) return back(state.e, "scope");

    const me = await profile(tokens.access_token);
    if (normEmail(me.emailAddress) !== state.e) return back(state.e, "wrong_account");

    const w = await watch(tokens.access_token, env.GOOGLE_PUBSUB_TOPIC);
    const unread = await primaryUnread(tokens.access_token);
    rememberAccessToken(state.e, tokens.access_token, tokens.expires_in, now);
    await saveConnectedAccount(env, state.e, tokens.refresh_token, w.historyId, Number(w.expiration), unread, now);
  } catch (e) {
    // Google said no (bad code, topic permission missing...). Say so in the app, not as a JSON page in the sheet.
    if (e instanceof GoogleError) {
      console.warn("connect failed", e.status, e.code);
      return back(state.e, "failed");
    }
    throw e;
  }
  await env.DB.prepare(
    `INSERT INTO device_accounts (device_id, email, label, alerts, position) VALUES (?, ?, '', 1, 99)
     ON CONFLICT(device_id, email) DO NOTHING`,
  )
    .bind(state.d, state.e)
    .run();
  ctx.waitUntil(refreshBadges(env, state.e, now).catch(() => {}));
  return back(state.e);
}
