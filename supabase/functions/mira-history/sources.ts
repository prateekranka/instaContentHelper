import { GRAPH, InstagramPermissionError } from "../_shared/instagram.ts";
import { historyVideoURL } from "./media-policy.ts";

export { starterHistoryHandles } from "./starter-niche-handles.ts";

export type HistoryInsights = {
  views: number | null;
  reach: number | null;
  shares: number | null;
  likes: number | null;
  saves: number | null;
  averageWatchMS: number | null;
  durationSeconds?: number | null;
  skipRate: number | null;
};

export type HistoryPost = {
  id: string;
  caption: string | null;
  type: string;
  timestamp: string;
  permalink: string | null;
  likeCount: number | null;
  commentCount: number | null;
  durationSeconds: number | null;
  insights: HistoryInsights | null;
};

export type NicheEvidence = {
  timestamp: string;
  views: number;
  likes: number | null;
  comments: number | null;
};

export type NicheReel = NicheEvidence & {
  mediaURL: string | null;
};

export type NicheAccount = {
  followers: number | null;
  reels: NicheReel[];
};

type GraphMedia = {
  id?: string;
  caption?: string;
  media_type?: string;
  media_product_type?: string;
  timestamp?: string;
  permalink?: string;
  like_count?: number;
  comments_count?: number;
  view_count?: number;
  media_url?: string;
};

type GraphPage<T> = {
  data?: T[];
  paging?: { next?: string; cursors?: { after?: string } };
};

type GraphInsight = {
  name?: string;
  values?: Array<{ value?: number }>;
  total_value?: { value?: number };
};

const dayMS = 86_400_000;
const commonMetrics = ["views", "reach", "shares", "likes", "saved"];
const reelMetrics = ["ig_reels_avg_watch_time", "reels_skip_rate"];

export class HistoryCursorExpired extends Error {}

class GraphError extends Error {
  constructor(
    readonly status: number,
    readonly code?: number,
    readonly subcode?: number,
  ) {
    super(`history_graph:${status}:${code ?? "unknown"}`);
  }

  get missingMedia(): boolean {
    return this.status === 404 || this.subcode === 33 || this.code === 9005;
  }

  get missingPermission(): boolean {
    return (this.code === undefined && this.status === 403) ||
      this.code === 3 || this.code === 10 ||
      (this.code !== undefined && this.code >= 200 && this.code < 300);
  }
}

async function graph<T>(
  path: string,
  token: string,
  query: Record<string, string>,
  outerSignal?: AbortSignal,
): Promise<T> {
  const url = new URL(`${GRAPH}/${path}`);
  url.search = new URLSearchParams(query).toString();
  const timeout = AbortSignal.timeout(8_000);
  const response = await fetch(url, {
    headers: { Authorization: `Bearer ${token}` },
    redirect: "error",
    signal: outerSignal ? AbortSignal.any([timeout, outerSignal]) : timeout,
  });
  if (!response.ok) {
    const body = await response.json().catch(() => null) as {
      error?: { code?: number; error_subcode?: number };
    } | null;
    if (
      body?.error?.code === 190 || body?.error?.code === 102 ||
      response.status === 401
    ) {
      throw new InstagramPermissionError("history_instagram_reconnect");
    }
    throw new GraphError(
      response.status,
      body?.error?.code,
      body?.error?.error_subcode,
    );
  }
  return await response.json() as T;
}

function edgePath(id: string, edge?: string): string {
  if (!/^\d+$/.test(id)) throw new Error("history_invalid_media_reference");
  return edge ? `${id}/${edge}` : id;
}

function nextCursor(page: GraphPage<unknown>): string | null {
  const next = page.paging?.next;
  if (!next) return null;
  if (page.paging?.cursors?.after) return page.paging.cursors.after;
  try {
    return new URL(next).searchParams.get("after");
  } catch {
    return null;
  }
}

function numberOrNull(value: unknown): number | null {
  return typeof value === "number" && Number.isFinite(value) && value >= 0
    ? value
    : null;
}

function postLink(value: string | undefined): string | null {
  if (!value) return null;
  try {
    const url = new URL(value);
    return url.protocol === "https:" &&
        ["instagram.com", "www.instagram.com"].includes(url.hostname) &&
        !url.username && !url.password && !url.port
      ? url.origin + url.pathname
      : null;
  } catch {
    return null;
  }
}

