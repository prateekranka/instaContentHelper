// Instagram API with Unified login (Facebook Login for Business) — OAuth +
// account insights. The creator logs in with Instagram or Facebook and shares
// their Instagram professional account; no Facebook Page is needed. Older
// user-token configurations still work through the Page-linked lookup.
//
// This module isolates all Instagram I/O behind thin fetch wrappers and keeps the
// display/aggregation logic as pure functions (formatting, deltas, nudge, state
// mapping) so it can be unit-tested without network or a database.

// MARK: - Types

export type InstagramTokens = {
  igUserID: string;
  accessToken: string;
  expiresAt: string | null; // ISO
  username: string | null;
  accountType: InstagramAccountType;
};

export type InstagramAccountType =
  | "business"
  | "media_creator"
  | "personal"
  | "unknown";

export type AccountSnapshot = {
  followersCount: number | null;
  reach7d: number | null;
  saves7d: number | null;
  topPosts?: PostInsight[];
};

type PostInsight = {
  caption: string;
  postType?: "reel" | "carousel" | "photo";
  likes?: number;
  comments?: number;
  saves?: number;
};

type InsightsSnapshotDTO = {
  followers?: number;
  reach7d?: number;
  saves7d?: number;
  topPosts?: PostInsight[];
};

export type InsightMetricDTO = {
  id: string;
  label: string;
  value: string;
  delta: string | null;
};

export type InsightsState =
  | "not_connected"
  | "connected_personal"
  | "permission_needed"
  | "no_data"
  | "ready";

export type InsightsReportDTO = {
  connected: boolean;
  account_type: InstagramAccountType | null;
  source: "api" | "sample" | "manual";
  state: InsightsState;
  username: string | null;
  metrics: InsightMetricDTO[] | null;
  detail: InsightMetricDTO[] | null;
  nudge: string | null;
  fetched_at: string | null;
  data_quality: string | null;
  snapshots?: InsightsSnapshotDTO[];
};

// MARK: - Pure helpers (unit-tested)

/** Professional (business/creator) accounts can return insights; personal cannot. */
export function isProfessional(accountType: InstagramAccountType): boolean {
  return accountType === "business" || accountType === "media_creator";
}

export function formatCount(value: number | null): string | null {
  if (value === null || !Number.isFinite(value)) return null;
  return new Intl.NumberFormat("en-US").format(Math.round(value));
}

/**
 * Week-over-week delta copy. Followers reads as an absolute change
 * ("+38 this week"); rate metrics read as a percentage ("up 22%").
 * Returns null when there is no prior snapshot to compare against.
 */
export function formatDelta(
  current: number | null,
  previous: number | null,
  kind: "absolute" | "percent",
): string | null {
  if (current === null || previous === null) return null;
  if (!Number.isFinite(current) || !Number.isFinite(previous)) return null;

  if (kind === "absolute") {
    const diff = Math.round(current - previous);
    if (diff === 0) return "no change this week";
    const sign = diff > 0 ? "+" : "−";
    return `${sign}${Math.abs(diff)} this week`;
  }

  if (previous === 0) return null;
  const pct = Math.round(((current - previous) / previous) * 100);
  if (pct === 0) return "no change";
  return pct > 0 ? `up ${pct}%` : `down ${Math.abs(pct)}%`;
}

/** One rule-based "what's working" nudge from the latest vs previous snapshot. */
export function deriveNudge(
  current: AccountSnapshot,
  previous: AccountSnapshot | null,
): string | null {
  if (!previous) return null;
  const candidates: Array<{ label: string; pct: number }> = [];
  const rate = (c: number | null, p: number | null) =>
    c !== null && p !== null && p > 0 ? ((c - p) / p) * 100 : null;

  const reachPct = rate(current.reach7d, previous.reach7d);
  const savesPct = rate(current.saves7d, previous.saves7d);
  if (reachPct !== null) candidates.push({ label: "reach", pct: reachPct });
  if (savesPct !== null) candidates.push({ label: "saves", pct: savesPct });

  const best = candidates.sort((a, b) => b.pct - a.pct)[0];
  if (!best || best.pct < 5) return null;

  if (best.label === "saves") {
    return `Saves are up ${Math.round(best.pct)}% — your audience is bookmarking this to come back to. Make more like it.`;
  }
  return `Reach is up ${Math.round(best.pct)}% this week — whatever you changed is working. Keep it going.`;
}

