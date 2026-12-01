import { randomUUID } from 'node:crypto';
import { test, type Device } from '@e2e-dev/mobile';
import { expect, type Locator, type Screen } from 'e2e';
import { d2FixtureArguments, fixtureSessionArguments, launchArguments } from '../e2e.mira.config';
import { miraTabControl, openMiraAboutYou } from './mira-e2-support';
import {
  backOut, dialogByText, expectFieldValue, mobileScrollViews, scrollToControl, tapMenuItem, tapVisibleControl, waitForMobileApp,
} from './mobile-support';

const bundleId = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';
const tf1 = { tags: ['@tf1'] };
const core = { tags: ['@tf1', '@core'] };
const titles = ['Sample Reel 1', 'Sample Reel 2', 'Sample Reel 3', 'Sample Reel 4', 'Sample Reel 5'];
const dealTitle = 'Peak Sip';
const button = (screen: Screen, name: string) => screen.getByRole('button', name, { exact: true, visible: true });
const text = (screen: Screen, name: string) => screen.getByText(name, { exact: true });
const homeReel = (screen: Screen, index: number) => text(screen, titles[index]);
const listReel = (screen: Screen, index: number) => screen.getByTestId(`mira.reels.row.0F1F1000-0000-4000-8000-00000000000${index + 1}`);
const inProgress = (screen: Screen) => screen.getByTestId('mira.home.inProgress');
const deals = (screen: Screen) => screen.getByTestId('mira.brand.deals');
const selectControl = (screen: Screen) => screen.getByTestId('mira.reels.select', { visible: true });
const seeAll = (screen: Screen, count = titles.length) => button(screen, `See all ${count} Reels`);
const archiveUndo = (screen: Screen) => screen.getByTestId('mira.reels.undo', { visible: true });

function fixtureSession() {
  const prefix = fixtureSessionArguments[1]?.trim();
  if (!prefix) throw new Error('Set MIRA_E2E_FIXTURE_SESSION before running TF1');
  return `${prefix}-tf1-${randomUUID()}`;
}

async function open(
  device: Device, screen: Screen, options: { seed?: string; session?: string; extra?: string[] } = {},
) {
  const { seed, session = fixtureSession(), extra = [] } = options;
  await device.openApp(bundleId, {
    relaunch: true,
    launchArguments: [
      ...launchArguments, '-MCO_FORCE_FIXTURE_UI', '1', ...d2FixtureArguments,
      '-MCO_QA_SESSION', session, ...(seed ? ['-MCO_QA_TF1_SEED', seed] : []), ...extra,
    ],
  });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.count()) {
    await verification.getByRole('button', 'Not Now', { exact: true }).tap();
    await expect(verification).not.toBeVisible();
  }
}

async function fixture(scenario: 'E5' | 'E6', update: Record<string, string | boolean> = {}) {
  const control = process.env.MIRA_D2_FIXTURE_CONTROL;
  if (!control || !process.env.MIRA_E2E_D2_ENDPOINT) throw new Error('Set both D2 fixture endpoints for TF1');
  const response = await fetch(`${control}/control`, {
    method: 'POST',
    headers: { 'Content-Type': 'application/json' },
    body: JSON.stringify({ scenario, ...update }),
  });
  expect(response.ok).toBe(true);
  return response.json();
}

async function openTab(screen: Screen, title: string) {
  await (await miraTabControl(screen, title)).tap();
}

async function openAll(screen: Screen, count = titles.length) {
  const control = seeAll(screen, count);
  const box = await scrollToControl(screen, control);
  await expect(control).toHaveCount(1);
  await expect(control).toBeEnabled();
  await screen.tapAt({ x: box.x + Math.min(72, box.width / 2), y: box.y + box.height / 2 });
  await expect(selectControl(screen)).toBeVisible();
}

async function bounds(control: Locator) {
  const box = await control.boundingBox();
  if (!box) throw new Error('Control has no visible bounds');
  return box;
}

async function deletePrompt(screen: Screen, count = 1) {
  const title = count === 1 ? 'Delete this Reel?' : `Delete these ${count} Reels?`;
  await expect(text(screen, title)).toBeVisible();
  await expect(text(screen, "You can't undo this")).toBeVisible();
  const dialog = await dialogByText(screen, title);
  await expect(dialog).toHaveCount(1);
  return dialog;
}

