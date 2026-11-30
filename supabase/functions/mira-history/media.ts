import { historyVideoURL } from "./media-policy.ts";

type Env = { get(name: string): string | undefined };

export type HistoryMedia = {
  durationSeconds: number | null;
  frames: string[];
  transcript: string;
};

export async function extractHistoryMedia(
  env: Env,
  mediaURL: string | null,
  frameLimit: number,
  outerSignal?: AbortSignal,
): Promise<HistoryMedia> {
  const url = historyVideoURL(mediaURL);
  if (!url) return { durationSeconds: null, frames: [], transcript: "" };

  const endpoint = env.get("MIRA_HISTORY_MEDIA_URL");
  const token = env.get("MIRA_HISTORY_MEDIA_TOKEN");
  if (!endpoint || !token || new URL(endpoint).protocol !== "https:") {
    throw new Error("history_media_worker_unconfigured");
  }
  const frames = Math.max(0, Math.min(6, Math.trunc(frameLimit)));
  const timeout = AbortSignal.timeout(60_000);
  const response = await fetch(endpoint, {
    method: "POST",
    headers: {
      Authorization: `Bearer ${token}`,
      "Content-Type": "application/json",
    },
    body: JSON.stringify({ url, frameLimit: frames }),
    redirect: "error",
    signal: outerSignal ? AbortSignal.any([outerSignal, timeout]) : timeout,
  });
  if (response.status === 422) {
    return { durationSeconds: null, frames: [], transcript: "" };
  }
  if (!response.ok) {
    throw new Error(`history_media_worker_status:${response.status}`);
  }
  const result = await response.json() as HistoryMedia;
  if (
    result.durationSeconds !== null &&
      !(Number.isFinite(result.durationSeconds) &&
        result.durationSeconds > 0) ||
    !Array.isArray(result.frames) || result.frames.length > frames ||
    result.frames.some((frame) =>
      typeof frame !== "string" || frame.length > 384_000 ||
      !/^\/9j\/[a-z0-9+/]+={0,2}$/i.test(frame)
    ) ||
    typeof result.transcript !== "string" || result.transcript.length > 6_000
  ) {
    throw new Error("history_media_worker_response");
  }
  return result;
}