export function buildReadyReport(
  current: AccountSnapshot,
  previous: AccountSnapshot | null,
  options: {
    username: string | null;
    accountType: InstagramAccountType;
    source: "api" | "sample" | "manual";
    fetchedAt: string;
    dataQuality: string;
  },
): InsightsReportDTO {
  const headline: InsightMetricDTO[] = [];
  const followers = formatCount(current.followersCount);
  if (followers !== null) {
    headline.push({
      id: "followers",
      label: "Followers",
      value: followers,
      delta: formatDelta(current.followersCount, previous?.followersCount ?? null, "absolute"),
    });
  }
  const reach = formatCount(current.reach7d);
  if (reach !== null) {
    headline.push({
      id: "reach",
      label: "Reach",
      value: reach,
      delta: formatDelta(current.reach7d, previous?.reach7d ?? null, "percent"),
    });
  }
  const saves = formatCount(current.saves7d);
  if (saves !== null) {
    headline.push({
      id: "saves",
      label: "Saves",
      value: saves,
      delta: formatDelta(current.saves7d, previous?.saves7d ?? null, "percent"),
    });
  }

  return {
    connected: true,
    account_type: options.accountType,
    source: options.source,
    state: "ready",
    username: options.username,
    metrics: headline,
    detail: [],
    nudge: deriveNudge(current, previous),
    fetched_at: options.fetchedAt,
    data_quality: options.dataQuality,
    snapshots: (previous ? [previous, current] : [current]).map((snapshot) => ({
      followers: snapshot.followersCount ?? undefined,
      reach7d: snapshot.reach7d ?? undefined,
      saves7d: snapshot.saves7d ?? undefined,
      topPosts: snapshot.topPosts,
    })),
  };
}

export function hasAnyMetric(snapshot: AccountSnapshot): boolean {
  return snapshot.followersCount !== null ||
    snapshot.reach7d !== null ||
    snapshot.saves7d !== null;
}

/** Picks the first Facebook Page that has a linked Instagram professional account. */
export function pickInstagramAccount(
  pages: Array<{ instagram_business_account?: { id?: string; username?: string } }>,
): { igUserID: string; username: string | null } | null {
  for (const page of pages) {
    const account = page.instagram_business_account;
    if (account?.id) return { igUserID: account.id, username: account.username ?? null };
  }
  return null;
}

// MARK: - Graph API I/O (thin wrappers; not unit-tested)

export const GRAPH = `https://graph.facebook.com/${Deno.env.get("INSTAGRAM_GRAPH_VERSION") ?? "v24.0"}`;

export class InstagramPermissionError extends Error {}

/** The Facebook user has no Page with a linked Instagram professional account. */
export class InstagramAccountNotLinkedError extends Error {}

export async function exchangeCodeForTokens(args: {
  code: string;
  appID: string;
  appSecret: string;
  redirectURI: string;
}): Promise<InstagramTokens> {
  const tokenURL = new URL(`${GRAPH}/oauth/access_token`);
  tokenURL.searchParams.set("client_id", args.appID);
  tokenURL.searchParams.set("client_secret", args.appSecret);
  tokenURL.searchParams.set("redirect_uri", args.redirectURI);
  tokenURL.searchParams.set("code", args.code);
  const tokenRes = await fetch(tokenURL);
  if (!tokenRes.ok) {
    throw new Error(`facebook_code_exchange_failed:${tokenRes.status}`);
  }
  const tokenJSON = await tokenRes.json() as { access_token?: string; expires_in?: number };
  if (!tokenJSON.access_token) {
    throw new Error("facebook_code_exchange_missing_token");
  }

  // Unified login (system-user access token configuration): the creator logs in
  // with Instagram or Facebook and shares their Instagram account directly. No
  // Facebook Page is involved and the token lifetime comes from the configuration.
  const assigned = await fetchAssignedInstagramAccount(tokenJSON.access_token);
  if (assigned) {
    return {
      igUserID: assigned.igUserID,
      accessToken: tokenJSON.access_token,
      expiresAt: expiryFrom(tokenJSON.expires_in),
      username: assigned.username,
      accountType: "business",
    };
  }

  // User access token configuration: the Instagram account is reached through
  // the Facebook Page it is linked to. Exchange for a long-lived (~60d) token.
  const longURL = new URL(`${GRAPH}/oauth/access_token`);
  longURL.searchParams.set("grant_type", "fb_exchange_token");
  longURL.searchParams.set("client_id", args.appID);
  longURL.searchParams.set("client_secret", args.appSecret);
  longURL.searchParams.set("fb_exchange_token", tokenJSON.access_token);
  const longRes = await fetch(longURL);
  const longJSON = longRes.ok
    ? await longRes.json() as { access_token?: string; expires_in?: number }
    : {};
  const accessToken = longJSON.access_token ?? tokenJSON.access_token;

  const account = await fetchLinkedInstagramAccount(accessToken);
  if (!account) throw new InstagramAccountNotLinkedError();

  return {
    igUserID: account.igUserID,
    accessToken,
    expiresAt: expiryFrom(longJSON.expires_in ?? tokenJSON.expires_in),
    username: account.username,
    accountType: "business",
  };
}

