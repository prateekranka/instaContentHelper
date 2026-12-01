import { InstagramPermissionError } from "../_shared/instagram.ts";
import {
  cleanHistoryText,
  historyPoints,
  noteFromReel,
  type ReelNote,
} from "./provider.ts";
import {
  fetchHistoryComments,
  fetchHistoryInsights,
  fetchHistoryMediaURL,
  fetchHistoryPosts,
  fetchNicheAccount,
  HistoryCursorExpired,
  type HistoryPost,
  normalizeHistoryHandle,
  rankHistoryReels,
  scoreNicheAccount,
  starterHistoryHandles,
  topNicheAccountReels,
} from "./sources.ts";
import {
  activeHistoryMember,
  activeLease,
  type Admin,
  checked,
  type Connection,
  day,
  type Env,
  historyConsentVersion,
  historyJob,
  iso,
  type Job,
  leaseUpdate,
  type PostRow,
  sameAccount,
  summary,
} from "./storage.ts";

const postLimit = 12;
const poolLimit = 5;
const minute = 60_000;
const pausedUntil = () => iso(Date.now() + 6 * 60 * minute);
type Caps = { watch_limit: number; frame_limit: number; summary_limit: number };
type PoolEntry = { position: number; handle: string };
type OwnExample = { post: HistoryPost; band: string };

export async function poolSuggestions(
  admin: Admin,
  job: Job,
  username: string | null,
) {
  const words = new Set(
    job.niche.toLowerCase().match(/[\p{L}\p{N}]{3,}/gu) ?? [],
  );
  const explicit = (job.niche.match(/@[a-z0-9_.]+/gi) ?? []).map(
    normalizeHistoryHandle,
  );
  const rows = checked(
    await admin.from("mira_history_posts").select("post")
      .eq("job_id", job.id).order("posted_at", { ascending: false }).limit(200),
  ) as Pick<PostRow, "post">[];
  const counts = new Map<string, number>();
  for (const { post } of rows) {
    const caption = post.caption?.toLowerCase() ?? "";
    const matches = Array.from(words).some((word) => caption.includes(word));
    if (!matches) continue;
    for (const value of new Set(caption.match(/@[a-z0-9_.]+/g) ?? [])) {
      const handle = normalizeHistoryHandle(value.replace(/\.+$/, ""));
      if (handle) counts.set(handle, (counts.get(handle) ?? 0) + 1);
    }
  }
  const ranked = Array.from(counts.entries()).sort((a, b) =>
    b[1] - a[1] || a[0].localeCompare(b[0])
  ).map(([handle]) => handle);
  return Array.from(
    new Set([
      ...explicit,
      ...starterHistoryHandles.map(normalizeHistoryHandle),
      ...ranked,
    ]),
  )
    .filter((handle): handle is string =>
      !!handle && handle !== username?.toLowerCase()
    ).slice(0, 30);
}

function nextSchedule(job: Job) {
  const now = Date.now();
  const dailyDue = job.last_daily_at
    ? Date.parse(job.last_daily_at) + day
    : now;
  const weeklyDue = job.pool_approved_at
    ? job.last_weekly_at ? Date.parse(job.last_weekly_at) + 7 * day : now
    : Infinity;
  if (Math.min(dailyDue, weeklyDue) > now) {
    return {
      next_step_at: iso(Math.min(dailyDue, weeklyDue)),
    } satisfies Partial<Job>;
  }
  const weekly = weeklyDue < dailyDue;
  return {
    run_id: crypto.randomUUID(),
    run_kind: weekly ? "weekly" : "daily",
    run_started_at: iso(),
    stage: weekly ? "niche" : "posts",
    processed: 0,
    total: 0,
    watch_count: 0,
    watch_processed: 0,
    watch_total: 0,
    summary_count: 0,
    work: {},
    issue: null,
  } satisfies Partial<Job>;
}

async function finish(admin: Admin, job: Job, changes: Partial<Job>) {
  checked(
    await leaseUpdate(admin, job, {
      next_step_at: iso(),
      failures: 0,
      lease_id: null,
      lease_until: null,
      ...changes,
    }),
  );
}