export async function fetchHistoryPosts(
  igUserID: string,
  token: string,
  after?: string | null,
  signal?: AbortSignal,
  window?: { sinceMS: number; untilMS: number },
): Promise<{ posts: HistoryPost[]; after: string | null }> {
  const query: Record<string, string> = {
    fields:
      "id,caption,media_type,media_product_type,timestamp,permalink,like_count,comments_count",
    limit: "50",
  };
  if (window) {
    query.since = String(Math.floor(window.sinceMS / 1000));
    query.until = String(Math.floor(window.untilMS / 1000));
  }
  if (after?.startsWith("time:")) {
    const params = new URLSearchParams(after.slice(5));
    const until = params.get("until");
    if (!until || !/^\d+$/.test(until)) {
      throw new HistoryCursorExpired("history_invalid_time_cursor");
    }
    query.until = until;
    const pagingToken = params.get("__paging_token");
    if (pagingToken) query.__paging_token = pagingToken;
  } else if (after) {
    query.after = after;
  }
  const page = await graph<GraphPage<GraphMedia>>(
    edgePath(igUserID, "media"),
    token,
    query,
    signal,
  ).catch((error) => {
    if (error instanceof GraphError && error.missingPermission) {
      throw new InstagramPermissionError("history_instagram_reconnect");
    }
    if (after && error instanceof GraphError && error.code === 100) {
      throw new HistoryCursorExpired("history_media_cursor_expired");
    }
    throw error;
  });
  let next = nextCursor(page);
  if (!next && page.paging?.next) {
    const params = new URL(page.paging.next).searchParams;
    const until = params.get("until");
    if (!until || !/^\d+$/.test(until)) {
      throw new HistoryCursorExpired("history_invalid_time_cursor");
    }
    if (!window || Number(until) >= Math.floor(window.sinceMS / 1000)) {
      const cursor = new URLSearchParams({ until });
      const pagingToken = params.get("__paging_token");
      if (pagingToken) cursor.set("__paging_token", pagingToken);
      next = `time:${cursor}`;
    }
  }
  if (next && next === after) {
    throw new HistoryCursorExpired("history_media_cursor_repeated");
  }
  const posts: HistoryPost[] = [];
  for (const item of page.data ?? []) {
    if (
      !item.id || !/^\d+$/.test(item.id) || !item.timestamp ||
      !Number.isFinite(Date.parse(item.timestamp))
    ) {
      continue;
    }
    const isReel = item.media_product_type === "REELS";
    posts.push({
      id: item.id,
      caption: item.caption ?? null,
      type: isReel ? "REELS" : item.media_type ?? "UNKNOWN",
      timestamp: item.timestamp,
      permalink: postLink(item.permalink),
      likeCount: numberOrNull(item.like_count),
      commentCount: numberOrNull(item.comments_count),
      durationSeconds: null,
      insights: null,
    });
  }
  return { posts, after: next };
}

export async function fetchHistoryMediaURL(
  mediaID: string,
  token: string,
  signal?: AbortSignal,
): Promise<string | null> {
  try {
    const item = await graph<GraphMedia>(edgePath(mediaID), token, {
      fields: "media_url",
    }, signal);
    return historyVideoURL(item.media_url);
  } catch (error) {
    if (
      error instanceof GraphError &&
      (error.missingPermission || error.missingMedia)
    ) {
      return null;
    }
    throw error;
  }
}

async function insightGroup(
  mediaID: string,
  token: string,
  metrics: string[],
  signal?: AbortSignal,
): Promise<GraphInsight[]> {
  try {
    const page = await graph<GraphPage<GraphInsight>>(
      edgePath(mediaID, "insights"),
      token,
      { metric: metrics.join(",") },
      signal,
    );
    return page.data ?? [];
  } catch (error) {
    if (!(error instanceof GraphError)) throw error;
    if (
      error.missingPermission || error.missingMedia
    ) return [];
    if (error.code !== 100) throw error;
    if (metrics.length === 1) return [];
    const middle = Math.ceil(metrics.length / 2);
    const first = await insightGroup(
      mediaID,
      token,
      metrics.slice(0, middle),
      signal,
    );
    const second = await insightGroup(
      mediaID,
      token,
      metrics.slice(middle),
      signal,
    );
    return [...first, ...second];
  }
}

