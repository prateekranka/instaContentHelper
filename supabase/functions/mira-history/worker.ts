import { InstagramPermissionError } from "../_shared/instagram.ts";
import { extractHistoryMedia } from "./media.ts";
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
  activeLease,
  type Admin,
  checked,
  type Connection,
  day,
  type Env,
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
  const page = await fetchHistoryPosts(
    job.instagram_id,
    conn.access_token,
    job.work.after,
    signal,
  );
  const last = job.last_daily_at ? Date.parse(job.last_daily_at) : null;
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
      await admin.from("mira_history_posts").upsert(
        posts.map((post) => ({
          job_id: job.id,
          post_id: post.id,
          posted_at: post.timestamp,
          discovered_run: job.run_id,
          post: { ...post, caption: post.caption?.slice(0, 2_200) ?? null },
        })),
        { onConflict: "job_id,post_id" },
      ),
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
  env: Env,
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
    for (const { post, post_id, insights } of batch) {
      const older =
        Date.parse(post.timestamp) <= Date.parse(job.run_started_at) - 7 * day;
      let durationSeconds = post.durationSeconds;
      if (
        post.type === "REELS" && older && insights.averageWatchMS != null &&
        !durationSeconds
      ) {
        const media = post.mediaURL ??
          await fetchHistoryMediaURL(post.id, conn.access_token, signal);
        if (media) {
          durationSeconds =
            (await extractHistoryMedia(env, media, 0, signal)).durationSeconds;
        }
      }
      checked(
        await admin.from("mira_history_posts").update({
          post: { ...post, insights, durationSeconds, mediaURL: null },
          insights_run: job.run_id,
        }).eq("job_id", job.id).eq("post_id", post_id).eq(
          "discovered_run",
          job.run_id,
        ),
      );
    }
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

async function rank(admin: Admin, job: Job) {
  const { top, bottom } = await loadRankedPosts(admin, job);
  const own = Array.from(new Set([...top, ...bottom].map(({ id }) => id)));
  await cleanComments(admin, job, own);
  await finish(admin, job, {
    stage: job.run_kind === "initial" ? "niche" : "watch",
    work: { own },
  });
}

async function scanNiche(
  admin: Admin,
  job: Job,
  conn: Connection,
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
      await finish(admin, job, { stage: "watch" });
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
    const timestamps = topNicheAccountReels(account, now).map(({ timestamp }) =>
      timestamp
    );
    return [{ position: entry.position, ...metrics, timestamps }];
  }));
  const niche = [...(job.work.niche ?? []), ...scores.flat()].sort((a, b) =>
    b.score - a.score || b.likesPerView - a.likesPerView ||
    a.position - b.position
  ).slice(0, 5);
  await finish(admin, job, {
    work: { ...job.work, niche, poolPosition: start + pool.length },
    stage: pool.length < poolLimit ? "watch" : "niche",
  });
}

