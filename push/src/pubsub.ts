import type { Env } from "./env";
import { fromB64, fromUtf8 } from "./crypto";
import { advanceHistory, getAccount, setUnread, tokenFor } from "./accounts";
import { candidatesFromHistory, alertPayload, isPrimaryUnreadInbox, senderName, summaryPayload, type Candidate } from "./filter";
import { GoogleError, historySince, messageMeta, primaryUnread, type MessageMeta } from "./gmail";
import { HttpError, isEmail, normEmail } from "./http";
import { badgeFor } from "./devices";
import { push, refreshBadges, setDeviceBadge, targetsFor } from "./notify";

export interface GmailNotification {
  emailAddress: string;
  historyId: string;
}

/** Pub/Sub push body: { message: { data: base64(JSON{emailAddress, historyId}), messageId }, subscription }. */
export function decodePushBody(body: unknown): GmailNotification {
  const data = (body as { message?: { data?: unknown } })?.message?.data;
  if (typeof data !== "string" || data.length > 4096) throw new HttpError(400, "bad_message");
  let parsed: { emailAddress?: unknown; historyId?: unknown };
  try {
    parsed = JSON.parse(fromUtf8(fromB64(data)));
  } catch {
    throw new HttpError(400, "bad_message");
  }
  const historyId = typeof parsed.historyId === "number" ? String(parsed.historyId) : parsed.historyId;
  if (!isEmail(parsed.emailAddress) || typeof historyId !== "string" || !/^\d{1,19}$/.test(historyId)) throw new HttpError(400, "bad_message");
  return { emailAddress: normEmail(parsed.emailAddress), historyId };
}

/** Most alerts sent one by one per notification; more than this becomes one summary. */
const MAX_SINGLE = 3;
/** Most messages looked at per notification (newest first). */
const MAX_LOOK = 20;

export interface ProcessResult {
  alerted: number;
  checked: number;
  unread: number | null;
  resynced?: boolean;
}

export async function processNotification(env: Env, n: GmailNotification, now = Date.now()): Promise<ProcessResult> {
  const acct = await getAccount(env, n.emailAddress);
  if (!acct || acct.status !== "ok") return { alerted: 0, checked: 0, unread: null };
  const token = await tokenFor(env, acct, now);
  if (!token) return { alerted: 0, checked: 0, unread: null };

  if (!acct.history_id) {
    await advanceHistory(env, acct.email, n.historyId);
    return { alerted: 0, checked: 0, unread: null };
  }

  let history;
  try {
    history = await historySince(token, acct.history_id);
  } catch (e) {
    if (e instanceof GoogleError && e.status === 404) {
      // Our start point is too old. Start over from now; nothing to alert for the gap.
      await env.DB.prepare("UPDATE accounts SET history_id = ? WHERE email = ?").bind(n.historyId, acct.email).run();
      const unread = await primaryUnread(token);
      await setUnread(env, acct.email, unread);
      await refreshBadges(env, acct.email, now);
      return { alerted: 0, checked: 0, unread, resynced: true };
    }
    throw e;
  }

  let candidates = candidatesFromHistory(history.history).slice(-MAX_LOOK);
  candidates = await unseen(env, acct.email, candidates);

  const fresh: MessageMeta[] = [];
  for (const c of candidates) {
    const m = await messageMeta(token, c.id);
    if (m && isPrimaryUnreadInbox(m.labelIds)) fresh.push(m);
  }
  const claimed = await claim(env, acct.email, fresh, now);

  await advanceHistory(env, acct.email, history.historyId ?? n.historyId);
  const unread = await primaryUnread(token);
  await setUnread(env, acct.email, unread);

  if (!claimed.length) {
    await refreshBadges(env, acct.email, now);
    return { alerted: 0, checked: candidates.length, unread };
  }

  for (const t of await targetsFor(env, acct.email)) {
    const badge = await badgeFor(env, t.id);
    if (!t.alerts) {
      if (badge !== t.badge && (await push(env, t, { payload: { aps: { badge } }, pushType: "alert", priority: 5 }, now))) await setDeviceBadge(env, t.id, badge);
      continue;
    }
    let ok = false;
    if (claimed.length > MAX_SINGLE) {
      ok = await push(env, t, { payload: summaryPayload(acct.email, t.label, claimed.length, badge), pushType: "alert", priority: 10 }, now);
    } else {
      for (const m of claimed) {
        const payload = alertPayload({
          email: acct.email,
          label: t.label,
          sender: senderName(m.from),
          subject: m.subject,
          threadId: m.threadId,
          messageId: m.id,
          badge,
        });
        ok = (await push(env, t, { payload, pushType: "alert", priority: 10, collapseId: m.id }, now)) || ok;
      }
    }
    if (ok) await setDeviceBadge(env, t.id, badge);
  }
  return { alerted: claimed.length, checked: candidates.length, unread };
}

async function unseen(env: Env, email: string, list: Candidate[]): Promise<Candidate[]> {
  if (!list.length) return list;
  const rows = await env.DB.prepare("SELECT message_id FROM seen WHERE email = ? AND message_id IN (SELECT value FROM json_each(?))")
    .bind(email, JSON.stringify(list.map((c) => c.id)))
    .all<{ message_id: string }>();
  const done = new Set((rows.results ?? []).map((r) => r.message_id));
  return list.filter((c) => !done.has(c.id));
}

/** INSERT OR IGNORE per message: only the request that inserts the row sends the alert. */
async function claim(env: Env, email: string, list: MessageMeta[], now: number): Promise<MessageMeta[]> {
  if (!list.length) return list;
  const results = await env.DB.batch(
    list.map((m) => env.DB.prepare("INSERT OR IGNORE INTO seen (email, message_id, at) VALUES (?, ?, ?)").bind(email, m.id, now)),
  );
  return list.filter((_, i) => (results[i]?.meta.changes ?? 0) > 0);
}