async function swipeHomeReel(screen: Screen, direction: 'left' | 'right') {
  const title = homeReel(screen, 0);
  await scrollToControl(screen, title, 'either');
  const { y, height } = await bounds(title);
  await expect(title).toHaveCount(1);
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  const { x, width } = await bounds(tabs);
  const left = x + width * 0.12;
  const right = x + width * 0.88;
  const centerY = y + height / 2;
  await screen.swipe({
    from: { x: direction === 'left' ? right : left, y: centerY },
    to: { x: direction === 'left' ? left : right, y: centerY },
  });
}

async function finishSwipe(screen: Screen, result: Locator, action: string) {
  const revealed = button(screen, action);
  await expect.poll(async () => await result.isVisible() || await revealed.isVisible()).toBe(true);
  if (!await result.isVisible()) await revealed.tap();
}

async function archiveFilter(screen: Screen) {
  const label = screen.getByTestId('mira.reels.archived', { visible: true });
  const native = screen.getByRole('switch', /^[01]$/, { visible: true });
  await expect(label).toHaveCount(1);
  if (await native.count() === 1) await native.tap();
  else await label.tap();
}

async function selectRow(screen: Screen, index: number) {
  const row = listReel(screen, index);
  await tapVisibleControl(screen, row);
  await expect(row).toBeSelected();
}

async function openDealsList(screen: Screen) {
  await scrollToControl(screen, deals(screen), 'either');
  await expect(deals(screen)).toHaveCount(1);
  await expect(deals(screen)).toHaveText('Deals');
}

async function observeHomeOrder(screen: Screen, controls: Locator[]) {
  await scrollToControl(screen, controls[0], 'up');
  const feed = (await mobileScrollViews(screen)).filter({ has: controls[0] });
  await expect(feed).toHaveCount(1);
  const frame = await bounds(feed);
  const ask = await bounds(screen.getByTestId('mira.ask.home'));
  const top = Math.max(0, frame.y);
  const bottom = Math.min(frame.y + frame.height, ask.y);
  const height = bottom - top;
  expect(height).toBeGreaterThan(0);
  const x = frame.x + frame.width / 2;
  let next = 0;
  for (let page = 0; page < 30; page += 1) {
    const rows = await Promise.all(controls.map(async (control, index) => {
      const matches = await control.count();
      expect(matches).toBeLessThanOrEqual(1);
      if (!matches) return [];
      const box = await bounds(control);
      const middle = box.y + box.height / 2;
      return box.height > 0 && middle >= top && middle < bottom ? [{ index, y: middle }] : [];
    }));
    for (const row of rows.flat().sort((a, b) => a.y - b.y)) {
      if (row.index < next) continue;
      expect(row.index).toBe(next);
      next += 1;
    }
    if (next === controls.length) return;
    await screen.swipe({
      from: { x, y: top + height * 0.72 },
      to: { x, y: top + height * 0.46 },
    });
  }
  expect(next).toBe(controls.length);
}

test('TF1 puts Home, My Brand and Profile in tab order', core, async ({ screen, device }) => {
  await open(device, screen);
  const tabs = await Promise.all(['Home', 'My Brand', 'Profile'].map(name => miraTabControl(screen, name)));
  const boxes = await Promise.all(tabs.map(bounds));
  expect(boxes[0].x).toBeLessThan(boxes[1].x);
  expect(boxes[1].x).toBeLessThan(boxes[2].x);
  const tabBar = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  await expect(tabBar.getByRole('tab', 'Deals', { exact: true })).toHaveCount(0);
  await expect(tabBar.getByRole('button', 'Deals', { exact: true })).toHaveCount(0);
  const navBar = screen.getByRole('navigation', { visible: true });
  await expect(navBar.getByText('Home', { exact: true })).toHaveCount(0);
  await openTab(screen, 'My Brand');
  await expect(screen.getByTestId('mira.ask.brand')).toBeVisible();
  await expect(navBar.getByText('My Brand', { exact: true })).toHaveCount(0);
});

