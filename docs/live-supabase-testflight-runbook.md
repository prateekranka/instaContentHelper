# Live Supabase and TestFlight Runbook

Use this when the live Supabase project and credentials are available.

## 1. Deploy live Supabase

Required:

```sh
export SUPABASE_PROJECT_REF=your-project-ref
export SUPABASE_ACCESS_TOKEN=your-cli-access-token
export SUPABASE_DB_PASSWORD=your-remote-db-password
```

Verify the token can see the live project before deploying:

```sh
supabase projects list
supabase orgs list
```

If both commands return empty lists, the token was created from an account that has no visible Supabase organizations/projects. Create the token from the Supabase account that owns the live project, or invite this account into the project organization before retrying.

Use `SUPABASE_DB_URL=postgresql://...` instead of `SUPABASE_DB_PASSWORD` if you prefer pushing migrations by direct database URL.

Optional, if function secrets are stored in a local env file:

```sh
export SUPABASE_SECRETS_ENV_FILE=/path/to/live-function-secrets.env
```

Deploy migrations and all ContentHelper Edge Functions:

```sh
scripts/deploy-live-supabase.sh | tee build-logs/live_supabase_deploy_$(date +%Y%m%d_%H%M%S).log
```

The script applies every pending migration (including any that landed out of timestamp order) and deploys every function folder under `supabase/functions/` that has an `index.ts`. To deploy only some functions, set `SUPABASE_FUNCTIONS="name-one name-two"`.

All functions deploy with JWT verification disabled because the app uses the publishable key plus `x-mco-device-token`; the service role key stays inside Edge Functions.

## 1b. Enable Sign in with Apple (native iOS)

For native `signInWithIdToken` only (no web OAuth), register the App ID as the Apple Client ID and allow Auth signups:

```sh
export SUPABASE_ACCESS_TOKEN=your-cli-access-token
export PROJECT_REF=zogvvrxhiwozjmufvddu

curl -X PATCH "https://api.supabase.com/v1/projects/$PROJECT_REF/config/auth" \
  -H "Authorization: Bearer $SUPABASE_ACCESS_TOKEN" \
  -H "Content-Type: application/json" \
  -d '{
    "disable_signup": false,
    "external_apple_enabled": true,
    "external_apple_client_id": "com.prateekranka.creatorcontenthelper",
    "external_apple_email_optional": true
  }'
```

Confirm Sign in with Apple is enabled on the App ID in Apple Developer (Capabilities). Native-only does not require a rotating Apple OAuth secret; add a Services ID + secret only if you later enable web OAuth.

## 2. Smoke the live app paths

The read/write boundary smoke scripts served the retired Pocket functions and were removed on 2026-12-01. Check live Mira behavior with the phone round in [Mira test rounds](mira-testing.md).

## 3. Rebuild live-configured TestFlight

Release builds now fail unless live Supabase bootstrap config is supplied.

```sh
MCO_SUPABASE_URL=https://your-project-ref.supabase.co \
MCO_SUPABASE_PUBLISHABLE_KEY=your-publishable-or-anon-key \
xcodebuild archive \
  -project CreatorContentOS.xcodeproj \
  -scheme CreatorContentOS \
  -configuration Release \
  -destination "generic/platform=iOS" \
  -archivePath build-logs/ContentHelper_Live.xcarchive \
  -jobs 1 \
  COMPILER_INDEX_STORE_ENABLE=NO \
  SWIFT_COMPILATION_MODE=wholemodule
```

Upload:

```sh
xcodebuild -exportArchive \
  -archivePath build-logs/ContentHelper_Live.xcarchive \
  -exportPath build-logs/testflight-live-upload \
  -exportOptionsPlist build-logs/ExportOptionsUpload.plist \
  -allowProvisioningUpdates \
  | tee build-logs/upload_testflight_live.log
```

After upload succeeds, pair Manager and Creator with fresh live invite codes and follow `docs/testflight-start-using-contenthelper.md`.