async function complete(admin: Admin, job: Job, issue: string | null = null) {
  const weekly = job.run_kind === "weekly" ||
    (job.run_kind === "initial" && job.work.poolPosition !== undefined);
  const last_daily_at = job.run_kind !== "weekly"
    ? job.run_started_at
    : job.last_daily_at;
  const last_weekly_at = weekly ? job.run_started_at : job.last_weekly_at;
  const daily = last_daily_at ? Date.parse(last_daily_at) + day : Date.now();
  const niche = job.pool_approved_at
    ? last_weekly_at ? Date.parse(last_weekly_at) + 7 * day : Date.now()
    : Infinity;
  await finish(admin, job, {
    stage: "complete",
    work: {},
    last_daily_at,
    last_weekly_at,
    next_step_at: iso(Math.min(daily, niche)),
    issue,
  });
}

async function loadPool(admin: Admin, id: string) {
  return checked(
    await admin.from("mira_history_niche_pool")
      .select("position,handle").eq("job_id", id).order("position"),
  ) as PoolEntry[];
}

async function loadRankedPosts(admin: Admin, job: Job) {
  const reels: HistoryPost[] = [];
  const backup: HistoryPost[] = [];
  const before = iso(Date.parse(job.run_started_at) - 7 * day);
  const pageSize = 250;
  for (let offset = 0;; offset += pageSize) {
    const page = checked(
      await admin.from("mira_history_posts").select("post")
        .eq("job_id", job.id).lte("posted_at", before).order("posted_at", {
          ascending: false,
        })
        .order("post_id").range(offset, offset + pageSize - 1),
    ) as Pick<PostRow, "post">[];
    for (const { post } of page) {
      if (post.type === "REELS") reels.push(post);
      else if (post.permalink && backup.length < 10) backup.push(post);
    }
    if (page.length < pageSize) break;
  }
  const ranked = rankHistoryReels(reels, Date.parse(job.run_started_at));
  return { ...ranked, backup };
}

async function collectPosts(
  admin: Admin,
  job: Job,
  conn: Connection,
  signal: AbortSignal,
) {
  const last = job.last_daily_at ? Date.parse(job.last_daily_at) : null;
  const page = await fetchHistoryPosts(
    job.instagram_id,
    conn.access_token,
    job.work.after,
    signal,
    job.run_kind === "daily" && last !== null
      ? { sinceMS: last - 7 * day, untilMS: Date.parse(job.run_started_at) }
      : undefined,
  );
  const mature = Date.parse(job.run_started_at) - 7 * day;
  const posts = job.run_kind === "daily" && last !== null
    ? page.posts.filter((post) => {
      const posted = Date.parse(post.timestamp);
      return posted > last ||
        (post.type === "REELS" && posted > last - 7 * day && posted <= mature);
    })
    : page.posts;
  if (posts.length) {
    checked(
      await admin.rpc("mira_history_store_posts", {
        p_id: job.id,
        p_lease: job.lease_id,
        p_run: job.run_id,
        p_stage: "posts",
        p_posts: posts.map((post) => ({
          ...post,
          caption: post.caption?.slice(0, 2_200) ?? null,
        })),
      }),
    );
  }
  const { count, error } = await admin.from("mira_history_posts").select(
    "post_id",
    { head: true, count: "exact" },
  )
    .eq("job_id", job.id).eq("discovered_run", job.run_id);
  if (error) throw Error("history_storage_error");
  if (
    !page.after && !count && job.run_kind === "daily" &&
    await summary(admin, job.id)
  ) {
    await complete(admin, job);
    return;
  }
  await finish(admin, job, {
    total: count ?? 0,
    stage: page.after ? "posts" : "insights",
    work: { after: page.after },
  });
}