test('TF1 About you saves a typed change on tab switch and restores it after relaunch', {
  tags: [...core.tags, '@tf2'],
}, async ({ app, screen, device }) => {
  const session = fixtureSession();
  await open(device, screen, { session });
  await openMiraAboutYou(screen);
  const name = screen.getByRole('textbox', 'Your name', { exact: true });
  await scrollToControl(screen, name);
  await expect(name).toHaveCount(1);
  await name.fill('Mira sample creator');
  await expectFieldValue(name, 'Mira sample creator');
  await backOut(screen);
  await openTab(screen, 'Home');
  await openMiraAboutYou(screen);
  await scrollToControl(screen, name);
  await expectFieldValue(name, 'Mira sample creator');
  await expect(button(screen, 'Done')).toHaveCount(0);
  await app.screenshot('tf1-about-you');
  await name.fill('Mira background sample');
  await device.home();
  await open(device, screen, { session });
  await openMiraAboutYou(screen);
  await scrollToControl(screen, name);
  await expectFieldValue(name, 'Mira background sample');
});

test('TF1 Home shows insights, today, work, deals, history and post results in order', tf1, async ({ app, screen, device }) => {
  await fixture('E5', { begin: true, action: 'makeIdea' });
  await fixture('E6', { begin: true });
  await open(device, screen, {
    seed: 'library',
    extra: ['-MCO_QA_E5_NOTE', '1', '-MCO_QA_INSTAGRAM_RESULTS', 'allow', '-MCO_QA_HISTORY', '1'],
  });
  await screen.getByTestId('mira.history.allow').tap();
  await expect(screen.getByTestId('mira.history.consent')).not.toBeAttached();
  const progress = text(screen, "How you're doing");
  await expect(progress).toBeVisible();
  await app.screenshot('tf1-home-insights');
  await tapVisibleControl(screen, screen.getByTestId('mira.home.dailyNote.action'));
  const pick = screen.getByTestId('mira.pick.title');
  await scrollToControl(screen, pick);
  await expect(pick).toHaveText('A quiet breakfast');
  await observeHomeOrder(screen, [
    progress,
    text(screen, 'Mira noticed'),
    text(screen, 'My pick for you'),
    inProgress(screen),
    text(screen, 'Open deals'),
    screen.getByTestId('mira.history.home.progress'),
    text(screen, 'What worked'),
  ]);
});

test('TF1 Home shows three newest Reels and See all opens the complete list', { ...core, video: 'on' }, async ({ app, screen, device }) => {
  await open(device, screen, { seed: 'library' });
  await scrollToControl(screen, inProgress(screen));
  await expect(inProgress(screen)).toBeVisible();
  await app.screenshot('tf1-home');
  for (const index of [0, 1, 2]) {
    const card = homeReel(screen, index);
    const box = await scrollToControl(screen, card);
    await expect(card).toHaveCount(1);
    if (index > 0) expect((await bounds(homeReel(screen, index - 1))).y).toBeLessThan(box.y);
  }
  const allBox = await scrollToControl(screen, seeAll(screen));
  const third = await bounds(homeReel(screen, 2));
  expect(third.y).toBeGreaterThanOrEqual(0);
  expect(third.y + third.height).toBeLessThan(allBox.y);
  await expect(homeReel(screen, 3)).toHaveCount(0);
  await expect(homeReel(screen, 4)).toHaveCount(0);
  await openAll(screen);
  await expect(listReel(screen, 0)).toBeVisible();
  await app.screenshot('tf1-see-all');
  for (const index of [0, 1, 2, 3, 4]) {
    const row = listReel(screen, index);
    const box = await scrollToControl(screen, row);
    await expect(row).toHaveCount(1);
    if (index > 0) expect((await bounds(listReel(screen, index - 1))).y).toBeLessThan(box.y);
  }
  await selectControl(screen).tap();
  await selectRow(screen, 4);
  await app.screenshot('tf1-select');
  await selectControl(screen).tap();
  await expect(selectControl(screen)).toHaveAccessibleName('Select');
});

