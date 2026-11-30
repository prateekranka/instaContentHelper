import { historyVideoURL } from "../functions/mira-history/media-policy.ts";
import type { HistoryMedia } from "../functions/mira-history/media.ts";

const maxVideoBytes = 64 * 1024 * 1024;
const maxSampleSeconds = 180;
const encoder = new TextEncoder();
const decoder = new TextDecoder();

class MediaUnavailable extends Error {}

async function readRequest(
  request: Request,
  signal: AbortSignal,
): Promise<{ url: string; frameLimit: number }> {
  if (!request.body) throw new Error("missing_request");
  let bytes = 0;
  let body = "";
  await request.body.pipeTo(
    new WritableStream({
      write(chunk) {
        bytes += chunk.length;
        if (bytes > 16_384) throw new Error("request_too_large");
        body += decoder.decode(chunk, { stream: true });
      },
    }),
    { signal },
  );
  const data = JSON.parse(body + decoder.decode()) as {
    url?: unknown;
    frameLimit?: unknown;
  };
  const url = historyVideoURL(data.url);
  const frames = data.frameLimit;
  if (
    !url || typeof frames !== "number" || !Number.isInteger(frames) ||
    frames < 0 || frames > 6
  ) {
    throw new Error("invalid_request");
  }
  return { url, frameLimit: frames };
}

async function digest(value: string): Promise<Uint8Array> {
  return new Uint8Array(
    await crypto.subtle.digest("SHA-256", encoder.encode(value)),
  );
}

async function authorized(
  request: Request,
  expected: Uint8Array,
): Promise<boolean> {
  const authorization = request.headers.get("authorization") ?? "";
  if (authorization.length > 520 || !authorization.startsWith("Bearer ")) {
    return false;
  }
  const actual = await digest(authorization.slice(7));
  let difference = 0;
  for (let index = 0; index < expected.length; index++) {
    difference |= expected[index] ^ actual[index];
  }
  return difference === 0;
}

async function download(
  url: string,
  destination: string,
  signal: AbortSignal,
): Promise<void> {
  const response = await fetch(url, { signal, redirect: "error" });
  if (response.status === 429 || response.status >= 500) {
    await response.body?.cancel();
    throw new Error("upstream_retriable");
  }
  const type = response.headers.get("content-type")?.split(";")[0];
  const length = Number(response.headers.get("content-length"));
  if (
    !response.ok || !response.body || length > maxVideoBytes ||
    (type !== "video/mp4" && type !== "application/octet-stream")
  ) {
    await response.body?.cancel();
    throw new MediaUnavailable();
  }
  let bytes = 0;
  const stream = response.body.pipeThrough(
    new TransformStream<Uint8Array, Uint8Array>({
      transform(chunk, controller) {
        bytes += chunk.length;
        if (bytes > maxVideoBytes) throw new MediaUnavailable();
        controller.enqueue(chunk);
      },
    }),
  );
  const file = await Deno.open(destination, {
    createNew: true,
    write: true,
    mode: 0o600,
  });
  await stream.pipeTo(file.writable, { signal });
}

async function run(
  command: string,
  args: string[],
  signal: AbortSignal,
): Promise<Uint8Array> {
  const result = await new Deno.Command(command, {
    args,
    clearEnv: true,
    stdin: "null",
    stdout: "piped",
    stderr: "null",
    signal,
  }).output();
  signal.throwIfAborted();
  if (!result.success) throw new MediaUnavailable();
  return result.stdout;
}

function duration(value: string | undefined): number | null {
  const seconds = Number(value);
  return Number.isFinite(seconds) && seconds > 0 ? seconds : null;
}

function base64(bytes: Uint8Array): string {
  let binary = "";
  for (let offset = 0; offset < bytes.length; offset += 16_384) {
    binary += String.fromCharCode(...bytes.subarray(offset, offset + 16_384));
  }
  return btoa(binary);
}