async function collectInsights(
  admin: Admin,
  job: Job,
  conn: Connection,
  signal: AbortSignal,
) {
  const rows = checked(
    await admin.from("mira_history_posts").select("post,post_id")
      .eq("job_id", job.id).eq("discovered_run", job.run_id)
      .or(`insights_run.is.null,insights_run.neq.${job.run_id}`)
      .order("post_id").limit(postLimit),
  ) as PostRow[];
  if (!rows.length) {
    await finish(admin, job, {
      stage: "comments",
      processed: job.total,
      work: {},
    });
    return;
  }
  for (let index = 0; index < rows.length; index += 4) {
    signal.throwIfAborted();
    const batch = await Promise.all(
      rows.slice(index, index + 4).map(async (row) => ({
        ...row,
        insights: await fetchHistoryInsights(
          row.post,
          conn.access_token,
          signal,
        ),
      })),
    );
    checked(
      await admin.rpc("mira_history_store_posts", {
        p_id: job.id,
        p_lease: job.lease_id,
        p_run: job.run_id,
        p_stage: "insights",
        p_posts: batch.map(({ post, insights }) => ({
          ...post,
          durationSeconds: post.durationSeconds ?? insights.durationSeconds ??
            null,
          insights,
        })),
      }),
    );
  }
  const { count, error } = await admin.from("mira_history_posts").select(
    "post_id",
    { head: true, count: "exact" },
  )
    .eq("job_id", job.id).eq("discovered_run", job.run_id).eq(
      "insights_run",
      job.run_id,
    );
  if (error) throw Error("history_storage_error");
  await finish(admin, job, { processed: count ?? job.processed });
}

async function cleanComments(admin: Admin, job: Job, keep: string[] = []) {
  let query = admin.from("mira_history_posts").update({ comments: [] })
    .eq("job_id", job.id).eq("discovered_run", job.run_id).neq(
      "comments",
      "{}",
    );
  if (keep.length) query = query.not("post_id", "in", `(${keep.join(",")})`);
  checked(await query);
}

function commentSample(texts: string[]) {
  return texts.slice(0, 12).map((text) => cleanHistoryText(text, 220)).filter(
    Boolean,
  );
}

async function checkComments(
  admin: Admin,
  job: Job,
  conn: Connection,
  signal: AbortSignal,
) {
  const list = checked(
    await admin.from("mira_history_posts").select("post_id")
      .eq("job_id", job.id).eq("discovered_run", job.run_id)
      .or(`comments_run.is.null,comments_run.neq.${job.run_id}`)
      .order("post_id").limit(6),
  ) as Pick<PostRow, "post_id">[];
  if (!list.length) {
    await finish(admin, job, { stage: "rank" });
    return;
  }
  const first = await fetchHistoryComments(
    list[0].post_id,
    conn.access_token,
    null,
    signal,
  );
  const results = first.missing ? [first] : [
    first,
    ...await Promise.all(
      list.slice(1).map(({ post_id }) =>
        fetchHistoryComments(post_id, conn.access_token, null, signal)
      ),
    ),
  ];
  if (results.some(({ missing }) => missing)) {
    console.info(`mira_history_comments_skipped ${job.id} missing_permission`);
    await cleanComments(admin, job);
    await finish(admin, job, {
      stage: "rank",
      comments_missing: true,
      comments_checked_at: iso(),
    });
    return;
  }
  checked(
    await admin.rpc("mira_history_store_comments", {
      p_id: job.id,
      p_lease: job.lease_id,
      p_run: job.run_id,
      p_rows: results.map(({ texts }, index) => ({
        post_id: list[index].post_id,
        comments: commentSample(texts),
      })),
    }),
  );
  await finish(admin, job, {
    comments_missing: false,
    comments_checked_at: iso(),
  });
}

async function recheckComments(
  admin: Admin,
  job: Job,
  conn: Connection,
  signal: AbortSignal,
) {
  const rows = checked(
    await admin.from("mira_history_posts").select("post_id")
      .eq("job_id", job.id).order("posted_at", { ascending: false }).limit(1),
  ) as Pick<PostRow, "post_id">[];
  const result = rows.length
    ? await fetchHistoryComments(
      rows[0].post_id,
      conn.access_token,
      null,
      signal,
    )
    : null;
  if (result?.missing) {
    console.info(`mira_history_comments_skipped ${job.id} missing_permission`);
  }
  await finish(admin, job, {
    comments_missing: result?.missing ?? false,
    comments_checked_at: iso(),
  });
}

function watchSelections(work: Job["work"]) {
  const own = (work.own ?? []).map((id) => ({ source: "own" as const, id }));
  const niche = (work.niche ?? []).flatMap(({ position, reels }) =>
    reels.map((reel) => ({ ...reel, source: "niche" as const, position }))
  );
  return [...own, ...niche];
}