function expiryFrom(expiresIn: number | undefined): string | null {
  return expiresIn ? new Date(Date.now() + expiresIn * 1000).toISOString() : null;
}

/** Instagram accounts the creator shared with the app during Unified login. */
async function fetchAssignedInstagramAccount(
  accessToken: string,
): Promise<{ igUserID: string; username: string | null } | null> {
  const url = new URL(`${GRAPH}/me/assigned_instagram_accounts`);
  url.searchParams.set("fields", "id,username");
  url.searchParams.set("access_token", accessToken);
  const res = await fetch(url);
  if (!res.ok) return null;
  const json = await res.json() as { data?: Array<{ id?: string; username?: string }> };
  const account = json.data?.find((entry) => entry.id);
  return account?.id ? { igUserID: account.id, username: account.username ?? null } : null;
}

async function fetchLinkedInstagramAccount(
  accessToken: string,
): Promise<{ igUserID: string; username: string | null } | null> {
  const url = new URL(`${GRAPH}/me/accounts`);
  url.searchParams.set("fields", "id,instagram_business_account{id,username}");
  url.searchParams.set("limit", "100");
  url.searchParams.set("access_token", accessToken);
  const res = await fetch(url);
  await throwIfPermission(res);
  if (!res.ok) throw new Error(`facebook_pages_lookup_failed:${res.status}`);
  const json = await res.json() as {
    data?: Array<{ instagram_business_account?: { id?: string; username?: string } }>;
  };
  return pickInstagramAccount(json.data ?? []);
}

/** Fetch followers + 7-day reach (+ best-effort 7-day saves). */
export async function fetchAccountSnapshot(
  igUserID: string,
  accessToken: string,
): Promise<AccountSnapshot> {
  const [followersCount, reach7d, saves7d, topPosts] = await Promise.all([
    fetchFollowers(igUserID, accessToken),
    fetchReach7d(igUserID, accessToken),
    fetchRecentSaves(igUserID, accessToken).catch(() => null),
    fetchLatestPosts(igUserID, accessToken).catch(() => undefined),
  ]);
  return { followersCount, reach7d, saves7d, topPosts };
}

async function fetchFollowers(igUserID: string, accessToken: string): Promise<number | null> {
  const url = new URL(`${GRAPH}/${igUserID}`);
  url.searchParams.set("fields", "followers_count");
  url.searchParams.set("access_token", accessToken);
  const res = await fetch(url, { signal: AbortSignal.timeout(10_000) });
  await throwIfPermission(res);
  if (!res.ok) return null;
  const json = await res.json() as { followers_count?: number };
  return json.followers_count ?? null;
}

async function fetchReach7d(igUserID: string, accessToken: string): Promise<number | null> {
  const url = new URL(`${GRAPH}/${igUserID}/insights`);
  url.searchParams.set("metric", "reach");
  url.searchParams.set("period", "day");
  url.searchParams.set("metric_type", "total_value");
  const now = Math.floor(Date.now() / 1000);
  url.searchParams.set("since", String(now - 7 * 24 * 60 * 60));
  url.searchParams.set("until", String(now));
  url.searchParams.set("access_token", accessToken);
  const res = await fetch(url, { signal: AbortSignal.timeout(10_000) });
  await throwIfPermission(res);
  if (!res.ok) return null;
  const json = await res.json() as {
    data?: Array<{ total_value?: { value?: number }; values?: Array<{ value?: number }> }>;
  };
  const entry = json.data?.[0];
  if (entry?.total_value?.value !== undefined) return entry.total_value.value;
  if (entry?.values) return entry.values.reduce((sum, v) => sum + (v.value ?? 0), 0);
  return null;
}

