import { test } from '@e2e-dev/mobile';
import { expect } from 'e2e';
import { switchMiraTab } from './mira-e2-support';
import { scrollToControl, tapVisibleControl, waitForMobileApp } from './mobile-support';

test('Normal launch preserves AI permission and the connected Instagram account', { tags: ['@consent', '@insights', '@phone-only'] }, async ({ app, screen, device }) => {
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true, launchArguments: ['-MCO_QA_DISABLE_DAILY_NOTE', '1'],
  });
  await waitForMobileApp(screen);
  const alert = screen.getByRole('alert', /Apple.Account Verification/);
  if (await alert.count() > 0) {
    await alert.getByRole('button', 'Not Now', { exact: true }).tap();
  }
  await switchMiraTab(screen, 'Profile');
  const status = screen.getByText(/^(Allowed|Not decided yet|Not allowed yet|Review needed|Connect account)$/);
  await scrollToControl(screen, status);
  await app.screenshot('profile-ai-permission');
  const allowed = await screen.getByText('Allowed', { exact: true, visible: true }).count();
  expect(allowed).toBe(1);
  const insights = screen.getByTestId('mira.profile.insights');
  await scrollToControl(screen, insights, 'up');
  await app.screenshot('profile-instagram-insights');
  await tapVisibleControl(screen, insights);
  const handle = screen.getByText(/^@prateekranka\b/);
  await expect(handle).toBeVisible({ timeout: 30_000 }).catch(async error => {
    await app.screenshot('instagram-insights-unverified');
    throw error;
  });
  const followers = screen.getByText(/^Followers(?:,|$)/).first();
  await scrollToControl(screen, followers, 'up');
  await expect(followers).toBeVisible();
  const value = await followers.textContent();
  if (!/\d/.test(value ?? '')) {
    await expect(screen.getByText(/^\d[\d,.]*[KMB]?$/).first()).toBeVisible();
  }
  await app.screenshot('instagram-live-numbers');
  await scrollToControl(screen, handle);
  await app.screenshot('instagram-connected-prateekranka');
  await expect(screen.getByText('Sample data', { exact: true })).not.toBeVisible();
});