async function movieHeaderDuration(
  url: string,
  signal: AbortSignal,
): Promise<number | null> {
  let fileSize: number | null = null;
  let parentEnd = Number.MAX_SAFE_INTEGER;
  let validator: string | null = null;
  let requests = 0;

  async function read(start: number, length: number): Promise<DataView | null> {
    const end = start + length - 1;
    if (++requests > 16 || end >= parentEnd) return null;
    const response = await fetch(url, {
      headers: {
        Range: `bytes=${start}-${end}`,
        "Accept-Encoding": "identity",
        ...(validator ? { "If-Range": validator } : {}),
      },
      redirect: "error",
      signal,
    });
    const range = /^bytes (\d+)-(\d+)\/(\d+)$/i.exec(
      response.headers.get("content-range") ?? "",
    );
    const size = Number(range?.[3]);
    const encoding = response.headers.get("content-encoding");
    if (
      !response.body || response.status !== 206 || !range ||
      Number(range[1]) !== start || Number(range[2]) !== end ||
      !Number.isSafeInteger(size) || size <= end ||
      (fileSize !== null && size !== fileSize) ||
      (encoding && encoding !== "identity")
    ) {
      await response.body?.cancel();
      return null;
    }
    fileSize = size;
    parentEnd = Math.min(parentEnd, size);
    const etag = response.headers.get("etag");
    validator ??= etag && !etag.startsWith("W/")
      ? etag
      : response.headers.get("last-modified");
    const reader = response.body.getReader();
    const data = new Uint8Array(length);
    let offset = 0;
    try {
      while (offset < length) {
        const { value, done } = await reader.read();
        if (done || value.length > length - offset) return null;
        data.set(value, offset);
        offset += value.length;
      }
      return new DataView(data.buffer);
    } finally {
      await reader.cancel();
    }
  }

  let inMovie = false;
  let position = 0;
  while (position + 8 <= parentEnd) {
    const header = await read(position, 8);
    if (!header) return null;
    const type = String.fromCharCode(...new Uint8Array(header.buffer, 4, 4));
    let length = header.getUint32(0);
    let payload = position + 8;
    if (length === 1) {
      const extended = await read(payload, 8);
      if (!extended) return null;
      length = Number(extended.getBigUint64(0));
      payload += 8;
    } else if (!length) {
      length = parentEnd - position;
    }
    const end = position + length;
    if (!Number.isSafeInteger(end) || end > parentEnd || end < payload) {
      return null;
    }
    if (!inMovie && type === "moov") {
      inMovie = true;
      parentEnd = end;
      position = payload;
    } else if (inMovie && type === "mvhd") {
      const count = Math.min(end - payload, 32);
      if (count < 20) return null;
      const fields = await read(payload, count);
      if (!fields) return null;
      const version = fields.getUint8(0);
      if (version > 1 || (version === 1 && count < 32)) return null;
      const scale = fields.getUint32(version === 1 ? 20 : 12);
      const ticks = version === 1
        ? Number(fields.getBigUint64(24))
        : fields.getUint32(16);
      return scale && ticks > 0 && Number.isSafeInteger(ticks) &&
          (version !== 0 || ticks !== 0xffffffff)
        ? ticks / scale
        : null;
    } else {
      position = end;
    }
  }
  return null;
}

export async function fetchHistoryInsights(
  post: HistoryPost,
  token: string,
  signal?: AbortSignal,
): Promise<HistoryInsights> {
  const metrics = post.type === "REELS"
    ? [...commonMetrics, ...reelMetrics]
    : commonMetrics;
  const entries = await insightGroup(post.id, token, metrics, signal);
  const values = new Map(entries.map((entry) => [
    entry.name,
    numberOrNull(entry.total_value?.value ?? entry.values?.at(-1)?.value),
  ]));
  const averageWatchMS = values.get("ig_reels_avg_watch_time") ?? null;
  let durationSeconds = post.durationSeconds;
  if (
    post.type === "REELS" && averageWatchMS !== null && !durationSeconds &&
    Date.parse(post.timestamp) <= Date.now() - 7 * dayMS
  ) {
    const link = await fetchHistoryMediaURL(post.id, token, signal);
    if (link) {
      const deadline = AbortSignal.timeout(6_000);
      durationSeconds = await movieHeaderDuration(
        link,
        signal ? AbortSignal.any([signal, deadline]) : deadline,
      )
        .catch(() => {
          signal?.throwIfAborted();
          return null;
        });
    }
  }
  return {
    views: values.get("views") ?? null,
    reach: values.get("reach") ?? null,
    shares: values.get("shares") ?? null,
    likes: values.get("likes") ?? post.likeCount,
    saves: values.get("saved") ?? null,
    averageWatchMS,
    durationSeconds,
    skipRate: values.get("reels_skip_rate") ?? null,
  };
}

