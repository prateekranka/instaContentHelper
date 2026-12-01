import { randomUUID } from 'node:crypto';
import { test, type Device } from '@e2e-dev/mobile';
import { expect, type Screen } from 'e2e';
import { d2FixtureArguments, fixtureSessionArguments, launchArguments } from '../e2e.mira.config';
import { miraAIPermission, openMiraAboutYou, openMiraReelsList, switchMiraTab } from './mira-e2-support';
import {
  closeKeyboard, dialogByText, expectFieldValue, scrollToControl, tapMenuItem, tapVisibleControl, waitForMobileApp,
} from './mobile-support';

const bundleId = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';
const tf2 = { tags: ['@tf2'] };
const text = (screen: Screen, name: string) => screen.getByText(name, { exact: true });
const button = (screen: Screen, name: string) => screen.getByRole('button', name, { exact: true, visible: true });
const field = (screen: Screen, name: string) => screen.getByRole('textbox', name, { exact: true });
const back = (screen: Screen) => screen.getByTestId('BackButton', { visible: true });
const about = (screen: Screen) => screen.getByTestId('mira.brand.aboutYou', { visible: true });

function session() {
  const prefix = fixtureSessionArguments[1]?.trim();
  if (!prefix) throw new Error('Set MIRA_E2E_FIXTURE_SESSION before running TF2');
  return `${prefix}-tf2-${randomUUID()}`;
}

async function open(device: Device, screen: Screen, options: {
  session: string; paired?: boolean; seed?: 'profile' | 'library'; look?: 'system';
}) {
  const args = launchArguments.slice(0, launchArguments.indexOf('-MCO_APPEARANCE'));
  if (options.paired && d2FixtureArguments.length !== 2) throw new Error('Set the local D2 fixture endpoint');
  await device.openApp(bundleId, {
    relaunch: true,
    launchArguments: [
      ...args,
      ...(options.look ? ['-MCO_APPEARANCE', options.look] : []),
      ...(options.paired
        ? [...d2FixtureArguments, '-MCO_QA_PAIRED_FIXTURE', '1', '-MCO_QA_INSTAGRAM_RESULTS', 'not-now']
        : ['-MCO_FORCE_FIXTURE_UI', '1']),
      '-MCO_QA_SESSION', options.session, '-MCO_QA_DISABLE_DAILY_NOTE', '1',
      ...(options.seed ? ['-MCO_QA_TF1_SEED', options.seed] : []),
    ],
  });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.count()) {
    await verification.getByRole('button', 'Not Now', { exact: true }).tap();
    await expect(verification).not.toBeVisible();
  }
}

async function writerStarts(request: string) {
  const endpoint = process.env.MIRA_D2_FIXTURE_CONTROL;
  if (!endpoint) throw new Error('Set MIRA_D2_FIXTURE_CONTROL before running TF2');
  const response = await fetch(`${endpoint}/control`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ scenario: 'TF2', request }),
  });
  expect(response.ok).toBe(true);
  return response.json();
}

async function requestIdea(screen: Screen, request: string) {
  const input = field(screen, 'What can you film today?');
  await scrollToControl(screen, input, 'either');
  await input.fill(request);
  await closeKeyboard(screen, input);
  await tapVisibleControl(screen, screen.getByTestId('mira.today.make'));
}

test('TF2 My Brand shows About you then Brand doc and Deals before All Reels', tf2, async ({ app, screen, device }) => {
  await open(device, screen, { session: session(), look: 'system' });
  await switchMiraTab(screen, 'My Brand');
  await expect(about(screen)).toBeVisible();
  const start = screen.getByTestId('mira.brand.start');
  const paste = screen.getByTestId('mira.deals.compose');
  const reels = button(screen, 'All Reels');
  const brandDoc = text(screen, 'Brand doc');
  const deals = screen.getByTestId('mira.brand.deals');
  for (const control of [about(screen), brandDoc, start, deals, paste]) {
    await expect(control).toHaveCount(1);
    await expect(control).toBeVisible();
  }
  const boxes = await Promise.all([about(screen), brandDoc, start, deals, paste].map(control => control.boundingBox()));
  for (let index = 1; index < boxes.length; index++) {
    expect(boxes[index]?.y ?? -1).toBeGreaterThan(boxes[index - 1]?.y ?? -1);
  }
  await app.screenshot('tf2-brand-empty');
  await scrollToControl(screen, reels, 'either');
  await expect(reels).toBeVisible();
});