test('TF1 swipe left asks before deleting a Home Reel', tf1, async ({ screen, device }) => {
  await open(device, screen, { seed: 'library' });
  for (const decision of ['Cancel', 'Delete']) {
    await swipeHomeReel(screen, 'left');
    await finishSwipe(screen, text(screen, 'Delete this Reel?'), 'Delete');
    const dialog = await deletePrompt(screen);
    await dialog.getByRole('button', decision, { exact: true }).tap();
    await expect(dialog).not.toBeVisible();
    if (decision === 'Cancel') await expect(homeReel(screen, 0)).toBeVisible();
  }
  await expect(homeReel(screen, 0)).not.toBeAttached();
  await openAll(screen, 4);
  await expect(listReel(screen, 1)).toBeVisible();
  await expect(listReel(screen, 0)).toHaveCount(0);
});

test('TF1 swipe right archives a Home Reel and Undo restores it', tf1, async ({ screen, device }) => {
  await open(device, screen, { seed: 'library' });
  await swipeHomeReel(screen, 'right');
  await finishSwipe(screen, archiveUndo(screen), 'Archive');
  await expect(text(screen, 'Reel archived')).toBeVisible();
  await expect(homeReel(screen, 0)).toHaveCount(0);
  await archiveUndo(screen).tap();
  await expect(text(screen, 'Reel archived')).not.toBeVisible();
  await scrollToControl(screen, homeReel(screen, 0), 'either');
  await expect(homeReel(screen, 0)).toBeVisible();
  await scrollToControl(screen, seeAll(screen));
  await expect(seeAll(screen)).toBeVisible();
});

test('TF1 long press offers Delete and Archive and a tap still opens the Reel', { tags: [...tf1.tags, '@tf2'] }, async ({ screen, device }) => {
  await open(device, screen, { seed: 'library' });
  await openAll(screen);
  const row = listReel(screen, 0);
  const { x, y, width, height } = await bounds(row);
  await screen.swipe({
    from: { x: x + width * 0.88, y: y + height / 2 },
    to: { x: x + width * 0.12, y: y + height / 2 },
  });
  await finishSwipe(screen, text(screen, 'Delete this Reel?'), 'Delete');
  const swiped = await deletePrompt(screen);
  await swiped.getByRole('button', 'Cancel', { exact: true }).tap();
  await expect(swiped).not.toBeVisible();
  await row.longPress();
  const deleteItem = screen.getByRole('menuitem', 'Delete', { exact: true, visible: true });
  const archiveItem = screen.getByRole('menuitem', 'Archive', { exact: true, visible: true });
  await expect.poll(async () => await deleteItem.count() + await button(screen, 'Delete').count()).toBe(1);
  await expect.poll(async () => await archiveItem.count() + await button(screen, 'Archive').count()).toBe(1);
  await tapMenuItem(screen, 'Delete');
  const dialog = await deletePrompt(screen);
  await dialog.getByRole('button', 'Cancel', { exact: true }).tap();
  await expect(dialog).not.toBeVisible();
  await row.tap();
  await expect(selectControl(screen)).not.toBeVisible();
  await expect(screen.getByTestId('mira.reel.rename', { visible: true })).toBeVisible();
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).not.toBeVisible();
});

test('TF1 Select archives two Reels and confirms the count before deleting two', { tags: [...tf1.tags, '@tf2'] }, async ({ screen, device }) => {
  await open(device, screen, { seed: 'library' });
  await openAll(screen);
  await selectControl(screen).tap();
  await selectRow(screen, 0);
  await selectRow(screen, 1);
  const archive = screen.getByTestId('mira.reels.archive', { visible: true });
  await expect(archive).toHaveAccessibleName('Archive (2)');
  await archive.tap();
  await expect(listReel(screen, 0)).toHaveCount(0);
  await expect(listReel(screen, 1)).toHaveCount(0);
  await selectControl(screen).tap();
  await archiveFilter(screen);
  await expect(listReel(screen, 0)).toBeVisible();
  await expect(listReel(screen, 1)).toBeVisible();
  await archiveFilter(screen);
  await selectControl(screen).tap();
  await selectRow(screen, 2);
  await selectRow(screen, 3);
  const deleteSelected = screen.getByTestId('mira.reels.delete', { visible: true });
  await expect(deleteSelected).toHaveAccessibleName('Delete (2)');
  await deleteSelected.tap();
  const dialog = await deletePrompt(screen, 2);
  await dialog.getByRole('button', 'Delete', { exact: true }).tap();
  await expect(listReel(screen, 2)).toHaveCount(0);
  await expect(listReel(screen, 3)).toHaveCount(0);
  await expect(listReel(screen, 4)).toBeVisible();
  await button(screen, 'Cancel').tap();
  await expect(selectControl(screen)).toHaveAccessibleName('Select');
});

