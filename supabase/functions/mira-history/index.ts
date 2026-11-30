import { createClient } from "jsr:@supabase/supabase-js@2";
import { z } from "npm:zod@4.6.7";
import {
  assertCreator,
  CONTENT_CREATOR_ROLES,
  corsHeaders,
  jsonResponse,
  verifyDeviceSession,
} from "../_shared/device-auth.ts";
import { cleanHistoryText } from "./provider.ts";
import {
  checked,
  connection,
  dueJobs,
  historyJob,
  ready,
  summary,
} from "./storage.ts";
import { poolSuggestions, runHistory } from "./worker.ts";

const creator = { creatorID: z.uuid() };
const actions = z.discriminatedUnion("action", [
  z.object({ action: z.literal("status"), ...creator }).strict(),
  z.object({
    action: z.literal("allow"),
    consentVersion: z.literal(1),
    niche: z.string().trim().max(500).optional(),
    ...creator,
  }).strict(),
  z.object({ action: z.literal("decline"), ...creator }).strict(),
  z.object({ action: z.literal("pause"), ...creator }).strict(),
  z.object({ action: z.literal("approvePool"), ...creator }).strict(),
  z.object({
    action: z.literal("change"),
    ...creator,
    index: z.number().int().min(0).max(5),
    revision: z.number().int().positive(),
    text: z.string().trim().min(1).max(240),
  }).strict(),
  z.object({ action: z.literal("tick") }).strict(),
]);

function privateResponse(body: Record<string, unknown>, code = 200) {
  const response = jsonResponse(body, code);
  response.headers.set("Cache-Control", "no-store");
  return response;
}

async function deferHistory(work: Promise<unknown>) {
  const handled = work.catch(() =>
    console.info("mira_history_worker_unavailable")
  );
  if (typeof EdgeRuntime !== "undefined") EdgeRuntime.waitUntil(handled);
  else await handled;
}

export async function handleHistory(request: Request, env = Deno.env) {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return privateResponse({ error: "method_not_allowed" }, 405);
  }
  const body = await request.text();
  if (body.length > 8_000) {
    return privateResponse({ error: "input_too_large" }, 413);
  }
  const parsed = actions.safeParse(parseJSON(body));
  if (!parsed.success) return privateResponse({ error: "invalid_input" }, 400);
  const url = env.get("SUPABASE_URL");
  const key = env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!url || !key) {
    return privateResponse({ error: "server_not_configured" }, 503);
  }
  const admin = createClient(url, key, { auth: { persistSession: false } });
  const input = parsed.data;

  try {
    if (input.action === "tick") {
      const token = env.get("MIRA_HISTORY_TICK_TOKEN");
      if (
        !token || token.length < 32 ||
        request.headers.get("authorization") !== `Bearer ${token}`
      ) {
        return privateResponse({ error: "not_authorized" }, 401);
      }
      const jobs = await dueJobs(admin);
      await deferHistory(
        Promise.allSettled(jobs.map(({ id }) => runHistory(admin, id, env))),
      );
      return privateResponse({ accepted: jobs.length }, 202);
    }

    const auth = await verifyDeviceSession(request, admin, [
      ...CONTENT_CREATOR_ROLES,
    ]);
    if ("response" in auth) return auth.response;
    const { session } = auth;
    const denied = await assertCreator(admin, session, input.creatorID);
    if (denied) return denied;
    const conn = await connection(admin, session.workspaceID, input.creatorID);
    if (input.action === "pause") {
      checked(
        await admin.rpc("mira_history_pause", {
          p_workspace: session.workspaceID,
          p_creator: input.creatorID,
        }),
      );
    }
    if (!conn || !ready(conn)) {
      return privateResponse({
        available: false,
        decision: "pending",
        stage: null,
        processed: 0,
        total: 0,
        commentsMissing: false,
        points: [],
        revision: 0,
        candidates: [],
        poolPending: false,
        issue: conn && conn.token_expires_at &&
            Date.parse(conn.token_expires_at) <= Date.now()
          ? "instagram_reconnect"
          : null,
      });
    }

    const target = () =>
      historyJob(admin, session.workspaceID, input.creatorID, conn.ig_user_id);
    if (input.action === "allow" || input.action === "decline") {
      checked(
        await admin.rpc("mira_history_decide", {
          p_workspace: session.workspaceID,
          p_creator: input.creatorID,
          p_member: session.memberID,
          p_instagram: conn.ig_user_id,
          p_decision: input.action === "allow" ? "allowed" : "declined",
          p_niche: input.action === "allow" ? input.niche ?? "" : "",
        }),
      );
    }
    let job = await target();
    if (input.action === "change" || input.action === "approvePool") {
      if (job?.decision !== "allowed") {
        return privateResponse({ error: "history_consent_required" }, 409);
      }
      if (input.action === "change") {
        const text = cleanHistoryText(input.text, 240);
        if (!text) return privateResponse({ error: "invalid_input" }, 400);
        const updated = checked(
          await admin.rpc("mira_history_edit_summary", {
            p_id: job.id,
            p_index: input.index,
            p_revision: input.revision,
            p_text: text,
          }),
        );
        if (!updated) {
          return privateResponse({ error: "history_revision_changed" }, 409);
        }
      } else if (!job.pool_approved_at) {
        const handles = await poolSuggestions(admin, job, conn.username);
        if (!handles.length) {
          return privateResponse({ error: "history_pool_empty" }, 409);
        }
        checked(
          await admin.rpc("mira_history_approve_pool", {
            p_id: job.id,
            p_handles: handles,
          }),
        );
      }
      job = await target();
    }

    const allowed = job?.decision === "allowed";
    const candidates =
      job && allowed && !job.pool_approved_at && job.stage !== "posts" &&
        job.stage !== "insights"
        ? await poolSuggestions(admin, job, conn.username)
        : [];
    const saved = job && allowed ? await summary(admin, job.id) : null;
    if (
      job && allowed && input.action !== "pause" &&
      Date.parse(job.next_step_at) <= Date.now()
    ) {
      await deferHistory(runHistory(admin, job.id, env));
    }
    return privateResponse({
      available: true,
      decision: job?.decision ?? "pending",
      stage: allowed ? job?.stage : null,
      processed: allowed ? job?.processed : 0,
      total: allowed ? job?.total : 0,
      commentsMissing: allowed && job?.comments_missing,
      points: saved?.points ?? [],
      revision: saved?.revision ?? 0,
      candidates,
      poolPending: candidates.length > 0,
      issue: allowed ? job?.issue : null,
    });
  } catch {
    return privateResponse({ error: "history_unavailable" }, 503);
  }
}

function parseJSON(text: string): unknown {
  try {
    return JSON.parse(text);
  } catch {
    return null;
  }
}

declare const EdgeRuntime: undefined | {
  waitUntil(work: Promise<unknown>): void;
};
if (import.meta.main) Deno.serve((request) => handleHistory(request));