test('TF2 About you keeps saved details and the writer stops after AI permission is turned off', tf2, async ({ app, screen, device }) => {
  const fixture = { session: session(), paired: true, seed: 'profile' as const };
  await open(device, screen, fixture);
  await switchMiraTab(screen, 'My Brand');
  await expect(about(screen)).toHaveValue('Mamta Sharma');
  await app.screenshot('tf2-brand-filled');
  await openMiraAboutYou(screen);
  const name = field(screen, 'Your name');
  await expectFieldValue(name, 'Mamta Sharma');
  await expectFieldValue(field(screen, 'Themes you care about'), 'Strength and fitness');
  await expect(button(screen, 'Hindi and Hinglish writing, Devanagari')).toBeVisible();
  await app.screenshot('tf2-about-you');
  await name.fill('Mamta Rao');
  await expectFieldValue(name, 'Mamta Rao');
  await back(screen).tap();
  await switchMiraTab(screen, 'Profile');
  await expect(name).toHaveCount(0);
  await tapVisibleControl(screen, miraAIPermission(screen));
  await tapVisibleControl(screen, button(screen, 'Allow AI partners'));
  await expect(miraAIPermission(screen)).toHaveValue('Allowed');
  await app.screenshot('tf2-profile');
  const turnOff = button(screen, 'Turn off AI permission');
  await tapVisibleControl(screen, miraAIPermission(screen));
  await expect(turnOff).toBeVisible();
  await app.screenshot('tf2-ai-permission-allowed');

  await open(device, screen, fixture);
  await openMiraAboutYou(screen);
  await expectFieldValue(name, 'Mamta Rao');
  await back(screen).tap();
  await switchMiraTab(screen, 'Home');
  const request = `Film a strength Reel ${randomUUID().slice(0, 8)}`;
  await requestIdea(screen, request);
  const pick = screen.getByTestId('mira.pick.title');
  await scrollToControl(screen, pick, 'either');
  await expect(pick).toHaveText('A quiet breakfast');
  await expect.poll(() => writerStarts(request)).toMatchObject([{
    operation: 'pickIdea',
    profile: {
      name: 'Mamta Rao', themes: 'Strength and fitness', audience: 'Women who train',
      language: 'Hinglish', writingSystem: 'Devanagari', tone: 'Friendly and calm',
      avoid: 'No quick fixes', samples: 'One small step at a time', solo: false,
    },
  }]);

  await switchMiraTab(screen, 'Profile');
  await tapVisibleControl(screen, miraAIPermission(screen));
  await expect(turnOff).toBeVisible();
  await tapVisibleControl(screen, turnOff);
  await expect(miraAIPermission(screen)).toHaveValue('Not allowed');

  await open(device, screen, fixture);
  await switchMiraTab(screen, 'Home');
  const blocked = `Film a different strength Reel ${randomUUID().slice(0, 8)}`;
  await requestIdea(screen, blocked);
  const blockedByConsent = screen.getByTestId('mira.today.aiPermissionNeeded');
  await scrollToControl(screen, blockedByConsent, 'either');
  await expect(blockedByConsent).toHaveText('Allow AI to write ideas first');
  expect(await writerStarts(blocked)).toEqual([]);
});

test('TF2 Look opens a single menu and the legal pages have placeholders', tf2, async ({ app, screen, device }) => {
  const fixture = { session: session() };
  await open(device, screen, { ...fixture, look: 'system' });
  await switchMiraTab(screen, 'Profile');
  await expect(screen.getByTestId('mira.profile.insights')).toBeVisible();
  await expect(screen.getByTestId('mira.history.profile.summary')).toBeVisible();
  const look = screen.getByTestId('mira.profile.look');
  await expect(look).toHaveCount(1);
  await expect(look).toHaveValue('Phone');
  await tapVisibleControl(screen, look);
  await expect(text(screen, 'Light')).toBeVisible();
  await expect(text(screen, 'Dark')).toBeVisible();
  await app.screenshot('tf2-look-menu');
  await tapMenuItem(screen, 'Dark');

  for (const selection of ['Dark', 'Light', 'Phone'] as const) {
    await open(device, screen, fixture);
    await switchMiraTab(screen, 'Profile');
    await expect(look).toHaveValue(selection);
    if (selection !== 'Phone') {
      await tapVisibleControl(screen, look);
      await tapMenuItem(screen, selection === 'Dark' ? 'Light' : 'Phone');
    }
  }
  await expect(screen.getByTestId('mira.profile.cameraVoice')).toBeVisible();
  for (const title of ['Privacy policy', 'Terms']) {
    await tapVisibleControl(screen, text(screen, title));
    await expect(screen.getByTestId(title, { visible: true }).getByText(title, { exact: true })).toBeVisible();
    await expect(text(screen, 'Coming soon')).toBeVisible();
    await back(screen).tap();
  }
});

test('TF2 rename from the Reel title keeps the same Reel', tf2, async ({ screen, device }) => {
  await open(device, screen, { session: session(), seed: 'library' });
  await switchMiraTab(screen, 'My Brand');
  await openMiraReelsList(screen);
  for (const title of ['Rename', 'Delete', 'Archive']) await expect(button(screen, title)).toHaveCount(0);

  const row = screen.getByTestId('mira.reels.row.0F1F1000-0000-4000-8000-000000000001');
  await expect(row).toHaveAccessibleName('Sample Reel 1');
  await scrollToControl(screen, row, 'either');
  await row.longPress();
  const archiveItem = screen.getByRole('menuitem', 'Archive', { exact: true, visible: true });
  await expect.poll(async () => await archiveItem.count() + await button(screen, 'Archive').count()).toBe(1);
  await tapMenuItem(screen, 'Delete');
  const confirmDelete = await dialogByText(screen, 'Delete this Reel?');
  await expect(confirmDelete).toHaveCount(1);
  await confirmDelete.getByRole('button', 'Cancel', { exact: true }).tap();
  await expect(confirmDelete).not.toBeVisible();
  await tapVisibleControl(screen, row);
  const title = screen.getByTestId('mira.reel.rename', { visible: true });
  await expect(title).toHaveAccessibleName('Sample Reel 1');
  await title.tap();
  const name = screen.getByPlaceholder('Project name', { exact: true, visible: true });
  await expectFieldValue(name, 'Sample Reel 1');
  await name.fill('My strength routine');
  await closeKeyboard(screen, name);
  await tapVisibleControl(screen, button(screen, 'Save name'));
  await expect(title).toHaveAccessibleName('My strength routine');
  await back(screen).tap();
  await openMiraReelsList(screen);
  await expect(row).toHaveAccessibleName('My strength routine');
  await expect(screen.getByTestId(/^mira\.reels\.row\./)).toHaveCount(5);
});