function beginWatch(work: Job["work"], caps: Caps): Partial<Job> {
  return {
    stage: "watch",
    work,
    watch_total: Math.min(watchSelections(work).length, caps.watch_limit),
    watch_processed: 0,
  };
}

async function rank(admin: Admin, job: Job, caps: Caps) {
  const existing = await summary(admin, job.id);
  if (existing?.edited_at) {
    await cleanComments(admin, job);
    await complete(admin, job);
    return;
  }
  const { top, bottom } = await loadRankedPosts(admin, job);
  const own = Array.from(new Set([...top, ...bottom].map(({ id }) => id)));
  await cleanComments(admin, job, own);
  const work = { own };
  await finish(
    admin,
    job,
    job.run_kind === "initial"
      ? { stage: "niche", work }
      : beginWatch(work, caps),
  );
}

async function scanNiche(
  admin: Admin,
  job: Job,
  conn: Connection,
  caps: Caps,
  signal: AbortSignal,
) {
  if (!job.pool_approved_at) {
    if (
      !job.work.waitedForPool &&
      (await poolSuggestions(admin, job, conn.username)).length
    ) {
      await finish(admin, job, {
        work: { ...job.work, waitedForPool: true },
        next_step_at: iso(Date.now() + day),
      });
    } else {
      await finish(admin, job, beginWatch(job.work, caps));
    }
    return;
  }
  const start = job.work.poolPosition ?? 0;
  const pool = (await loadPool(admin, job.id)).slice(start, start + poolLimit);
  const now = Date.parse(job.run_started_at);
  const scores = await Promise.all(pool.map(async (entry) => {
    const account = await fetchNicheAccount(
      job.instagram_id,
      conn.access_token,
      entry.handle,
      signal,
    );
    const metrics = account && scoreNicheAccount(account, now);
    if (!metrics) return [];
    const reels = topNicheAccountReels(account, now).map((
      { timestamp, views, likes, comments },
    ) => ({ timestamp, views, likes, comments }));
    return [{ position: entry.position, ...metrics, reels }];
  }));
  const niche = [...(job.work.niche ?? []), ...scores.flat()].sort((a, b) =>
    b.score - a.score || b.likesPerView - a.likesPerView ||
    a.position - b.position
  ).slice(0, 5);
  const work = { ...job.work, niche, poolPosition: start + pool.length };
  await finish(
    admin,
    job,
    pool.length < poolLimit ? beginWatch(work, caps) : { work },
  );
}

async function historyCaps(admin: Admin) {
  return checked(
    await admin.from("mira_history_settings")
      .select("watch_limit,frame_limit,summary_limit").eq("singleton", true)
      .single(),
  ) as Caps;
}

function isReadyToWatch(job: Job) {
  return job.decision === "allowed" &&
    job.consent_version === historyConsentVersion &&
    job.stage === "watch" && job.watch_processed < job.watch_total &&
    job.issue !== "instagram_reconnect" &&
    (!job.lease_until || Date.parse(job.lease_until) <= Date.now());
}

type Selection = ReturnType<typeof watchSelections>[number];

function noteKey(job: Job, selected: Selection) {
  return selected.source === "own"
    ? `own:${selected.id}`
    : `niche:${job.run_id}:${job.watch_processed}`;
}

async function hasNote(admin: Admin, job: Job, key: string) {
  const row = checked(
    await admin.from("mira_history_notes").select("reel_key")
      .eq("job_id", job.id).eq("reel_key", key).maybeSingle(),
  );
  return !!row;
}

async function selectedMediaURL(
  admin: Admin,
  job: Job,
  conn: Connection,
  selected: Selection,
  signal: AbortSignal,
) {
  if (selected.source === "own") {
    return await fetchHistoryMediaURL(selected.id, conn.access_token, signal);
  }
  const handle = (await loadPool(admin, job.id)).find(({ position }) =>
    position === selected.position
  )?.handle;
  if (!handle) return null;
  const account = await fetchNicheAccount(
    job.instagram_id,
    conn.access_token,
    handle,
    signal,
    selected.timestamp,
  );
  return account?.reels.find(({ timestamp }) =>
    timestamp === selected.timestamp
  )?.mediaURL ?? null;
}

