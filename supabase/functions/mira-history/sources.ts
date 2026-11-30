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
  mediaURL: string | null;
  coverURL: string | null;
  durationSeconds: number | null;
  insights: HistoryInsights | null;
};

export type NicheReel = {
  timestamp: string;
  views: number;
  likes: number | null;
  comments: number | null;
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
  thumbnail_url?: string;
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

  get missingPermission(): boolean {
    return this.status === 403 || this.code === 3 || this.code === 10 ||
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
    if (body?.error?.code === 190 || response.status === 401) {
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
): Promise<{ posts: HistoryPost[]; after: string | null }> {
  const query: Record<string, string> = {
    fields:
      "id,caption,media_type,media_product_type,timestamp,permalink,like_count,comments_count,media_url,thumbnail_url",
    limit: "50",
  };
  if (after) query.after = after;
  const page = await graph<GraphPage<GraphMedia>>(
    edgePath(igUserID, "media"),
    token,
    query,
    signal,
  ).catch((error) => {
    if (after && error instanceof GraphError && error.code === 100) {
      throw new HistoryCursorExpired("history_media_cursor_expired");
    }
    throw error;
  });
  const next = nextCursor(page);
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
    const mediaURL = historyVideoURL(item.media_url);
    posts.push({
      id: item.id,
      caption: item.caption ?? null,
      type: isReel ? "REELS" : item.media_type ?? "UNKNOWN",
      timestamp: item.timestamp,
      permalink: postLink(item.permalink),
      likeCount: numberOrNull(item.like_count),
      commentCount: numberOrNull(item.comments_count),
      mediaURL: isReel || item.media_type === "VIDEO" ? mediaURL : null,
      coverURL: historyVideoURL(item.thumbnail_url) ??
        (item.media_type === "IMAGE" ? mediaURL : null),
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
      (error.missingPermission || error.subcode === 33 || error.status === 404)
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
    if (error.missingPermission || error.subcode === 33) return [];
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
  return {
    views: values.get("views") ?? null,
    reach: values.get("reach") ?? null,
    shares: values.get("shares") ?? null,
    likes: values.get("likes") ?? post.likeCount,
    saves: values.get("saved") ?? null,
    averageWatchMS: values.get("ig_reels_avg_watch_time") ?? null,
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
      (error.missingPermission || error.subcode === 33)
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
      post.durationSeconds && post.durationSeconds * 1000,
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
  })).sort((a, b) =>
    b.watch - a.watch || b.shares - a.shares || b.likes - a.likes ||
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
): Promise<NicheAccount | null> {
  const handle = normalizeHistoryHandle(candidate);
  if (!handle) return null;
  let after: string | null = null;
  let includeVideo = true;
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
        mediaURL: historyVideoURL(item.media_url),
      });
    }
    const cursor = account.media?.paging?.cursors?.after;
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
  return recentReels(account, nowMS).sort((a, b) =>
    b.views - a.views ||
    (ratio(b.likes, b.views) ?? -1) - (ratio(a.likes, a.views) ?? -1) ||
    Date.parse(b.timestamp) - Date.parse(a.timestamp)
  ).slice(0, 5);
}