/** Account-level "saves" does not exist; sum per-media `saved` over the last 7 days. */
async function fetchRecentSaves(igUserID: string, accessToken: string): Promise<number | null> {
  const since = Math.floor(Date.now() / 1000) - 7 * 24 * 60 * 60;
  const url = new URL(`${GRAPH}/${igUserID}/media`);
  url.searchParams.set("fields", "timestamp,insights.metric(saved)");
  url.searchParams.set("since", String(since));
  url.searchParams.set("access_token", accessToken);
  const rows = await fetchMediaRows(url);
  if (!rows) return null;
  let saves7d: number | null = null;
  for (const media of rows) {
    const values = media.insights?.data?.[0]?.values;
    if (values) saves7d = (saves7d ?? 0) + values.reduce((sum, entry) => sum + (entry.value ?? 0), 0);
  }
  return saves7d;
}

async function fetchLatestPosts(igUserID: string, accessToken: string): Promise<PostInsight[] | undefined> {
  const url = new URL(`${GRAPH}/${igUserID}/media`);
  const baseFields = "caption,like_count,comments_count";
  const typedFields = `${baseFields},media_type,media_product_type`;
  url.searchParams.set("fields", `${typedFields},insights.metric(saved)`);
  url.searchParams.set("limit", "10");
  url.searchParams.set("access_token", accessToken);
  const rows = await fetchMediaRows(url, [typedFields, `${baseFields},insights.metric(saved)`, baseFields]);
  if (!rows) return undefined;
  const topPosts: PostInsight[] = [];
  for (const media of rows.slice(0, 10)) {
    const postSaves = (media.insights?.data?.[0]?.values ?? []).flatMap(({ value }) => validCount(value) ? [value] : []);
    const saves = postSaves.length ? postSaves.reduce((sum, value) => sum + value, 0) : undefined;
    const caption = media.caption?.trim();
    const likes = validCount(media.like_count) ? media.like_count : undefined;
    const comments = validCount(media.comments_count) ? media.comments_count : undefined;
    if (caption && (saves !== undefined || likes !== undefined || comments !== undefined)) {
      topPosts.push({ caption, postType: classifyPost(media), likes, comments, saves });
    }
  }
  topPosts.sort((a, b) => (b.saves ?? -1) - (a.saves ?? -1) ||
    (b.likes ?? -1) - (a.likes ?? -1) || (b.comments ?? -1) - (a.comments ?? -1));
  return topPosts.slice(0, 5);
}

type MediaRow = {
  caption?: string;
  media_type?: string;
  media_product_type?: string;
  like_count?: number;
  comments_count?: number;
  insights?: { data?: Array<{ values?: Array<{ value?: number }> }> };
};

function classifyPost(media: MediaRow): PostInsight["postType"] {
  if (media.media_product_type === "REELS") return "reel";
  if (media.media_type === "CAROUSEL_ALBUM") return "carousel";
  if (media.media_type === "IMAGE") return "photo";
  return undefined;
}

async function fetchMediaRows(url: URL, fallbackFields: string[] = []): Promise<MediaRow[] | null> {
  let res = await fetch(url, { signal: AbortSignal.timeout(10_000) });
  for (const fields of fallbackFields) {
    if (res.status !== 400) break;
    url.searchParams.set("fields", fields);
    res = await fetch(url, { signal: AbortSignal.timeout(10_000) });
  }
  if (!res.ok) return null;
  const json = await res.json() as { data?: MediaRow[] };
  return json.data ?? null;
}

function validCount(value: number | undefined): value is number {
  return value !== undefined && Number.isSafeInteger(value) && value >= 0;
}

async function throwIfPermission(res: Response): Promise<void> {
  if (res.status === 403 || res.status === 400) {
    const text = await res.clone().text();
    if (/permission|OAuthException|insufficient/i.test(text)) {
      throw new InstagramPermissionError(text.slice(0, 200));
    }
  }
}
