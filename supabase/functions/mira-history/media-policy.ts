export function historyVideoURL(value: unknown): string | null {
  if (typeof value !== "string") return null;
  try {
    const url = new URL(value);
    if (url.protocol !== "https:" || url.username || url.password || url.port) {
      return null;
    }
    const host = url.hostname;
    return host.endsWith(".cdninstagram.com") || host.endsWith(".fbcdn.net")
      ? url.href
      : null;
  } catch {
    return null;
  }
}