export async function nextHistoryReel(admin: Admin, job: Job) {
  if (!isReadyToWatch(job)) return null;
  const selected = watchSelections(job.work)[job.watch_processed];
  if (!selected) return null;
  const conn = await sameAccount(admin, job);
  if (!conn || !await activeHistoryMember(admin, job)) return null;
  const caps = await historyCaps(admin);
  const frameLimit = job.watch_count < caps.watch_limit ? caps.frame_limit : 0;
  let mediaURL: string | null = null;
  if (frameLimit && !await hasNote(admin, job, noteKey(job, selected))) {
    try {
      mediaURL = await selectedMediaURL(
        admin,
        job,
        conn,
        selected,
        AbortSignal.timeout(9_000),
      );
    } catch (error) {
      if (!(error instanceof InstagramPermissionError)) throw error;
      checked(
        await admin.from("mira_history_jobs").update({
          issue: "instagram_reconnect",
        })
          .eq("id", job.id).eq("run_id", job.run_id)
          .eq("decision", "allowed").eq("stage", "watch"),
      );
      return null;
    }
  }
  const current = await historyJob(
    admin,
    job.workspace_id,
    job.creator_id,
    job.instagram_id,
  );
  const currentConnection = await sameAccount(admin, job);
  if (
    !current || !isReadyToWatch(current) || current.run_id !== job.run_id ||
    current.watch_processed !== job.watch_processed ||
    current.consented_at !== job.consented_at ||
    currentConnection?.connected_at !== conn.connected_at ||
    !await activeHistoryMember(admin, current)
  ) {
    return null;
  }
  return {
    runID: job.watch_ticket,
    index: job.watch_processed,
    mediaURL,
    frameLimit,
  };
}

type PhoneReel = {
  runID: string;
  index: number;
  frames: string[];
  transcript?: string;
};

async function ownReelEvidence(admin: Admin, job: Job, id: string) {
  const row = checked(
    await admin.from("mira_history_posts").select("post,comments")
      .eq("job_id", job.id).eq("post_id", id).maybeSingle(),
  ) as { post: HistoryPost; comments: string[] } | null;
  if (!row) return null;
  let comments = job.comments_missing ? [] : row.comments;
  let commentsMissing: boolean | null = null;
  if (!comments.length && (!job.comments_missing || !job.comments_checked_at)) {
    const conn = await sameAccount(admin, job);
    if (!conn) return null;
    const sample = await fetchHistoryComments(id, conn.access_token, null);
    comments = commentSample(sample.texts);
    commentsMissing = sample.missing;
    if (commentsMissing) {
      console.info(
        `mira_history_comments_skipped ${job.id} missing_permission`,
      );
    }
  }
  return {
    evidence: {
      source: "own" as const,
      caption: cleanHistoryText(row.post.caption ?? "", 1_200),
      comments,
      numbers: row.post.insights,
      durationSeconds: row.post.durationSeconds,
    },
    commentsMissing,
  };
}

async function analyzePhoneReel(
  admin: Admin,
  job: Job,
  env: Env,
  key: string,
  evidence: Parameters<typeof noteFromReel>[1],
  frames: string[],
) {
  try {
    if (!await activeLease(admin, job)) return;
    console.info(
      `mira_history_note_dispatch ${job.id} ${job.run_id} ${
        job.watch_count + 1
      } frames=${frames.length}`,
    );
    const note = await noteFromReel(
      env,
      evidence,
      frames,
      AbortSignal.timeout(45_000),
    );
    checked(
      await admin.rpc("mira_history_save_note", {
        p_id: job.id,
        p_lease: job.lease_id,
        p_run: job.run_id,
        p_key: key,
        p_source: evidence.source,
        p_note: note,
      }),
    );
  } catch {
    console.info(`mira_history_note_skipped ${job.id} provider_or_save_failed`);
  } finally {
    await finish(admin, job, {});
  }
}