async function readMedia(
  input: { url: string; frameLimit: number },
  temporaryRoot: string,
  model: string,
  signal: AbortSignal,
): Promise<HistoryMedia> {
  const directory = await Deno.makeTempDir({
    dir: temporaryRoot,
    prefix: "mira-history-",
  });
  try {
    const video = `${directory}/input.mp4`;
    await download(input.url, video, signal);
    const format = ["-protocol_whitelist", "file,pipe", "-f", "mov"];
    const probe = await run("ffprobe", [
      "-v",
      "error",
      ...format,
      "-show_entries",
      "format=duration:stream=codec_type,duration",
      "-of",
      "json",
      video,
    ], signal);
    const metadata = JSON.parse(decoder.decode(probe)) as {
      format?: { duration?: string };
      streams?: Array<{ codec_type?: string; duration?: string }>;
    };
    const videoStream = metadata.streams?.find(({ codec_type }) =>
      codec_type === "video"
    );
    if (!videoStream) throw new MediaUnavailable();
    const durationSeconds = duration(videoStream.duration) ??
      duration(metadata.format?.duration);
    if (input.frameLimit === 0 || durationSeconds === null) {
      return { durationSeconds, frames: [], transcript: "" };
    }

    const decode = ["-v", "error", "-nostdin", "-threads", "2", ...format];
    const frames: string[] = [];
    for (let index = 0; index < input.frameLimit; index++) {
      const offset = (durationSeconds * index / input.frameLimit).toFixed(4);
      const frame = await run("ffmpeg", [
        ...decode,
        "-ss",
        offset,
        "-i",
        video,
        "-map",
        "0:v:0",
        "-frames:v",
        "1",
        "-vf",
        "scale=480:480:force_original_aspect_ratio=decrease:force_divisible_by=2",
        "-c:v",
        "mjpeg",
        "-q:v",
        "6",
        "-f",
        "image2pipe",
        "pipe:1",
      ], signal);
      if (frame.length > 0 && frame.length <= 288_000) {
        frames.push(base64(frame));
      }
    }

    let transcript = "";
    if (metadata.streams?.some(({ codec_type }) => codec_type === "audio")) {
      const wav = `${directory}/spoken.wav`;
      const output = `${directory}/spoken`;
      await run("ffmpeg", [
        ...decode,
        "-i",
        video,
        "-map",
        "0:a:0",
        "-t",
        String(maxSampleSeconds),
        "-ac",
        "1",
        "-ar",
        "16000",
        "-c:a",
        "pcm_s16le",
        wav,
      ], signal);
      await run("whisper-cli", [
        "-m",
        model,
        "-f",
        wav,
        "-l",
        "auto",
        "-t",
        "4",
        "-np",
        "-sns",
        "-otxt",
        "-of",
        output,
      ], signal);
      transcript = (await Deno.readTextFile(`${output}.txt`)).trim().slice(
        0,
        6_000,
      );
    }
    return { durationSeconds, frames, transcript };
  } finally {
    await Deno.remove(directory, { recursive: true });
  }
}

const token = Deno.env.get("MIRA_HISTORY_MEDIA_TOKEN");
const temporaryRoot = Deno.env.get("MIRA_HISTORY_MEDIA_TMP");
const model = Deno.env.get("MIRA_HISTORY_WHISPER_MODEL");
if (
  !token || token.length < 32 || token.length > 512 ||
  !temporaryRoot?.startsWith("/") || !model?.startsWith("/")
) {
  throw new Error("history_media_worker_configuration");
}
if (
  !(await Deno.stat(temporaryRoot)).isDirectory ||
  !(await Deno.stat(model)).isFile
) {
  throw new Error("history_media_worker_paths");
}

const expected = await digest(token);
const port = Number(Deno.env.get("MIRA_HISTORY_MEDIA_PORT") ?? "8716");
let busy = false;

Deno.serve({ hostname: "127.0.0.1", port }, async (request) => {
  if (
    request.method !== "POST" || new URL(request.url).pathname !== "/extract"
  ) {
    return new Response(null, { status: 404 });
  }
  if (!(await authorized(request, expected))) {
    return new Response(null, { status: 401 });
  }
  if (busy) {
    return new Response(null, { status: 503, headers: { "Retry-After": "5" } });
  }
  busy = true;
  try {
    const timeout = AbortSignal.timeout(55_000);
    const signal = AbortSignal.any([request.signal, timeout]);
    const input = await readRequest(request, signal).catch(() => null);
    if (!input) return new Response(null, { status: 400 });
    const result = await readMedia(input, temporaryRoot, model, signal);
    return Response.json(result, { headers: { "Cache-Control": "no-store" } });
  } catch (error) {
    return new Response(null, {
      status: error instanceof MediaUnavailable ? 422 : 500,
    });
  } finally {
    busy = false;
  }
});
