import { test, type Device } from '@e2e-dev/mobile';
import { expect, type Screen } from 'e2e';
import { passiveLaunchArguments as launchArguments } from '../e2e.mira.config';
import { miraAIPermission, switchMiraTab } from './mira-e2-support';
import { dialogByText, scrollToControl, waitForMobileApp } from './mobile-support';

const bundleId = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';

async function openConsentStatus(screen: Screen, device: Device, override?: 'unknown' | 'allowed' | 'declined' | 'out-of-date') {
  await device.openApp(bundleId, {
    relaunch: true,
    launchArguments: override ? [...launchArguments, '-MCO_AI_CONSENT_OVERRIDE', override] : launchArguments,
  });
  await waitForMobileApp(screen);

  const alert = await dialogByText(screen, /Apple.Account Verification/);
  if (await alert.count() > 0) await alert.getByRole('button', 'Not Now', { exact: true }).tap();
  await switchMiraTab(screen, 'Profile');
  const permission = miraAIPermission(screen);
  await scrollToControl(screen, permission);
  await expect(permission).toHaveValue('Allowed');
}

test('Saved AI permission is allowed on a normal launch', { tags: ['@consent', '@phone-only'] }, async ({ app, screen, device }) => {
  await openConsentStatus(screen, device);
  await app.screenshot('profile-ai-permission-allowed');
});

for (const override of ['unknown', 'allowed', 'declined', 'out-of-date'] as const) {
  test(`M15 live Profile uses saved consent with the debug ${override} override`, { tags: ['@consent', '@phone-only'] }, async ({ app, screen, device }) => {
    await openConsentStatus(screen, device, override);
    await app.screenshot(`live-permission-ignores-${override}-override`);
  });
}