export async function submitHistoryReel(
  admin: Admin,
  job: Job,
  input: PhoneReel,
  env: Env,
) {
  if (job.watch_ticket !== input.runID) return { accepted: false };
  if (job.watch_processed > input.index) return { accepted: true };
  if (!isReadyToWatch(job) || job.watch_processed !== input.index) {
    return { accepted: false };
  }
  const selected = watchSelections(job.work)[input.index];
  if (!selected) return { accepted: false };
  const caps = await historyCaps(admin);
  if (input.frames.length > caps.frame_limit) return { accepted: false };
  const rows = checked(
    await admin.rpc("mira_history_claim_phone_reel", {
      p_id: job.id,
      p_ticket: input.runID,
      p_index: input.index,
    }),
  ) as Job[];
  const claimed = rows[0];
  if (!claimed) return { accepted: false };

  try {
    if (!await activeLease(admin, claimed)) {
      await finish(admin, claimed, {});
      return { accepted: false };
    }
    const transcript = cleanHistoryText(input.transcript ?? "", 3_500);
    const key = noteKey(claimed, selected);
    const eligible = claimed.watch_count < caps.watch_limit &&
      !await hasNote(admin, claimed, key);
    const own = eligible && selected.source === "own"
      ? await ownReelEvidence(admin, claimed, selected.id)
      : null;
    const evidence = eligible && selected.source === "niche" &&
        (input.frames.length || transcript)
      ? {
        source: "niche" as const,
        numbers: {
          views: selected.views,
          likes: selected.likes,
          comments: selected.comments,
        },
      }
      : own?.evidence;
    const reserved = checked(
      await admin.rpc("mira_history_reserve_reel", {
        p_id: claimed.id,
        p_lease: claimed.lease_id,
        p_run: claimed.run_id,
        p_index: claimed.watch_processed,
        p_spend: !!evidence,
        p_frames: input.frames.length,
        p_comments_missing: own?.commentsMissing ?? null,
      }),
    );
    if (!reserved || !evidence) {
      await finish(admin, claimed, {});
      return { accepted: reserved };
    }
    return {
      accepted: true,
      completion: analyzePhoneReel(
        admin,
        claimed,
        env,
        key,
        { ...evidence, transcript: transcript || undefined },
        input.frames,
      ),
    };
  } catch (error) {
    if (error instanceof InstagramPermissionError) {
      await finish(admin, claimed, { issue: "instagram_reconnect" });
      return { accepted: false };
    }
    await finish(admin, claimed, {});
    throw error;
  }
}

async function finishWatch(admin: Admin, job: Job) {
  await cleanComments(admin, job);
  await finish(admin, job, { stage: "summary" });
}

async function summarize(
  admin: Admin,
  job: Job,
  env: Env,
  caps: Caps,
  signal: AbortSignal,
) {
  const existing = await summary(admin, job.id);
  if (job.summary_count >= caps.summary_limit || existing?.edited_at) {
    await complete(
      admin,
      job,
      !existing ? "summary_unavailable" : null,
    );
    return;
  }

  const { top, bottom, backup } = await loadRankedPosts(admin, job);
  const seen = new Set<string>();
  const both = new Set(
    bottom.filter(({ id }) => top.some((item) => item.id === id)).map((
      { id },
    ) => id),
  );
  const own: OwnExample[] = [];
  for (
    const [band, posts] of [["top", top], ["bottom", bottom], [
      "recent",
      backup,
    ]] as const
  ) {
    if (band === "recent" && own.length) break;
    for (const post of posts) {
      if (!post.permalink || seen.has(post.id)) continue;
      seen.add(post.id);
      own.push({ post, band: both.has(post.id) ? "both" : band });
    }
  }
  if (!own.length) {
    await complete(admin, job, existing ? null : "not_enough_posts");
    return;
  }

  const notes = checked(
    await admin.from("mira_history_notes").select("reel_key,note")
      .eq("job_id", job.id).in(
        "reel_key",
        own.map(({ post }) => `own:${post.id}`),
      ),
  ) as { reel_key: string; note: ReelNote }[];
  const byKey = new Map(notes.map(({ reel_key, note }) => [reel_key, note]));
  let nicheQuery = admin.from("mira_history_notes").select("note")
    .eq("job_id", job.id).eq("source", "niche").order("created_at", {
      ascending: false,
    }).limit(25);
  if (job.run_kind === "daily" && job.last_weekly_at) {
    nicheQuery = nicheQuery.gte("created_at", job.last_weekly_at);
  } else {
    nicheQuery = nicheQuery.eq("run_id", job.run_id);
  }
  const nicheNotes = checked(await nicheQuery) as { note: ReelNote }[];
  signal.throwIfAborted();
  const reserved = checked(
    await admin.rpc("mira_history_reserve_summary", {
      p_id: job.id,
      p_lease: job.lease_id,
      p_run: job.run_id,
    }),
  );
  if (!reserved) {
    await complete(admin, job, existing ? null : "summary_unavailable");
    return;
  }
  if (!await activeLease(admin, job)) return;
  try {
    const providerSignal = AbortSignal.any([
      signal,
      AbortSignal.timeout(45_000),
    ]);
    providerSignal.throwIfAborted();
    console.info(`mira_history_summary_dispatch ${job.id} ${job.run_id}`);
    const result = await historyPoints(
      env,
      own.map(({ post, band }) => ({
        band,
        type: post.type,
        caption: cleanHistoryText(post.caption ?? "", 420),
        numbers: post.insights,
        length: post.durationSeconds,
        note: byKey.get(`own:${post.id}`),
      })),
      nicheNotes.map(({ note }) => note),
      providerSignal,
    );
    checked(
      await admin.rpc("mira_history_publish_summary", {
        p_id: job.id,
        p_lease: job.lease_id,
        p_run: job.run_id,
        p_points: result.map(({ text, example }) => ({
          text,
          example: cleanHistoryText(own[example].post.caption ?? "", 80) ||
            "View post",
          exampleURL: own[example].post.permalink,
        })),
      }),
    );
    await complete(admin, job);
  } catch {
    console.info(
      `mira_history_summary_skipped ${job.id} provider_or_save_failed`,
    );
    await complete(admin, job, existing ? null : "summary_unavailable");
  }
}

