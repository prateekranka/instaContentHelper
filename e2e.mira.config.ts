import type { E2EConfig } from 'e2e';
import { mobile } from '@e2e-dev/mobile';
import { resolve } from 'node:path';

const bundleId = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';
const install = process.env.MIRA_E2E_INSTALL === '1' && Boolean(process.env.MIRA_E2E_FIXTURE_SESSION?.trim());
export const fixtureSessionArguments = process.env.MIRA_E2E_FIXTURE_SESSION
  ? ['-MCO_QA_SESSION', process.env.MIRA_E2E_FIXTURE_SESSION] : [];
export const launchArguments = ['-AppleLanguages', '(en)', '-AppleLocale', 'en_US', '-MCO_APPEARANCE', 'light'];
export const passiveLaunchArguments = [...launchArguments, '-MCO_QA_DISABLE_DAILY_NOTE', '1'];
export const d2FixtureArguments = process.env.MIRA_E2E_D2_ENDPOINT
  ? ['-MCO_QA_D2_ENDPOINT', process.env.MIRA_E2E_D2_ENDPOINT] : [];

export default {
  tests: ['tests/mira-journey.e2e.ts', 'tests/mira-tf1.e2e.ts', 'tests/mira-tf2.e2e.ts'],
  targets: [{
    name: 'mira-ios',
    engine: mobile({
      platform: 'ios',
      device: process.env.MIRA_E2E_DEVICE,
      session: process.env.MIRA_E2E_DRIVER_SESSION ?? 'mira-journey-verification',
      snapshot: 'full',
      videoTouches: false,
    }),
    app: {
      bundleId,
      ...(install ? { appPath: process.env.MIRA_E2E_APP } : {}),
      launchArguments: [...launchArguments, '-MCO_FORCE_FIXTURE_UI', '1', ...fixtureSessionArguments, ...d2FixtureArguments],
    },
  }],
  workers: 1,
  retries: 0,
  timeout: 600_000,
  actionTimeout: 25_000,
  assertionTimeout: 20_000,
  cleanupTimeout: 45_000,
  video: install ? 'off' : 'on',
  output: process.env.MIRA_E2E_OUTPUT ?? resolve('work/evidence/mira-journey'),
} satisfies E2EConfig;
