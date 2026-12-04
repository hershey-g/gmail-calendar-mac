import type { Env } from "./env";
import { sendApns, type ApnsConfig, type ApnsMessage } from "./apns";
import { badgeFor } from "./devices";

export function apnsConfig(env: Env): ApnsConfig {
  return { keyP8: env.APNS_KEY_P8, keyId: env.APNS_KEY_ID, teamId: env.APNS_TEAM_ID, topic: env.APNS_TOPIC };
}

export interface Target {
  id: string;
  apns_token: string;
  apns_env: string | null;
  label: string;
  alerts: number;
  badge: number;
}

/** Live devices linked to this account (with or without alerts on). */
export async function targetsFor(env: Env, email: string): Promise<Target[]> {
  const rows = await env.DB.prepare(
    `SELECT d.id AS id, d.apns_token AS apns_token, d.apns_env AS apns_env, da.label AS label, da.alerts AS alerts, d.badge AS badge
     FROM device_accounts da JOIN devices d ON d.id = da.device_id
     WHERE da.email = ? AND d.apns_token IS NOT NULL AND d.dead_at IS NULL`,
  )
    .bind(email)
    .all<Target>();
  return rows.results ?? [];
}

/** Sends one push. A dead token is cleared right away (only if it hasn't been replaced meanwhile). */
export async function push(env: Env, t: Pick<Target, "id" | "apns_token" | "apns_env">, msg: ApnsMessage, now = Date.now()): Promise<boolean> {
  const r = await sendApns(apnsConfig(env), t.apns_env ?? env.APNS_ENV, t.apns_token, msg, now);
  if (r.ok) return true;
  console.warn("apns", r.status, r.reason);
  if (r.dead) {
    await env.DB.prepare("UPDATE devices SET apns_token = NULL, dead_at = ? WHERE id = ? AND apns_token = ?").bind(now, t.id, t.apns_token).run();
  }
  return false;
}

export async function setDeviceBadge(env: Env, deviceId: string, badge: number): Promise<void> {
  await env.DB.prepare("UPDATE devices SET badge = ? WHERE id = ?").bind(badge, deviceId).run();
}

/** Pushes a badge-only update to every device of this account whose total changed. */
export async function refreshBadges(env: Env, email: string, now = Date.now()): Promise<void> {
  for (const t of await targetsFor(env, email)) {
    const badge = await badgeFor(env, t.id);
    if (badge === t.badge) continue;
    if (await push(env, t, { payload: { aps: { badge } }, pushType: "alert", priority: 5 }, now)) await setDeviceBadge(env, t.id, badge);
  }
}