async function watch(
  admin: Admin,
  job: Job,
  conn: Connection,
  env: Env,
  caps: Caps,
  signal: AbortSignal,
) {
  const index = job.work.watchIndex ?? 0;
  const own = job.work.own ?? [];
  const niche = (job.work.niche ?? []).flatMap((account) =>
    account.timestamps.map((timestamp) => ({
      position: account.position,
      timestamp,
    }))
  );
  if (
    job.watch_count >= caps.watch_limit || index >= own.length + niche.length
  ) {
    await cleanComments(admin, job);
    await finish(admin, job, { stage: "summary" });
    return;
  }

  const ownID = own[index];
  const next = { ...job.work, watchIndex: index + 1 };
  const source = ownID ? "own" : "niche";
  const reelKey = ownID ? `own:${ownID}` : `niche:${job.run_id}:${index}`;
  const exists = checked(
    await admin.from("mira_history_notes").select("reel_key")
      .eq("job_id", job.id).eq("reel_key", reelKey).maybeSingle(),
  );
  if (exists) {
    await finish(admin, job, { work: next });
    return;
  }

  let inputs: Parameters<typeof noteFromReel>[1];
  let mediaURL: string | null;
  let commentsMissing = job.comments_missing;
  if (ownID) {
    const row = checked(
      await admin.from("mira_history_posts").select("post,comments")
        .eq("job_id", job.id).eq("post_id", ownID).maybeSingle(),
    ) as { post: HistoryPost; comments: string[] } | null;
    if (!row) {
      await finish(admin, job, { work: next });
      return;
    }
    const { post } = row;
    let comments = commentsMissing ? [] : row.comments;
    if (!commentsMissing && !comments.length) {
      const sample = await fetchHistoryComments(
        ownID,
        conn.access_token,
        null,
        signal,
      );
      comments = commentSample(sample.texts);
      commentsMissing = sample.missing;
      if (commentsMissing) {
        console.info(
          `mira_history_comments_skipped ${job.id} missing_permission`,
        );
      }
    }
    inputs = {
      source,
      caption: cleanHistoryText(post.caption ?? "", 1_200),
      comments,
      numbers: post.insights,
      durationSeconds: post.durationSeconds,
    };
    mediaURL = caps.frame_limit > 0
      ? await fetchHistoryMediaURL(ownID, conn.access_token, signal)
      : null;
  } else {
    const selected = niche[index - own.length];
    const handle = (await loadPool(admin, job.id)).find(({ position }) =>
      position === selected.position
    )?.handle;
    const account = handle &&
      await fetchNicheAccount(
        job.instagram_id,
        conn.access_token,
        handle,
        signal,
      );
    const reel = account
      ? account.reels.find(({ timestamp }) => timestamp === selected.timestamp)
      : null;
    if (!reel?.mediaURL || caps.frame_limit === 0) {
      await finish(admin, job, { work: next });
      return;
    }
    inputs = {
      source,
      numbers: {
        views: reel.views,
        likes: reel.likes,
        comments: reel.comments,
      },
    };
    mediaURL = reel.mediaURL;
  }

  const media = mediaURL
    ? await extractHistoryMedia(env, mediaURL, caps.frame_limit, signal)
    : null;
  if (source === "niche" && !media?.frames.length && !media?.transcript) {
    await finish(admin, job, { work: next });
    return;
  }
  signal.throwIfAborted();
  const reserved = checked(
    await leaseUpdate(admin, job, {
      watch_count: job.watch_count + 1,
      comments_missing: commentsMissing,
      work: next,
    }).eq("watch_count", job.watch_count).select("id").maybeSingle(),
  );
  if (!reserved || !await activeLease(admin, job)) return;
  const providerSignal = AbortSignal.any([signal, AbortSignal.timeout(45_000)]);
  try {
    providerSignal.throwIfAborted();
    const frames = media?.frames.slice(0, caps.frame_limit) ?? [];
    console.info(
      `mira_history_note_dispatch ${job.id} ${job.run_id} ${
        job.watch_count + 1
      } frames=${frames.length}`,
    );
    const note = await noteFromReel(
      env,
      {
        ...inputs,
        transcript: cleanHistoryText(media?.transcript ?? "", 3_500),
        durationSeconds: media?.durationSeconds ?? inputs.durationSeconds,
      },
      frames,
      providerSignal,
    );
    checked(
      await admin.rpc("mira_history_save_note", {
        p_id: job.id,
        p_lease: job.lease_id,
        p_run: job.run_id,
        p_key: reelKey,
        p_source: source,
        p_note: note,
      }),
    );
  } catch {
    console.info(`mira_history_note_skipped ${job.id} provider_or_save_failed`);
  }
  await finish(admin, job, {});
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
      !existing && job.summary_count > 0 ? "summary_unavailable" : null,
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
    await leaseUpdate(admin, job, { summary_count: 1 })
      .eq("summary_count", 0).select("id").maybeSingle(),
  );
  if (!reserved || !await activeLease(admin, job)) return;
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
      return await collectInsights(admin, job, conn, env, signal);
    case "comments":
      return await checkComments(admin, job, conn, signal);
    case "rank":
      return await rank(admin, job);
    case "niche":
      return await scanNiche(admin, job, conn, signal);
    case "watch":
      return await watch(admin, job, conn, env, caps, signal);
    case "summary":
      return await summarize(admin, job, env, caps, signal);
    case "complete":
      return await finish(admin, job, nextSchedule(job));
  }
}

export async function runHistory(admin: Admin, id: string, env: Env) {
  const caps = checked(
    await admin.from("mira_history_settings")
      .select("watch_limit,frame_limit,summary_limit").eq("singleton", true)
      .single(),
  ) as Caps;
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
      const member = checked(
        await admin.from("members").select("id").eq("id", job.member_id)
          .eq("workspace_id", job.workspace_id).eq("status", "active")
          .maybeSingle(),
      );
      if (!member) {
        await finish(admin, job, { next_step_at: pausedUntil() });
        return;
      }
      if (job.issue === "instagram_reconnect") {
        await finish(admin, job, { issue: null });
        continue;
      }
      const stepBudget = Math.min(110_000, started + 130_000 - Date.now());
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
