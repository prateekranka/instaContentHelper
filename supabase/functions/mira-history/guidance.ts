import {
  activeHistoryMember,
  type Admin,
  connection,
  historyConsentVersion,
  historyJob,
  ready,
  summary,
} from "./storage.ts";

export async function readHistoryGuidance(
  admin: Admin,
  workspace: string,
  creator: string,
) {
  try {
    const jobs = await admin.from("mira_history_jobs").select("id")
      .eq("workspace_id", workspace).eq("creator_id", creator)
      .eq("decision", "allowed").eq("consent_version", historyConsentVersion)
      .limit(1);
    if (jobs.error || !jobs.data?.length) return undefined;
    const current = await connection(admin, workspace, creator);
    if (!current || !ready(current)) return undefined;
    const job = await historyJob(admin, workspace, creator, current.ig_user_id);
    if (
      !job || job.decision !== "allowed" ||
      job.consent_version !== historyConsentVersion ||
      !await activeHistoryMember(admin, job)
    ) {
      return undefined;
    }
    const saved = await summary(admin, job.id);
    return saved?.points.map(({ text }) => text);
  } catch {
    return undefined;
  }
}
