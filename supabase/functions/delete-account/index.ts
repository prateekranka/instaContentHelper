// deno-lint-ignore-file no-explicit-any
import { createClient } from "jsr:@supabase/supabase-js@2";
import {
  ALL_DEVICE_ROLES,
  corsHeaders,
  jsonResponse,
  verifyDeviceSession,
} from "../_shared/device-auth.ts";

const SHOT_PICTURE_BUCKET = "mira-shot-pictures";
const LEGACY_THUMBNAIL_BUCKET = "storyboard-thumbnails";
const REMOVE_BATCH = 100;
const LIST_PAGE = 1000;

type DeleteAccountDependencies = {
  env?: { get: (name: string) => string | undefined };
  createAdminClient?: (url: string, key: string) => any;
  verifySession?: typeof verifyDeviceSession;
};

type DeleteAccountRequest = { confirm?: boolean };

export async function handleDeleteAccountRequest(
  request: Request,
  dependencies: DeleteAccountDependencies = {},
): Promise<Response> {
  if (request.method === "OPTIONS") {
    return new Response("ok", { headers: corsHeaders });
  }
  if (request.method !== "POST") {
    return jsonResponse({ error: "method_not_allowed" }, 405);
  }

  const env = dependencies.env ?? Deno.env;
  const supabaseURL = env.get("SUPABASE_URL");
  const serviceRoleKey = env.get("SUPABASE_SERVICE_ROLE_KEY");
  if (!supabaseURL || !serviceRoleKey) {
    return jsonResponse({ error: "missing_function_secrets" }, 500);
  }

  const createAdminClient = dependencies.createAdminClient ??
    ((url, key) =>
      createClient(url, key, {
        auth: { persistSession: false, autoRefreshToken: false },
      }));
  const admin = createAdminClient(supabaseURL, serviceRoleKey);
  const authResult = await (dependencies.verifySession ?? verifyDeviceSession)(
    request,
    admin,
    [...ALL_DEVICE_ROLES],
  );
  if ("response" in authResult) {
    return authResult.response;
  }

  let body: DeleteAccountRequest;
  try {
    body = await request.json();
  } catch {
    return jsonResponse({ error: "invalid_json" }, 400);
  }
  if (body?.confirm !== true) {
    return jsonResponse({ error: "invalid_delete_payload" }, 400);
  }

  const { session } = authResult;
  const { data: member, error: memberError } = await admin
    .from("members")
    .select("id,auth_user_id")
    .eq("id", session.memberID)
    .eq("workspace_id", session.workspaceID)
    .maybeSingle();
  if (memberError || !member) {
    return jsonResponse({ error: "member_lookup_failed" }, 500);
  }

  const authUserID: string | null = member.auth_user_id ?? null;
  const memberIDs = new Set<string>([session.memberID]);
  if (authUserID) {
    const { data: memberships, error: membershipsError } = await admin
      .from("members")
      .select("id")
      .eq("auth_user_id", authUserID);
    if (membershipsError || !Array.isArray(memberships)) {
      return jsonResponse({ error: "member_lookup_failed" }, 500);
    }
    for (const row of memberships) memberIDs.add(row.id);
  }
  const members = [...memberIDs];

  const { data: paths, error: pathsError } = await admin.rpc(
    "mira_account_deletion_paths",
    { p_members: members },
  );
  if (pathsError || !paths) {
    return jsonResponse({ error: "account_delete_failed" }, 500);
  }

  const shotPictures = stringList(paths.shot_pictures);
  if (!await removeObjects(admin, SHOT_PICTURE_BUCKET, shotPictures)) {
    return jsonResponse({ error: "account_delete_failed" }, 500);
  }
  for (const workspaceID of stringList(paths.workspaces)) {
    const legacy = await listObjects(admin, LEGACY_THUMBNAIL_BUCKET, workspaceID, 3);
    if (legacy) await removeObjects(admin, LEGACY_THUMBNAIL_BUCKET, legacy);
  }

  if (authUserID) {
    const { error: userError } = await admin.auth.admin.deleteUser(authUserID);
    if (userError && !isMissingUser(userError)) {
      return jsonResponse({ error: "account_delete_failed" }, 500);
    }
  }

  const { error: deleteError } = await admin.rpc("mira_delete_account", {
    p_members: members,
  });
  if (deleteError) {
    return jsonResponse({ error: "account_delete_failed" }, 500);
  }

  return jsonResponse({ deleted: true });
}

function stringList(value: unknown): string[] {
  if (!Array.isArray(value)) return [];
  return value.filter((item): item is string =>
    typeof item === "string" && item.length > 0
  );
}

function isMissingUser(error: any): boolean {
  const status = Number(error?.status ?? 0);
  const code = String(error?.code ?? "");
  return status === 404 || code === "user_not_found";
}

async function removeObjects(
  admin: any,
  bucket: string,
  paths: string[],
): Promise<boolean> {
  for (let start = 0; start < paths.length; start += REMOVE_BATCH) {
    const { error } = await admin.storage.from(bucket).remove(
      paths.slice(start, start + REMOVE_BATCH),
    );
    if (error) return false;
  }
  return true;
}

async function listObjects(
  admin: any,
  bucket: string,
  prefix: string,
  depth: number,
): Promise<string[] | null> {
  const found: string[] = [];
  for (let offset = 0;; offset += LIST_PAGE) {
    const { data, error } = await admin.storage.from(bucket).list(prefix, {
      limit: LIST_PAGE,
      offset,
    });
    if (error || !Array.isArray(data)) return found.length ? found : null;
    for (const item of data) {
      const path = `${prefix}/${item.name}`;
      if (item.id) {
        found.push(path);
      } else if (depth > 1) {
        const nested = await listObjects(admin, bucket, path, depth - 1);
        if (nested) found.push(...nested);
      }
    }
    if (data.length < LIST_PAGE) return found;
  }
}

if (import.meta.main) {
  Deno.serve((request) => handleDeleteAccountRequest(request));
}