async function runStep(
  admin: Admin,
  job: Job,
  conn: Connection,
  env: Env,
  caps: Caps,
  signal: AbortSignal,
) {
  switch (job.stage) {
    case "posts":
      return await collectPosts(admin, job, conn, signal);
    case "insights":
      return await collectInsights(admin, job, conn, signal);
    case "comments":
      return await checkComments(admin, job, conn, signal);
    case "rank":
      return await rank(admin, job, caps);
    case "niche":
      return await scanNiche(admin, job, conn, caps, signal);
    case "watch":
      return await finishWatch(admin, job);
    case "summary":
      return await summarize(admin, job, env, caps, signal);
    case "complete":
      return await finish(admin, job, nextSchedule(job));
  }
}

export async function runHistory(admin: Admin, id: string, env: Env) {
  const caps = await historyCaps(admin);
  const started = Date.now();
  const deadline = started + 55_000;
  while (Date.now() < deadline) {
    const rows = checked(
      await admin.rpc("mira_history_claim", { p_id: id }),
    ) as Job[];
    const job = rows[0];
    if (!job) return;
    try {
      const conn = await sameAccount(admin, job);
      if (!conn) {
        await finish(admin, job, {
          next_step_at: pausedUntil(),
          issue: "instagram_reconnect",
        });
        return;
      }
      if (!await activeHistoryMember(admin, job)) {
        await finish(admin, job, { next_step_at: pausedUntil() });
        return;
      }
      if (job.issue === "instagram_reconnect") {
        await finish(admin, job, { issue: null });
        continue;
      }
      const stepBudget = Math.max(5_000, Math.min(50_000, deadline - Date.now()));
      if (
        job.comments_missing && !job.comments_checked_at &&
        job.stage !== "comments"
      ) {
        await recheckComments(
          admin,
          job,
          conn,
          AbortSignal.timeout(stepBudget),
        );
        continue;
      }
      await runStep(
        admin,
        job,
        conn,
        env,
        caps,
        AbortSignal.timeout(stepBudget),
      );
    } catch (error) {
      const reconnect = error instanceof InstagramPermissionError;
      const failures = Math.min(job.failures + 1, 10);
      const cursorExpired = job.stage === "posts" &&
        error instanceof HistoryCursorExpired;
      const reason = reconnect ? "instagram_reconnect" : "history_step_retry";
      console.info(`mira_history_step ${job.id} ${job.stage} ${reason}`);
      await finish(admin, job, {
        failures,
        ...(cursorExpired ? { work: { after: null } } : {}),
        issue: reason,
        next_step_at: reconnect
          ? pausedUntil()
          : iso(Date.now() + failures * minute),
      });
      return;
    }
  }
}