test('TF1 bulk Delete keeps a legacy Reel when this account cannot confirm its request stopped', tf1, async ({ screen, device }) => {
  const session = fixtureSession();
  const extra = ['-MCO_QA_FIXTURE_CREATOR', '89725BE6-737E-4F48-A2D9-78A11B720D7F'];
  await open(device, screen, { session, extra, seed: 'legacy-request' });
  await openAll(screen);
  await selectControl(screen).tap();
  await selectRow(screen, 0);
  await selectRow(screen, 1);
  const deleteSelected = screen.getByTestId('mira.reels.delete', { visible: true });
  await expect(deleteSelected).toHaveAccessibleName('Delete (2)');
  await deleteSelected.tap();
  const confirm = await deletePrompt(screen, 2);
  await confirm.getByRole('button', 'Delete', { exact: true }).tap();
  await expect(screen.getByText(/Your Reel is still here/)).toBeVisible();
  const retained = await dialogByText(screen, 'Mira');
  await expect(retained).toHaveCount(1);
  await retained.getByRole('button', 'OK', { exact: true }).tap();
  await expect(listReel(screen, 0)).toHaveCount(1);
  await expect(listReel(screen, 1)).toHaveCount(0);
  await device.home();
  await open(device, screen, { session, extra });
  await openAll(screen, 4);
  await expect(listReel(screen, 0)).toBeVisible();
  await expect(listReel(screen, 1)).toHaveCount(0);
  await expect(listReel(screen, 2)).toHaveCount(1);
});

test('TF1 restores an old Deals tab in My Brand and keeps saved Reels', core, async ({ screen, device }) => {
  const session = fixtureSession();
  await open(device, screen, { seed: 'legacy-deals', session });
  await expect(await miraTabControl(screen, 'My Brand')).toBeSelected();
  await expect(deals(screen)).toBeVisible();
  await expect(screen.getByTestId('mira.deals.compose')).toBeVisible();
  await device.home();
  await open(device, screen, { session });
  await expect(await miraTabControl(screen, 'My Brand')).toBeSelected();
  await expect(deals(screen)).toBeVisible();
  await openTab(screen, 'Home');
  await expect(await miraTabControl(screen, 'Home')).toBeSelected();
  await openTab(screen, 'My Brand');
  const name = screen.getByRole('textbox', 'Project name', { exact: true });
  await expect(name).toHaveCount(1);
  await expectFieldValue(name, titles[4]);
  await device.home();
  await open(device, screen, { session });
  await expect(name).toHaveCount(1);
  await expectFieldValue(name, titles[4]);
  await screen.getByTestId('BackButton', { visible: true }).tap();
  await tapVisibleControl(screen, button(screen, 'All Reels'));
  await expect(listReel(screen, 0)).toBeVisible();
  await tapVisibleControl(screen, listReel(screen, 4));
  await expect(name).toHaveCount(1);
  await expectFieldValue(name, titles[4]);
});

test('TF1 Home deal card opens its detail and returns to Deals in My Brand', tf1, async ({ app, screen, device }) => {
  await open(device, screen, { seed: 'library' });
  await tapVisibleControl(screen, button(screen, `Open deal for ${dealTitle}`));
  await expect(text(screen, dealTitle)).toBeVisible();
  await button(screen, 'Close').tap();
  await expect(await miraTabControl(screen, 'My Brand')).toBeSelected();
  await openDealsList(screen);
  await expect(screen.getByTestId('mira.deals.compose')).toHaveCount(1);
  await app.screenshot('tf1-my-brand-deals');
});

