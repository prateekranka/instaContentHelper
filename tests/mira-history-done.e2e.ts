import { randomUUID } from 'node:crypto';
import { test, type Device } from '@e2e-dev/mobile';
import { expect, type Screen } from 'e2e';
import { d2FixtureArguments, fixtureSessionArguments, launchArguments } from '../e2e.mira.config';
import { dialogByText, expectFieldValue, scrollToControl, waitForMobileApp } from './mobile-support';

const bundleID = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';
const historyTags = ['@history', '@core'];
const historyControl = (screen: Screen, id: string) => screen.getByTestId(`mira.history.${id}`);
const firstHistoryPoint = 'Show the full exercise in the first shot.';

async function launchHistory(device: Device, screen: Screen, session: string) {
  await device.openApp(bundleID, { relaunch: true, launchArguments: [
    ...launchArguments, '-MCO_FORCE_FIXTURE_UI', '1', ...d2FixtureArguments,
    '-MCO_QA_SESSION', session, '-MCO_QA_HISTORY', '1',
  ] });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.count() === 1) {
    const notNow = verification.getByRole('button', 'Not Now', { exact: true });
    await expect(notNow).toHaveCount(1);
    await notNow.tap();
  }
}

function historySession() {
  const session = fixtureSessionArguments[1];
  if (!session) throw new Error('Set MIRA_E2E_FIXTURE_SESSION for E6.');
  return `${session}-${randomUUID()}`;
}

async function historyFixture(update: {
  begin?: boolean; finish?: boolean; done?: { posts: number; reels: number }; weekly?: 'same' | 'new';
}) {
  const address = process.env.MIRA_D2_FIXTURE_CONTROL;
  if (!address || !process.env.MIRA_E2E_D2_ENDPOINT) throw new Error('Set both D2 fixture endpoints for E6.');
  const response = await fetch(`${address}/control`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ scenario: 'E6', ...update }),
  });
  expect(response.ok).toBe(true);
}

async function allowHistory(screen: Screen) {
  await expect(historyControl(screen, 'consent')).toHaveCount(1);
  const allow = historyControl(screen, 'allow');
  await expect(allow).toHaveCount(1);
  await allow.tap();
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
}

async function openHistoryProfile(screen: Screen) {
  const profile = screen.getByTestId('mira.fixture.profile');
  await expect(profile).toHaveCount(1);
  await profile.tap();
}

async function showHistoryDone(screen: Screen, title: string, detail: string) {
  const done = historyControl(screen, 'done.title');
  await scrollToControl(screen, done);
  await expect(done).toHaveCount(1);
  await expect(done).toHaveText(title);
  const counts = historyControl(screen, 'done.detail');
  await expect(counts).toHaveCount(1);
  await expect(counts).toHaveText(detail);
}

async function expectNoHistoryCardOnHome(screen: Screen) {
  await openHistoryProfile(screen);
  await expect(historyControl(screen, 'profile.summary')).toHaveCount(1);
  const done = screen.getByRole('button', 'Done', { exact: true });
  await expect(done).toHaveCount(1);
  await done.tap();
  await expect(historyControl(screen, 'done.title')).not.toBeAttached();
}

test('E6 done card gives the Reel count and opens What works for you', { tags: historyTags, video: 'on' }, async ({ app, screen, device }) => {
  const session = historySession();
  await historyFixture({ begin: true, done: { posts: 212, reels: 20 } });
  await launchHistory(device, screen, session);
  await allowHistory(screen);
  await historyFixture({ finish: true });
  await launchHistory(device, screen, session);

  await showHistoryDone(screen, 'Mira finished watching your Reels.', 'She read 212 posts and watched 20 Reels.');
  const open = historyControl(screen, 'done.open');
  await scrollToControl(screen, open);
  await expect(open).toHaveCount(1);
  await expect(open).toHaveAccessibleName('See what works for you');
  await app.screenshot('e6-done-reels-home');
  await open.tap();
  await expect(historyControl(screen, 'summary')).toHaveCount(1);
  await expect(historyControl(screen, 'point.1')).toHaveText(firstHistoryPoint);
  await app.screenshot('e6-done-reels-summary');
  const close = historyControl(screen, 'summary.close');
  await expect(close).toHaveCount(1);
  await close.tap();
  await expect(historyControl(screen, 'done.title')).not.toBeAttached();
  await launchHistory(device, screen, session);
  await expectNoHistoryCardOnHome(screen);
});

test('E6 denied notifications leave a dismissible photos-only card and only new weekly points bring it back', { tags: historyTags }, async ({ app, screen, device }) => {
  const session = historySession();
  await historyFixture({ begin: true, done: { posts: 126, reels: 0 } });
  await launchHistory(device, screen, session);
  const reason = historyControl(screen, 'notification.reason');
  await scrollToControl(screen, reason);
  await expect(reason).toHaveCount(1);
  await expect(reason).toHaveText('Allow notifications so Mira can tell you when she’s done.');
  await app.screenshot('e6-notification-consent-reason');
  await allowHistory(screen);
  await historyFixture({ finish: true });
  await launchHistory(device, screen, session);

  await showHistoryDone(screen, 'Mira finished reading your posts.', 'She read 126 posts and watched 0 Reels.');
  const notNow = historyControl(screen, 'done.notNow');
  await scrollToControl(screen, notNow);
  await expect(notNow).toHaveCount(1);
  await app.screenshot('e6-done-photos-home');
  await notNow.tap();
  await expect(historyControl(screen, 'done.title')).not.toBeAttached();

  await historyFixture({ weekly: 'same' });
  await launchHistory(device, screen, session);
  await expectNoHistoryCardOnHome(screen);

  await historyFixture({ weekly: 'new' });
  await launchHistory(device, screen, session);
  await showHistoryDone(screen, 'Mira finished watching your Reels.', 'She read 0 posts and watched 5 Reels.');
});

test('E6 an empty Profile niche opens Ask Mira and saves the answer in the profile', { tags: historyTags }, async ({ app, screen, device }) => {
  const session = historySession();
  await historyFixture({ begin: true, done: { posts: 126, reels: 0 } });
  await launchHistory(device, screen, session);
  await allowHistory(screen);
  await historyFixture({ finish: true });
  await launchHistory(device, screen, session);
  await openHistoryProfile(screen);

  const niche = historyControl(screen, 'niche.open');
  await scrollToControl(screen, niche);
  await expect(niche).toHaveCount(1);
  await expect(niche).toHaveAccessibleName('Tell Mira your niche');
  await app.screenshot('e6-empty-niche-profile');
  await niche.tap();
  const input = historyControl(screen, 'niche.input');
  await expect(input).toHaveCount(1);
  await app.screenshot('e6-niche-input');
  await input.fill('HYROX training');
  const send = screen.getByRole('button', 'Send to Mira', { exact: true });
  await expect(send).toHaveCount(1);
  await send.tap();
  await expect(send).not.toBeAttached();
  await expect(niche).not.toBeAttached();
  const saved = screen.getByRole('textbox', 'Themes you care about', { exact: true });
  await scrollToControl(screen, saved);
  await expect(saved).toHaveCount(1);
  await expectFieldValue(saved, 'HYROX training');
});
