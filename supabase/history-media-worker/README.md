# Mira history media worker

The Supabase history function calls this private worker for Reel length, frames, and speech. The worker downloads a Reel from a Meta media host. FFmpeg samples frames, FFprobe reads the length, and Whisper transcribes on the worker. The worker returns JPEG data and transcript text over HTTPS.

## Prepare the private runtime

1. Put Deno, `ffmpeg`, `ffprobe`, and `whisper-cli` on the worker's path.
2. Provision the multilingual Whisper `ggml-small.bin` model. Give the worker read access to the file.
3. Mount a dedicated RAM-backed directory with at least 96 MiB for temporary files. Give the worker write access.
4. Give the worker HTTPS egress to `*.cdninstagram.com` and `*.fbcdn.net`.
5. Set the worker environment values through the host's secret and configuration manager.

| Name | Value |
| --- | --- |
| `MIRA_HISTORY_MEDIA_TMP` | Absolute path to the writable RAM-backed directory |
| `MIRA_HISTORY_WHISPER_MODEL` | Absolute path to `ggml-small.bin` |
| `MIRA_HISTORY_MEDIA_PORT` | Loopback port for the HTTPS proxy. Default `8716`. |
| `MIRA_HISTORY_MEDIA_TOKEN` | Random shared secret with at least 32 characters |

Start the worker from the repository root:

```sh
deno run --no-prompt \
  --allow-env=MIRA_HISTORY_MEDIA_TMP,MIRA_HISTORY_WHISPER_MODEL,MIRA_HISTORY_MEDIA_PORT,MIRA_HISTORY_MEDIA_TOKEN \
  --allow-net \
  --allow-read="$MIRA_HISTORY_MEDIA_TMP,$MIRA_HISTORY_WHISPER_MODEL" \
  --allow-write="$MIRA_HISTORY_MEDIA_TMP" \
  --allow-run=ffmpeg,ffprobe,whisper-cli \
  supabase/history-media-worker/main.ts
```

Route HTTPS `POST /extract` to the loopback worker. Pass the Authorization header through the proxy. Disable request and response body logging. Give the route a 60-second timeout.

Set `MIRA_HISTORY_MEDIA_URL` in the history function's environment to the full HTTPS endpoint, including `/extract`. Set `MIRA_HISTORY_MEDIA_TOKEN` to the same shared secret. Keep both values on the server.

## Request limits

A request accepts up to 64 MiB of MP4 data, up to 6 JPEG frames, and speech from the first 180 seconds. A duration check uses the same download limit and skips frame and speech extraction. Each worker processes one request at a time. Results return after the worker removes its temporary files. The requested files live in RAM for the duration of the work. Provision the worker so it can complete an extraction within 55 seconds.

The worker accepts HTTPS media URLs from the two configured Meta host suffixes. Meta validates any media URL signature. It rejects redirects. The worker receives the media URL and frame limit from Mira. The worker sends frames and transcript text back to Mira. Whisper uses the local model, and only the note and summary calls use OpenAI.