test('TF1 closes blank briefs without saving and keeps real text after restart', { ...core, video: 'on' }, async ({ app, screen, device }) => {
  const session = fixtureSession();
  const compose = screen.getByTestId('mira.deals.compose');
  const field = screen.getByRole('textbox', 'Brand brief', { exact: true });
  const cancel = button(screen, 'Cancel');
  const close = button(screen, 'Close');
  const paste = screen.getByTestId('mira.deals.paste');
  const brief = 'Caption: A sample for the brand';
  await open(device, screen, { seed: 'library', session });
  await openTab(screen, 'My Brand');
  await scrollToControl(screen, compose);
  await expect(compose).toHaveAccessibleName('Paste a brand brief');
  await tapVisibleControl(screen, compose);
  await expect(field).toHaveCount(1);
  await expect(cancel).toHaveCount(1);
  await expect(close).toHaveCount(0);
  await app.screenshot('tf1-empty-brief-cancel');
  await cancel.tap();
  await expect(compose).toHaveAccessibleName('Paste a brand brief');

  await tapVisibleControl(screen, compose);
  await device.setClipboard('   ');
  await tapVisibleControl(screen, paste);
  await expectFieldValue(field, '   ');
  await expect(cancel).toHaveCount(1);
  await cancel.tap();
  await expect(compose).toHaveAccessibleName('Paste a brand brief');

  await tapVisibleControl(screen, compose);
  await device.setClipboard(brief);
  await tapVisibleControl(screen, paste);
  await expectFieldValue(field, brief);
  await expect(close).toHaveCount(1);
  await expect(cancel).toHaveCount(0);
  await app.screenshot('tf1-typed-brief-close');
  await close.tap();
  await expect(compose).toHaveAccessibleName('Continue brief');
  await open(device, screen, { session });
  await scrollToControl(screen, compose);
  await expect(compose).toHaveAccessibleName('Continue brief');
  await tapVisibleControl(screen, compose);
  await expectFieldValue(field, brief);

  await device.setClipboard('   ');
  await tapVisibleControl(screen, paste);
  await expect(cancel).toHaveCount(1);
  await cancel.tap();
  await expect(compose).toHaveAccessibleName('Paste a brand brief');
  await open(device, screen, { session });
  await scrollToControl(screen, compose);
  await expect(compose).toHaveAccessibleName('Paste a brand brief');
  await scrollToControl(screen, button(screen, `Open deal for ${dealTitle}`));
  await expect(button(screen, `Open deal for ${dealTitle}`)).toHaveCount(1);
});

test('TF1 What worked labels the three post types and keeps a legacy post usable', tf1, async ({ screen, device }) => {
  await fixture('E5', { begin: true, action: 'none', insights: 'post-types' });
  await open(device, screen, { extra: ['-MCO_QA_E5_NOTE', '1', '-MCO_QA_INSTAGRAM_RESULTS', 'allow'] });
  await scrollToControl(screen, text(screen, 'What worked'));
  const labels = ['Reel', 'Carousel', 'Photo', undefined];
  for (const [index, label] of labels.entries()) {
    const action = screen.getByTestId(`mira.home.whatWorked.action.${index}`);
    const type = screen.getByTestId(`mira.home.whatWorked.type.${index}`);
    if (label === undefined) {
      await scrollToControl(screen, action);
      await expect(type).toHaveCount(0);
    } else {
      await scrollToControl(screen, type);
      await expect(type).toHaveText(label);
      await scrollToControl(screen, action);
    }
    await expect(action).toHaveAccessibleName(index === 1 || index === 2 ? 'Make a Reel like this' : 'Make one like this');
    await expect(action).toBeEnabled();
  }
  const carousel = screen.getByTestId('mira.home.whatWorked.action.1');
  await scrollToControl(screen, carousel, 'up');
  await carousel.tap();
  await expect(screen.getByTestId('mira.ask.home')).toHaveAccessibleName('Ask for another idea');
  const result = await fixture('E5');
  expect(result.picks).toEqual([expect.objectContaining({ bestPostPatterns: ['Four stretches for the morning'] })]);
});
