export type SupabaseAdminClient = {
  from: (table: string) => any;
};

export type VerifiedDeviceSession = {
  deviceInstallationID: string;
  workspaceID: string;
  memberID: string;
  role: string;
};

/** Roles that may read, edit, and generate creator content (legacy owner/editor included). */
export const CONTENT_CREATOR_ROLES = ["owner", "editor", "creator"] as const;

export const ALL_DEVICE_ROLES = [
  ...CONTENT_CREATOR_ROLES,
  "scout",
] as const;

export async function verifyDeviceSession(
  request: Request,
  admin: SupabaseAdminClient,
  allowedRoles: string[],
): Promise<{ session: VerifiedDeviceSession } | { response: Response }> {
  const deviceToken = request.headers.get("x-mco-device-token")?.trim();

  if (!deviceToken) {
    return { response: jsonResponse({ error: "missing_device_token" }, 401) };
  }

  const tokenHash = await sha256Hex(deviceToken);
  const { data: installation, error: installationError } = await admin
    .from("device_installations")
    .select("id, workspace_id, member_id, revoked_at, last_seen_at")
    .eq("token_hash", tokenHash)
    .is("revoked_at", null)
    .maybeSingle();

  if (installationError) {
    return { response: jsonResponse({ error: "device_lookup_failed" }, 500) };
  }

  if (!installation) {
    return { response: jsonResponse({ error: "invalid_device_token" }, 401) };
  }

  const { data: member, error: memberError } = await admin
    .from("members")
    .select("id, workspace_id, role, status")
    .eq("id", installation.member_id)
    .eq("workspace_id", installation.workspace_id)
    .eq("status", "active")
    .maybeSingle();

  if (memberError) {
    return { response: jsonResponse({ error: "member_lookup_failed" }, 500) };
  }

  if (!member || !allowedRoles.includes(member.role)) {
    return { response: jsonResponse({ error: "role_not_allowed" }, 403) };
  }

  const lastSeenMs = installation.last_seen_at ? Date.parse(installation.last_seen_at) : NaN;
  if (!Number.isFinite(lastSeenMs) || Date.now() - lastSeenMs >= 10 * 60_000) {
    await admin
      .from("device_installations")
      .update({ last_seen_at: new Date().toISOString() })
      .eq("id", installation.id);
  }

  return {
    session: {
      deviceInstallationID: installation.id,
      workspaceID: installation.workspace_id,
      memberID: member.id,
      role: member.role,
    },
  };
}

/**
 * Confirms the creator belongs to the verified session's workspace and is active.
 * Returns an error `Response` to short-circuit, or `null` when authorized.
 */
export async function assertCreator(
  admin: SupabaseAdminClient,
  session: VerifiedDeviceSession,
  creatorID: string,
): Promise<Response | null> {
  const { data: creator, error } = await admin
    .from("creators")
    .select("id")
    .eq("id", creatorID)
    .eq("workspace_id", session.workspaceID)
    .eq("status", "active")
    .maybeSingle();

  if (error) {
    return jsonResponse({ error: "creator_lookup_failed" }, 500);
  }
  if (!creator) {
    return jsonResponse({ error: "creator_not_found" }, 404);
  }
  return null;
}

export async function sha256Hex(value: string): Promise<string> {
  const bytes = new TextEncoder().encode(value);
  const digest = await crypto.subtle.digest("SHA-256", bytes);
  return Array.from(new Uint8Array(digest))
    .map((byte) => byte.toString(16).padStart(2, "0"))
    .join("");
}

export function jsonResponse(
  body: Record<string, unknown>,
  status = 200,
): Response {
  return new Response(JSON.stringify(body), {
    status,
    headers: {
      ...corsHeaders,
      "Content-Type": "application/json",
    },
  });
}

export const corsHeaders = {
  "Access-Control-Allow-Origin": "*",
  "Access-Control-Allow-Headers":
    "authorization, x-client-info, apikey, content-type, x-mco-device-token",
  "Access-Control-Allow-Methods": "POST, OPTIONS",
};
