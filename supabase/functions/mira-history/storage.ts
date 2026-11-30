import { type SupabaseClient } from "jsr:@supabase/supabase-js@2";
import { CONTENT_CREATOR_ROLES } from "../_shared/device-auth.ts";
import type { InstagramAccountType } from "../_shared/instagram.ts";
import type { HistoryPost, NicheEvidence } from "./sources.ts";

export type Admin = Pick<SupabaseClient, "from" | "rpc">;
export type Env = { get(name: string): string | undefined };
export type Decision = "pending" | "allowed" | "declined";
export type Stage =
  | "posts"
  | "insights"
  | "comments"
  | "rank"
  | "niche"
  | "watch"
  | "summary"
  | "complete";
export type Work = {
  after?: string | null;
  own?: string[];
  niche?: {
    position: number;
    score: number;
    likesPerView: number;
    reels: NicheEvidence[];
  }[];
  poolPosition?: number;
  waitedForPool?: boolean;
};

export type Job = {
  id: string;
  workspace_id: string;
  creator_id: string;
  member_id: string;
  instagram_id: string;
  decision: Decision;
  consent_version: number | null;
  consented_at: string | null;
  pool_approved_at: string | null;
  niche: string;
  stage: Stage;
  run_kind: "initial" | "daily" | "weekly";
  run_id: string;
  run_started_at: string;
  last_daily_at: string | null;
  last_weekly_at: string | null;
  next_step_at: string;
  lease_id: string | null;
  lease_until: string | null;
  failures: number;
  processed: number;
  total: number;
  comments_missing: boolean;
  comments_checked_at: string | null;
  watch_count: number;
  watch_ticket: string;
  watch_processed: number;
  watch_total: number;
  watch_pending: boolean;
  summary_count: number;
  work: Work;
  issue: string | null;
};

export type Connection = {
  ig_user_id: string;
  username: string | null;
  account_type: InstagramAccountType;
  token_expires_at: string | null;
  connected_at: string;
  access_token: string;
};

export type Point = { text: string; example: string; exampleURL: string };
export type Summary = {
  points: Point[];
  revision: number;
  edited_at: string | null;
};
export type PostRow = { post: HistoryPost; post_id: string; posted_at: string };

export const day = 86_400_000;
export const historyConsentVersion = 2;
export const iso = (time = Date.now()) => new Date(time).toISOString();

export function checked<T>(result: { data: T; error: unknown }): T {
  if (result.error) throw Error("history_storage_error");
  return result.data;
}

export async function connection(
  admin: Admin,
  workspace: string,
  creator: string,
) {
  return checked(
    await admin.from("creator_instagram_connections")
      .select(
        "ig_user_id,username,account_type,token_expires_at,connected_at,access_token",
      )
      .eq("workspace_id", workspace).eq("creator_id", creator)
      .is("revoked_at", null).maybeSingle(),
  ) as Connection | null;
}

export function ready(conn: Connection | null): boolean {
  return conn !== null &&
    (conn.account_type === "business" ||
      conn.account_type === "media_creator") &&
    (!conn.token_expires_at || Date.parse(conn.token_expires_at) > Date.now());
}

export async function historyJob(
  admin: Admin,
  workspace: string,
  creator: string,
  instagram: string,
) {
  return checked(
    await admin.from("mira_history_jobs").select("*").eq(
      "workspace_id",
      workspace,
    )
      .eq("creator_id", creator).eq("instagram_id", instagram).maybeSingle(),
  ) as Job | null;
}

export async function summary(admin: Admin, id: string) {
  return checked(
    await admin.from("mira_history_brand_summaries")
      .select("points,revision,edited_at").eq("job_id", id).maybeSingle(),
  ) as Summary | null;
}

export function leaseUpdate(admin: Admin, job: Job, changes: Partial<Job>) {
  return admin.from("mira_history_jobs").update(changes).eq("id", job.id)
    .eq("lease_id", job.lease_id ?? "").eq("run_id", job.run_id)
    .eq("decision", "allowed").gt("lease_until", iso());
}

export async function sameAccount(admin: Admin, job: Job) {
  const conn = await connection(admin, job.workspace_id, job.creator_id);
  return conn && ready(conn) && conn.ig_user_id === job.instagram_id
    ? conn
    : null;
}

export async function activeLease(admin: Admin, job: Job) {
  const row = checked(
    await admin.from("mira_history_jobs").select("id")
      .eq("id", job.id).eq("lease_id", job.lease_id ?? "").eq(
        "decision",
        "allowed",
      )
      .eq("consent_version", historyConsentVersion).eq("run_id", job.run_id)
      .gt("lease_until", iso()).maybeSingle(),
  );
  if (!row) return false;
  return await activeHistoryMember(admin, job) &&
    !!await sameAccount(admin, job);
}

export async function activeHistoryMember(admin: Admin, job: Job) {
  const member = checked(
    await admin.from("members").select("id")
      .eq("id", job.member_id).eq("workspace_id", job.workspace_id).eq(
        "status",
        "active",
      )
      .in("role", [...CONTENT_CREATOR_ROLES]).maybeSingle(),
  );
  if (!member) return false;
  const creator = checked(
    await admin.from("creators").select("id").eq("id", job.creator_id)
      .eq("workspace_id", job.workspace_id).eq("status", "active")
      .maybeSingle(),
  );
  return !!creator;
}

export async function dueJobs(admin: Admin) {
  const now = iso();
  return checked(
    await admin.from("mira_history_jobs").select("id")
      .eq("decision", "allowed").eq("consent_version", historyConsentVersion)
      .eq("watch_pending", false).lte("next_step_at", now)
      .or(`lease_until.is.null,lease_until.lte.${now}`)
      .order("next_step_at").limit(8),
  ) as { id: string }[];
}
