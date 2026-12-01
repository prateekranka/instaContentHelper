import { test, type Device } from '@e2e-dev/mobile';
import { expect, type Screen } from 'e2e';
import { passiveLaunchArguments as launchArguments } from '../e2e.mira.config';
import { switchMiraTab } from './mira-e2-support';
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
  await scrollToControl(screen, screen.getByText(/^(Account connected|Connect account)$/));
  await expect(screen.getByText('Account connected', { exact: true })).toBeVisible();
}

test('Saved AI permission is allowed on a normal launch', { tags: ['@consent', '@phone-only'] }, async ({ app, screen, device }) => {
  await openConsentStatus(screen, device);
  const allowed = screen.getByText('Allowed', { exact: true });
  await scrollToControl(screen, allowed);
  await expect(allowed).toBeVisible();
  await app.screenshot('profile-ai-permission-allowed');
});

for (const override of ['unknown', 'allowed', 'declined', 'out-of-date'] as const) {
  test(`M15 live Profile uses saved consent with the debug ${override} override`, { tags: ['@consent', '@phone-only'] }, async ({ app, screen, device }) => {
    await openConsentStatus(screen, device, override);
    const allowed = screen.getByText('Allowed', { exact: true });
    await scrollToControl(screen, allowed);
    await expect(allowed).toBeVisible();
    await app.screenshot(`live-permission-ignores-${override}-override`);
  });
}
