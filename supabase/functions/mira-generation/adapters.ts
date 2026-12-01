import { readCompletion } from "./stream.ts";
import {
  type AIProviderConfig,
  resolveConfiguredProviders,
} from "../_shared/ai-providers.ts";

type Env = { get(name: string): string | undefined };

type JsonGenerationRequest = {
  system: string;
  input: unknown;
  schema: Record<string, unknown>;
  signal: AbortSignal;
  onText?: (delta: string) => Promise<void>;
  imageDataURLs?: string[];
};

export interface MiraGenerationAdapter {
  readonly supportsStructuredSchema: boolean;
  generateJson(request: JsonGenerationRequest): Promise<unknown>;
}

function completionAdapter(
  provider: AIProviderConfig,
  model: string,
  reasoningEffort: string | undefined,
  fetchFn: typeof fetch,
): MiraGenerationAdapter {
  return {
    supportsStructuredSchema: provider.provider === "openai",
    async generateJson(
      { system, input, schema, signal, onText, imageDataURLs },
    ) {
      const stream = provider.provider === "openai";
      if (imageDataURLs?.length && (!stream || imageDataURLs.length > 6)) {
        throw Error("provider_images_unavailable");
      }
      const text = JSON.stringify(input);
      const content = imageDataURLs?.length
        ? [
          { type: "text", text },
          ...imageDataURLs.map((url) => ({
            type: "image_url",
            image_url: { url, detail: "low" },
          })),
        ]
        : text;
      const base = provider.provider === "openai"
        ? "https://api.openai.com/v1"
        : (provider.baseURL ?? "https://api.deepseek.com").replace(/\/$/, "");
      const response = await fetchFn(base + "/chat/completions", {
        method: "POST",
        headers: {
          Authorization: `Bearer ${provider.apiKey}`,
          "Content-Type": "application/json",
        },
        signal,
        body: JSON.stringify({
          model,
          ...(stream ? { stream: true } : {}),
          messages: [{ role: "system", content: system }, {
            role: "user",
            content,
          }],
          response_format: provider.provider === "openai"
            ? {
              type: "json_schema",
              json_schema: { name: "mira_artifact", strict: false, schema },
            }
            : { type: "json_object" },
          ...(provider.provider === "openai" && /^(gpt-[5-9]|o\d)/.test(model)
            ? {
              max_completion_tokens: 7000,
              ...(reasoningEffort === "none"
                ? {}
                : { reasoning_effort: reasoningEffort || "low" }),
            }
            : { max_tokens: 7000 }),
        }),
      });
      if (!response.ok) {
        if (response.status === 429 || response.status >= 500) {
          throw Error("transient_provider_error");
        }
        const detail = await response.json().catch(() => null);
        const reason = [detail?.error?.code, detail?.error?.param]
          .filter((part) => typeof part === "string" && part.length > 0)
          .map((part) =>
            String(part).replace(/[^a-zA-Z0-9_.-]/g, "").slice(0, 60)
          )
          .join(" ");
        throw Error(
          `provider_request_rejected ${response.status}${
            reason ? ` ${reason}` : ""
          }`,
        );
      }
      if (stream) return await readCompletion(response, onText);
      const body = await response.json();
      const result = body.choices?.[0]?.message?.content;
      if (typeof result !== "string") throw Error("invalid_provider_response");
      return JSON.parse(result);
    },
  };
}

function geminiAdapter(
  apiKey: string,
  model: string,
  fetchFn: typeof fetch,
): MiraGenerationAdapter {
  return {
    supportsStructuredSchema: true,
    async generateJson({ system, input, schema, signal, imageDataURLs }) {
      const userParts: Array<Record<string, unknown>> = [
        { text: JSON.stringify(input) },
      ];
      if (imageDataURLs?.length) {
        if (imageDataURLs.length > 6) throw Error("provider_images_unavailable");
        for (const url of imageDataURLs) {
          const match = /^data:(image\/[a-zA-Z0-9.+-]+);base64,(.+)$/.exec(url);
          if (!match) throw Error("provider_images_unavailable");
          userParts.push({
            inlineData: { mimeType: match[1], data: match[2] },
          });
        }
      }
      const response = await fetchFn(
        `https://generativelanguage.googleapis.com/v1beta/models/${model}:generateContent`,
        {
          method: "POST",
          headers: {
            "x-goog-api-key": apiKey,
            "Content-Type": "application/json",
          },
          signal,
          body: JSON.stringify({
            systemInstruction: { parts: [{ text: system }] },
            contents: [{
              role: "user",
              parts: userParts,
            }],
            generationConfig: {
              responseMimeType: "application/json",
              responseJsonSchema: schema,
              maxOutputTokens: 7000,
            },
          }),
        },
      );
      if (!response.ok) {
        throw Error(
          response.status === 429 || response.status >= 500
            ? "transient_provider_error"
            : "provider_request_rejected",
        );
      }
      const body = await response.json();
      const parts = body.candidates?.[0]?.content?.parts;
      if (!Array.isArray(parts)) throw Error("invalid_provider_response");
      const content = parts
        .map((part: unknown) => {
          if (!part || typeof part !== "object" || !("text" in part)) return "";
          return typeof part.text === "string" ? part.text : "";
        })
        .join("");
      if (!content) throw Error("invalid_provider_response");
      return JSON.parse(content);
    },
  };
}

export function resolveMiraGenerationAdapter(
  env: Env,
  fetchFn: typeof fetch = fetch,
): MiraGenerationAdapter {
  const selected = env.get("MIRA_AI_PROVIDER")?.trim().toLowerCase();
  if (selected === "gemini") {
    const apiKey = env.get("GEMINI_API_KEY")?.trim();
    const model = env.get("MIRA_GEMINI_MODEL")?.trim() ||
      env.get("MIRA_MODEL")?.trim();
    if (!apiKey || !model || !/^[a-zA-Z0-9._-]+$/.test(model)) {
      throw Error("provider_not_configured");
    }
    return geminiAdapter(apiKey, model, fetchFn);
  }
  if (selected && selected !== "openai" && selected !== "deepseek") {
    throw Error("provider_not_configured");
  }
  const providerEnv = selected
    ? {
      get: (name: string) =>
        name === "MCO_AI_PROVIDER_ORDER" ? selected : env.get(name),
    }
    : env;
  const provider = resolveConfiguredProviders(providerEnv)[0];
  if (!provider) throw Error("provider_not_configured");
  const model = env.get("MIRA_MODEL")?.trim() || provider.model;
  const reasoningEffort = env.get("MIRA_REASONING_EFFORT")?.trim().toLowerCase();
  return completionAdapter(provider, model, reasoningEffort, fetchFn);
}