export async function fetchHistoryComments(
  mediaID: string,
  token: string,
  after?: string | null,
  signal?: AbortSignal,
): Promise<{ texts: string[]; after: string | null; missing: boolean }> {
  try {
    const query: Record<string, string> = { fields: "text", limit: "50" };
    if (after) query.after = after;
    const comments = await graph<GraphPage<{ text?: string }>>(
      edgePath(mediaID, "comments"),
      token,
      query,
      signal,
    );
    const texts = (comments.data ?? []).flatMap(({ text }) => {
      const clean = text?.replace(/\b[\w.+-]+@[\w.-]+\.[a-z]{2,}\b/gi, "")
        .replace(/@[a-z0-9_.]+/gi, "").trim();
      return clean ? [clean] : [];
    });
    return { texts, after: nextCursor(comments), missing: false };
  } catch (error) {
    if (
      error instanceof GraphError &&
      (error.missingPermission || error.missingMedia)
    ) {
      return { texts: [], after: null, missing: error.missingPermission };
    }
    throw error;
  }
}

function median(values: number[]): number | null {
  if (!values.length) return null;
  const sorted = values.toSorted((a, b) => a - b);
  const middle = Math.floor(sorted.length / 2);
  return sorted.length % 2
    ? sorted[middle]
    : (sorted[middle - 1] + sorted[middle]) / 2;
}

function ratio(
  numerator: number | null | undefined,
  denominator: number | null | undefined,
): number | null {
  return numerator != null && denominator != null && denominator > 0
    ? numerator / denominator
    : null;
}

function relativeToMedian(
  value: number | null,
  baseline: number | null,
): number {
  if (value == null || baseline == null) return 0;
  return baseline > 0 ? value / baseline - 1 : value;
}

export function rankHistoryReels(
  posts: readonly HistoryPost[],
  nowMS = Date.now(),
): {
  top: HistoryPost[];
  bottom: HistoryPost[];
} {
  const ranked = posts.filter((post) =>
    post.type === "REELS" && Date.parse(post.timestamp) <= nowMS - 7 * dayMS
  ).map((post) => ({
    post,
    watch: ratio(
      post.insights?.averageWatchMS,
      (post.durationSeconds ?? post.insights?.durationSeconds ?? 0) * 1000,
    ),
    shares: ratio(post.insights?.shares, post.insights?.reach),
    likes: ratio(post.insights?.likes ?? post.likeCount, post.insights?.reach),
  }));
  const watchMedian = median(
    ranked.flatMap(({ watch }) => watch == null ? [] : [watch]),
  );
  const shareMedian = median(
    ranked.flatMap(({ shares }) => shares == null ? [] : [shares]),
  );
  const likeMedian = median(
    ranked.flatMap(({ likes }) => likes == null ? [] : [likes]),
  );
  const ordered = ranked.map(({ post, watch, shares, likes }) => ({
    post,
    watch: relativeToMedian(watch, watchMedian),
    shares: relativeToMedian(shares, shareMedian),
    likes: relativeToMedian(likes, likeMedian),
    score: relativeToMedian(watch, watchMedian) * 0.45 +
      relativeToMedian(shares, shareMedian) * 0.35 +
      relativeToMedian(likes, likeMedian) * 0.20,
  })).sort((a, b) =>
    b.score - a.score ||
    (b.post.insights?.saves ?? -1) - (a.post.insights?.saves ?? -1) ||
    (b.post.commentCount ?? -1) - (a.post.commentCount ?? -1) ||
    a.post.id.localeCompare(b.post.id)
  );
  return {
    top: ordered.slice(0, 10).map(({ post }) => post),
    bottom: ordered.slice(-10).reverse().map(({ post }) => post),
  };
}

export function normalizeHistoryHandle(value: string): string | null {
  const handle = value.trim().replace(/^@/, "").toLowerCase();
  return /^[a-z0-9_.]{1,30}$/.test(handle) ? handle : null;
}

type NicheDiscovery = {
  business_discovery?: {
    followers_count?: number;
    media?: GraphPage<GraphMedia>;
  };
};

async function nichePage(
  igUserID: string,
  token: string,
  handle: string,
  after: string | null,
  includeVideo: boolean,
  signal?: AbortSignal,
): Promise<NicheDiscovery> {
  const edge = after ? `media.limit(50).after(${after})` : "media.limit(50)";
  const video = includeVideo ? ",media_url" : "";
  const fields =
    `followers_count,${edge}{media_product_type,timestamp,view_count,like_count,comments_count${video}}`;
  return await graph<NicheDiscovery>(edgePath(igUserID), token, {
    fields: `business_discovery.username(${handle}){${fields}}`,
  }, signal);
}

