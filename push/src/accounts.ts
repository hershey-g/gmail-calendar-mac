import type { Env } from "./env";
import { decryptToken, deriveKeys, encryptToken } from "./crypto";
import { accessToken, forgetAccessToken, ReconnectNeeded } from "./gmail";
import { push, targetsFor } from "./notify";

export interface AccountRow {
  email: string;
  refresh_token: string;
  history_id: string | null;
  watch_expires: number | null;
  unread: number;
  status: string;
}

export async function getAccount(env: Env, email: string): Promise<AccountRow | null> {
  return env.DB.prepare("SELECT email, refresh_token, history_id, watch_expires, unread, status FROM accounts WHERE email = ?")
    .bind(email)
    .first<AccountRow>();
}

export async function saveConnectedAccount(
  env: Env,
  email: string,
  refreshToken: string,
  historyId: string,
  watchExpires: number,
  unread: number,
  now = Date.now(),
): Promise<void> {
  const sealed = await encryptToken(await deriveKeys(env.TOKEN_KEY), refreshToken, email);
  await env.DB.prepare(
    `INSERT INTO accounts (email, refresh_token, history_id, watch_expires, unread, status, updated_at)
     VALUES (?1, ?2, ?3, ?4, ?5, 'ok', ?6)
     ON CONFLICT(email) DO UPDATE SET refresh_token = ?2, history_id = ?3, watch_expires = ?4, unread = ?5, status = 'ok', updated_at = ?6`,
  )
    .bind(email, sealed, historyId, watchExpires, unread, now)
    .run();
}

/** An access token for the account, or null after marking it for reconnect. */
export async function tokenFor(env: Env, acct: AccountRow, now = Date.now()): Promise<string | null> {
  try {
    const refresh = await decryptToken(await deriveKeys(env.TOKEN_KEY), acct.refresh_token, acct.email);
    return await accessToken(env, acct.email, refresh, now);
  } catch (e) {
    if (e instanceof ReconnectNeeded) {
      await markReconnect(env, acct.email, now);
      return null;
    }
    throw e;
  }
}

/** Google revoked access (password change, removed in Google settings, or 6 months unused). Tell the phone once. */
export async function markReconnect(env: Env, email: string, now = Date.now()): Promise<void> {
  forgetAccessToken(email);
  const r = await env.DB.prepare("UPDATE accounts SET status = 'reconnect', updated_at = ? WHERE email = ? AND status = 'ok'").bind(now, email).run();
  if (!r.meta.changes) return;
  console.warn("account needs reconnect");
  for (const t of await targetsFor(env, email)) {
    await push(
      env,
      t,
      {
        payload: {
          aps: {
            alert: { title: "Alerts paused", subtitle: t.label || email, body: "Open Settings in Mailroom and tap Connect alerts." },
            sound: "default",
            "thread-id": email,
          },
          account: email,
          kind: "reconnect",
        },
        pushType: "alert",
        priority: 10,
      },
      now,
    );
  }
}

/** Moves the stored history id forward only (two notifications can race). */
export async function advanceHistory(env: Env, email: string, historyId: string | undefined): Promise<void> {
  if (!historyId || !/^\d{1,19}$/.test(historyId)) return;
  await env.DB.prepare(
    `UPDATE accounts SET history_id = ?1 WHERE email = ?2 AND (history_id IS NULL OR CAST(history_id AS INTEGER) < CAST(?1 AS INTEGER))`,
  )
    .bind(historyId, email)
    .run();
}

export async function setUnread(env: Env, email: string, unread: number): Promise<void> {
  await env.DB.prepare("UPDATE accounts SET unread = ? WHERE email = ?").bind(unread, email).run();
}
