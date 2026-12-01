export type AIProviderName = "deepseek" | "openai";

export type AIProviderConfig = {
  provider: AIProviderName;
  model: string;
  apiKey: string;
  baseURL?: string;
};

type EnvLike = { get: (name: string) => string | undefined };

const DEFAULT_DEEPSEEK_MODEL = "deepseek-v4-flash";
const DEFAULT_OPENAI_MODEL = "gpt-4.1-mini";
const DEFAULT_DEEPSEEK_BASE_URL = "https://api.deepseek.com";

export function resolveConfiguredProviders(env: EnvLike): AIProviderConfig[] {
  const deepSeekKey = env.get("DEEPSEEK_API_KEY")?.trim();
  const openAIKey = env.get("OPENAI_API_KEY")?.trim();
  const deepSeekModel = env.get("MCO_DEEPSEEK_MODEL")?.trim() ||
    DEFAULT_DEEPSEEK_MODEL;
  const openAIModel = env.get("MCO_OPENAI_MODEL")?.trim() ||
    DEFAULT_OPENAI_MODEL;
  const deepSeekBaseURL = env.get("MCO_DEEPSEEK_BASE_URL")?.trim() ||
    DEFAULT_DEEPSEEK_BASE_URL;

  const byName: Record<string, AIProviderConfig | undefined> = {
    deepseek: deepSeekKey
      ? {
        provider: "deepseek",
        model: deepSeekModel,
        apiKey: deepSeekKey,
        baseURL: deepSeekBaseURL,
      }
      : undefined,
    openai: openAIKey
      ? { provider: "openai", model: openAIModel, apiKey: openAIKey }
      : undefined,
  };

  const order = (env.get("MCO_AI_PROVIDER_ORDER") ?? "deepseek,openai")
    .split(",")
    .map((value) => value.trim().toLowerCase())
    .filter(Boolean);

  const providers: AIProviderConfig[] = [];
  for (const name of order) {
    const provider = byName[name];
    if (provider && !providers.some((item) => item.provider === provider.provider)) {
      providers.push(provider);
    }
  }
  return providers;
}