export async function fetchNicheAccount(
  igUserID: string,
  token: string,
  candidate: string,
  signal?: AbortSignal,
  mediaTimestamp?: string,
): Promise<NicheAccount | null> {
  const handle = normalizeHistoryHandle(candidate);
  if (!handle) return null;
  let after: string | null = null;
  let includeVideo = mediaTimestamp !== undefined;
  let followers: number | null = null;
  const reels: NicheReel[] = [];
  for (let pageIndex = 0; pageIndex < 3; pageIndex++) {
    let response: NicheDiscovery;
    try {
      response = await nichePage(
        igUserID,
        token,
        handle,
        after,
        includeVideo,
        signal,
      ).catch((error) => {
        if (includeVideo && error instanceof GraphError && error.code === 100) {
          includeVideo = false;
          return nichePage(igUserID, token, handle, after, false, signal);
        }
        throw error;
      });
    } catch (error) {
      if (
        error instanceof GraphError &&
        (error.missingPermission || error.code === 100 || error.status === 404)
      ) {
        return pageIndex === 0 ? null : { followers, reels };
      }
      throw error;
    }
    const account = response.business_discovery;
    if (!account) return pageIndex === 0 ? null : { followers, reels };
    followers = numberOrNull(account.followers_count) ?? followers;
    for (const item of account.media?.data ?? []) {
      const views = numberOrNull(item.view_count);
      if (
        (item.media_product_type && item.media_product_type !== "REELS") ||
        !item.timestamp || !Number.isFinite(Date.parse(item.timestamp)) ||
        views == null
      ) {
        continue;
      }
      reels.push({
        timestamp: item.timestamp,
        views,
        likes: numberOrNull(item.like_count),
        comments: numberOrNull(item.comments_count),
        mediaURL: item.timestamp === mediaTimestamp
          ? historyVideoURL(item.media_url)
          : null,
      });
    }
    if (
      mediaTimestamp &&
      reels.some(({ timestamp }) => timestamp === mediaTimestamp)
    ) {
      break;
    }
    const cursor = account.media ? nextCursor(account.media) : null;
    if (
      !cursor || cursor === after || !/^[a-z0-9_+/=-]{1,512}$/i.test(cursor)
    ) break;
    after = cursor;
  }
  return { followers, reels };
}

function recentReels(account: NicheAccount, nowMS: number): NicheReel[] {
  return account.reels.filter(({ timestamp }) => {
    const time = Date.parse(timestamp);
    return time >= nowMS - 14 * dayMS && time <= nowMS;
  });
}

export function scoreNicheAccount(
  account: NicheAccount,
  nowMS = Date.now(),
): { score: number; likesPerView: number } | null {
  const recent = recentReels(account, nowMS);
  const recentViews = median(recent.map(({ views }) => views));
  const usualViews = median(
    account.reels.filter(({ timestamp }) =>
      Date.parse(timestamp) < nowMS - 14 * dayMS
    ).map(({ views }) => views),
  );
  const againstFollowers = ratio(recentViews, account.followers);
  const againstUsual = ratio(recentViews, usualViews === 0 ? 1 : usualViews);
  if (againstFollowers == null || againstUsual == null) return null;
  const likeViews = recent.filter(({ likes }) => likes != null);
  return {
    score: Math.sqrt(againstFollowers * againstUsual),
    likesPerView: ratio(
      likeViews.reduce((total, { likes }) => total + (likes ?? 0), 0),
      likeViews.reduce((total, { views }) => total + views, 0),
    ) ?? -1,
  };
}

export function topNicheAccountReels(
  account: NicheAccount,
  nowMS = Date.now(),
): NicheReel[] {
  const recent = recentReels(account, nowMS);
  const counts = new Map<string, number>();
  for (const { timestamp } of recent) {
    counts.set(timestamp, (counts.get(timestamp) ?? 0) + 1);
  }
  return recent.filter(({ timestamp }) => counts.get(timestamp) === 1).sort((
    a,
    b,
  ) =>
    b.views - a.views ||
    (ratio(b.likes, b.views) ?? -1) - (ratio(a.likes, a.views) ?? -1) ||
    Date.parse(b.timestamp) - Date.parse(a.timestamp)
  ).slice(0, 5);
}
