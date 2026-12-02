import type { Env } from "./env";
import { decryptToken, deriveKeys } from "./crypto";
import { tokenFor, type AccountRow } from "./accounts";
import { accessToken, forgetAccessToken, stop, watch } from "./gmail";

const DAY = 24 * 60 * 60 * 1000;

/** Daily: renew every watch (Google drops them after 7 days), stop and forget accounts no device wants,
 *  delete devices APNs rejected a month ago, prune old rows. */
export async function daily(env: Env, now = Date.now()): Promise<{ renewed: number; dropped: number; failed: number }> {
  let renewed = 0;
  let dropped = 0;
  let failed = 0;

  dropped = await dropOrphans(env);

  const live = await env.DB.prepare(
    `SELECT email, refresh_token, history_id, watch_expires, unread, status FROM accounts WHERE status = 'ok'`,
  ).all<AccountRow>();
  for (const a of live.results ?? []) {
    try {
      const token = await tokenFor(env, a, now);
      if (!token) continue;
      const w = await watch(token, env.GOOGLE_PUBSUB_TOPIC);
      await env.DB.prepare("UPDATE accounts SET watch_expires = ?, history_id = COALESCE(history_id, ?), updated_at = ? WHERE email = ?")
        .bind(Number(w.expiration), w.historyId, now, a.email)
        .run();
      renewed++;
    } catch (e) {
      failed++;
      console.error("watch renew failed", e instanceof Error ? e.message.slice(0, 120) : "");
    }
  }

  await env.DB.batch([
    env.DB.prepare("DELETE FROM device_accounts WHERE device_id IN (SELECT id FROM devices WHERE dead_at IS NOT NULL AND dead_at < ?)").bind(now - 30 * DAY),
    env.DB.prepare("DELETE FROM devices WHERE dead_at IS NOT NULL AND dead_at < ?").bind(now - 30 * DAY),
    env.DB.prepare("DELETE FROM seen WHERE at < ?").bind(now - 14 * DAY),
    env.DB.prepare("DELETE FROM pair_codes WHERE expires_at < ?").bind(now),
    env.DB.prepare("DELETE FROM throttle WHERE reset_at < ?").bind(now),
  ]);
  return { renewed, dropped, failed };
}

/** Stops Gmail's watch (best effort) and deletes the stored token and history for an account. */
export async function dropAccount(env: Env, a: Pick<AccountRow, "email" | "refresh_token">): Promise<void> {
  try {
    const refresh = await decryptToken(await deriveKeys(env.TOKEN_KEY), a.refresh_token, a.email);
    await stop(await accessToken(env, a.email, refresh));
  } catch {
    /* revoked already, or Google is down; the watch lapses on its own within 7 days */
  }
  forgetAccessToken(a.email);
  await env.DB.batch([
    env.DB.prepare("DELETE FROM accounts WHERE email = ?").bind(a.email),
    env.DB.prepare("DELETE FROM seen WHERE email = ?").bind(a.email),
  ]);
}

/** Accounts no device lists any more. Returns how many were dropped. */
export async function dropOrphans(env: Env): Promise<number> {
  const orphans = await env.DB.prepare(
    `SELECT email, refresh_token FROM accounts a WHERE NOT EXISTS (SELECT 1 FROM device_accounts da WHERE da.email = a.email)`,
  ).all<Pick<AccountRow, "email" | "refresh_token">>();
  for (const o of orphans.results ?? []) await dropAccount(env, o);
  return orphans.results?.length ?? 0;
}
