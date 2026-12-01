import { createHash, randomUUID } from 'node:crypto';
import { globSync, readFileSync } from 'node:fs';
import { basename, join } from 'node:path';
import { PNG } from 'pngjs';
import { test, type Device } from '@e2e-dev/mobile';
import { expect, type App, type Locator, type Screen } from 'e2e';
import { execFileSync } from 'node:child_process';
import { prepareCameraLibrary, revisePendingCameraBoard } from './mira-camera-library';
import { answerBrandInterview, denySpeechPermission, openLegacyIdeas, openPickedShotList, miraTabControl } from './mira-e2-support';
import miraConfig, { d2FixtureArguments, fixtureSessionArguments } from '../e2e.mira.config';
import { e3Brief, e3Deliverables } from './fixtures/mira-deal-brief';
import { appIsRunning, backOut, closeKeyboard, dialogByText, expectFieldValue, fieldValue, mobileKeyboard, scrollToControl, swipeMobileControl, tapMenuItem, tapVisibleControl, waitForMobileApp } from './mobile-support';

const bundleId = process.env.MIRA_E2E_BUNDLE ?? 'com.prateekranka.creatorcontenthelper.codexverify';
const english = ['-AppleLanguages', '(en)', '-AppleLocale', 'en_US', '-MCO_APPEARANCE', 'light'];
let sampleSession = '';
test.beforeEach(() => {
  if (fixtureSessionArguments.length !== 2 || !fixtureSessionArguments[1]?.trim()) {
    throw new Error('Set MIRA_E2E_FIXTURE_SESSION before running the Mira sample suite.');
  }
  sampleSession = `${fixtureSessionArguments[1]}-${Date.now()}`;
});

function fixtureLaunch(extra: string[] = []) {
  return [...english, '-MCO_FORCE_FIXTURE_UI', '1', ...d2FixtureArguments,
    ...(sampleSession ? ['-MCO_QA_SESSION', sampleSession] : []), ...extra];
}

async function tap(screen: Screen, locator: Locator) {
  await tapVisibleControl(screen, locator);
}

async function launchMira(app: App, screen: Screen, device: Device, install = false, extra: string[] = []) {
  if (install && process.env.MIRA_E2E_INSTALL === '1') await device.installApp();
  if (sampleSession) await device.openApp(bundleId, { relaunch: true, launchArguments: fixtureLaunch(extra) });
  else await app.open();
  await waitForMobileApp(screen);
  await dismissSystemVerification(screen);
}

async function openTab(screen: Screen, name: string) {
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  if (!await tabs.isVisible()) await backOut(screen);
  const tab = await miraTabControl(screen, name);
  await expect(tab).toHaveCount(1);
  await tab.tap();
}

async function sectionControl(screen: Screen, name: string) {
  const tab = screen.getByRole('tab', name, { exact: true });
  if (await tab.count() > 0) return tab.first();
  return screen.getByRole('button', name, { exact: true }).first();
}

async function menuControl(screen: Screen, name: string) {
  const popUp = screen.getByRole('pop-up-button', name, { exact: true });
  if (await popUp.count() > 0) return popUp.first();
  return screen.getByRole('button', name, { exact: true }).first();
}

async function fillText(field: Locator, text: string) {
  for (let attempt = 0; attempt < 2; attempt += 1) {
    try {
      await field.fill(text);
      break;
    } catch (error) {
      if (!(error instanceof Error && /could not confirm the typed text/.test(error.message))) throw error;
      if (text.length > 0 && await fieldValue(field) === text) return;
      if (attempt === 1) throw error;
    }
  }
  if (text.length > 0) await expectFieldValue(field, text);
}

async function dismissSystemVerification(screen: Screen) {
  const alert = await dialogByText(screen, /Apple.Account Verification/);
  if (await alert.count() === 0) return;
  await alert.getByRole('button', 'Not Now', { exact: true }).tap();
  await expect(alert).not.toBeVisible();
}

async function openToday(screen: Screen) {
  await backOut(screen);
  await openTab(screen, 'Home');
  await backOut(screen);
  await expect(screen.getByTestId('mira.fixture.profile')).toBeVisible();
}

async function stopLeftoverIdeas(screen: Screen) {
  await expect(screen.getByTestId('mira.fixture.profile')).toBeVisible();
  const batch = screen.getByTestId('mira.today.continue');
  await expect(batch).toHaveCount(1);
  await tap(screen, batch);
  await expect(screen.getByTestId('mira.today.page.3')).toBeVisible();
  const more = screen.getByRole('pop-up-button', 'More', { exact: true });
  const stop = screen.getByRole('button', 'Stop this idea', { exact: true, visible: true });
  const stopped = screen.getByText('This idea was stopped.', { exact: true, visible: true });
  for (let idea = 1; idea <= 3; idea += 1) {
    const busy = screen.getByRole('button', new RegExp(`^Idea ${idea} of 3, (waiting to start|Mira is making it|Waiting to try again)$`));
    if (idea > 1 && await busy.count() === 0) continue;
    const page = screen.getByTestId(`mira.today.page.${idea}`);
    await busy.tap();
    await expect(page).toBeSelected();
    await more.tap();
    await expect(stop).toBeEnabled();
    await stop.tap();
    await expect(stop).not.toBeVisible();
    await expect(page).toHaveAccessibleName(`Idea ${idea} of 3, did not load`);
    await expect.poll(() => stopped.count()).toBeGreaterThan(0);
  }
  await backOut(screen);
}

const homeQuestion = (screen: Screen) =>
  screen.getByText('Nothing planned today. Want an idea?', { exact: true });
const homeTodayPrompt = "What can you shoot for today's Reel?";
const homeAskBar = (screen: Screen) => screen.getByTestId('mira.ask.home');
const homeRequest = (screen: Screen) =>
  screen.getByRole('textbox', 'What can you film today?', { exact: true });
const homeIdeaButton = (screen: Screen, name: string | RegExp) =>
  screen.getByRole('scroll-view').getByRole('button', name, { exact: true });
const homeMic = (screen: Screen) => homeIdeaButton(screen, /^(Speak instead of typing|Open Settings)$/);
const makeToday = (screen: Screen) => screen.getByRole('button', "Make today's Reel", { exact: true });

async function d2Fixture(scenario: string, update: Record<string, string | number | boolean> = {}) {
  const address = process.env.MIRA_D2_FIXTURE_CONTROL;
  test.skip(!address || !process.env.MIRA_E2E_D2_ENDPOINT, 'Set both D2 fixture endpoints for these phone scenarios.');
  const response = await fetch(`${address}/control`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ scenario, ...update }),
  });
  expect(response.ok).toBe(true);
  return await response.json() as {
    card: number; starts: number; prematureOptIns: number; optedIn: number;
    expiredGets: number; freshGets: number; refreshes: number;
    dealChecklist?: { revision: number; items: { excerpt: string; kind: string; requiredText?: string }[] };
  }[];
}

const d2Step = (screen: Screen, name: string) => screen.getByLabel(name, { exact: true, visible: true });
const d2Picture = (screen: Screen, kind: string, shot: number) =>
  screen.getByRole('image', `${kind} for shot ${shot}`, { exact: true, visible: true });

test('E1 Home shows the idea card with no work, including after saving an empty Reel', { tags: ['@home', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openToday(screen);
  const idea = homeQuestion(screen);
  const controls = [idea, homeRequest(screen), homeMic(screen), makeToday(screen),
    ...['Gym', 'Home', 'Outside', '10 min', '20 min'].map(name => homeIdeaButton(screen, name))];
  for (const control of controls) {
    await expect(control).toHaveCount(1);
    await expect(control).toBeVisible();
  }
  await expect(homeAskBar(screen)).toHaveCount(0);
  await expect(screen.getByText("How you're doing", { exact: true })).toBeAttached();
  await expect(screen.getByText('Not enough data yet', { exact: true })).toBeAttached();
  await app.screenshot('e1-home-empty');
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  await tap(screen, screen.getByTestId('mira.profile.stepByStep'));
  await expect(screen.getByText('1 / 6', { exact: true })).toBeVisible();
  await openToday(screen);
  await expect(idea).toBeVisible();
  await expect(homeAskBar(screen)).toHaveCount(0);
  await expect(screen.getByTestId('mira.today.continue')).toHaveCount(0);
});

test('E1 shows a Continue card and the words action for each unfinished Reel', { tags: ['@home', '@words', '@reel', '@core'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await chooseTodayCard(screen, 2, 'My simple breakfast');
  await openToday(screen);
  const cards = screen.getByTestId('mira.today.continue');
  await expect(cards).toHaveCount(2);
  await expect(cards.first()).toHaveAccessibleName('Approve your words');
  await expect(cards.last()).toHaveAccessibleName('Approve your words');
  const progress = screen.getByLabel('Reel progress', { exact: true }).first();
  await expect(progress).toBeAttached();
  await expect(screen.getByText('You have 2 Reels in progress.', { exact: true })).toBeVisible();
  await app.screenshot('e1-home-with-work');
  await tap(screen, cards.first());
  await expect(screen.getByText('2 / 6', { exact: true })).toBeVisible();
  await expect(screen.getByTestId('mira.words.approve')).toBeAttached();
});

test("Home sends today's request from the bottom box while a Reel is in progress", { tags: ['@home', '@core'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo E2 pick';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await openToday(screen);

  const inProgress = screen.getByText('You have one Reel in progress.', { exact: true });
  const resume = screen.getByTestId('mira.today.continue');
  for (const control of [inProgress, resume]) {
    await expect(control).toHaveCount(1);
    await expect(control).toBeVisible();
  }
  for (const control of [homeQuestion(screen), homeRequest(screen), makeToday(screen), homeIdeaButton(screen, 'Gym')]) {
    await expect(control).toHaveCount(0);
  }

  const bar = homeAskBar(screen);
  const send = screen.getByRole('button', 'Send to Mira', { exact: true });
  await expect(bar).toHaveCount(1);
  await expect(bar).toHaveAccessibleName(homeTodayPrompt);
  await expect(screen.getByPlaceholder(homeTodayPrompt, { exact: true })).toHaveCount(1);
  await expect(send).toHaveCount(0);
  expect(await d2Fixture(scenario)).toEqual([]);
  await app.screenshot('home-in-progress-keyboard-closed');

  await fillText(bar, scenario);
  const keyboard = await mobileKeyboard(screen);
  await expect(keyboard).toHaveCount(1);
  await expect(send).toHaveCount(1);
  const sendBox = await send.boundingBox();
  const keyboardBox = await keyboard.boundingBox();
  expect(sendBox.y + sendBox.height).toBeLessThanOrEqual(keyboardBox.y);
  await app.screenshot('home-in-progress-keyboard-open');
  await send.tap();

  const wait = screen.getByTestId('mira.pick.wait');
  await expect(wait).toHaveCount(1);
  await expect(wait).toBeVisible();
  await expect(bar).toBeDisabled();
  await expect(send).toHaveCount(0);
  await expect.poll(async () => (await d2Fixture(scenario)).map(item => item.starts)).toEqual([1]);

  await openTab(screen, 'Deals');
  await openToday(screen);
  await expect(wait).toHaveCount(1);
  await d2Fixture(scenario, { card: 1, finish: true });

  const title = screen.getByTestId('mira.pick.title');
  const reason = screen.getByTestId('mira.pick.reason');
  const make = screen.getByTestId('mira.pick.make');
  await expect(title).toHaveText('A quiet breakfast');
  await expect(reason).toHaveText('You can film this in one place with things you already have.');
  await expect(make).toHaveCount(1);
  expect((await d2Fixture(scenario)).map(item => item.starts)).toEqual([1]);

  await tap(screen, resume);
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
  await expect(screen.getByText("Here's a movement I do between tasks.", { exact: true })).toHaveCount(1);
  await openToday(screen);
  await expect(title).toHaveText('A quiet breakfast');
});

test('E1 tabs show the Home request and My Brand keeps archived Reels reachable', { tags: ['@home', '@deals', '@brand', '@reel', '@core'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openToday(screen);
  for (const name of ['Home', 'Deals', 'My Brand']) await expect(await miraTabControl(screen, name)).toBeVisible();
  await openTab(screen, 'Deals');
  const help = screen.getByText('Share a brand brief to Mira', { exact: true });
  await bottomAboveTabs(app, screen, help, 'mira.ask.deals', 'e1-deals-ask-clearance');
  await sendAsk(screen, 'mira.ask.deals', 'Caption: Sample breakfast at home');
  const draft = screen.getByRole('textbox', 'Original brand requirements', { exact: true });
  await expectFieldValue(draft, 'Caption: Sample breakfast at home');
  await app.screenshot('e1-deals-brief-draft');
  await tap(screen, screen.getByRole('button', 'Save as a Reel brief', { exact: true }));
  await expect(screen.getByText('1 / 6', { exact: true })).toBeVisible();
  await backOut(screen);
  await expandAllReels(screen);
  const brandBar = screen.getByTestId('mira.ask.brand');
  await expect(brandBar).toHaveCount(1);
  await expect(brandBar).toHaveAccessibleName('Ask Mira for a Reel idea');
  const archive = screen.getByRole('button', 'Archive', { exact: true });
  await expect(archive).toHaveCount(1);
  await bottomAboveTabs(app, screen, archive, 'mira.ask.brand', 'e1-my-brand-all-reels');
  await tap(screen, archive);
  const archived = screen.getByRole('switch', 'Show archived projects', { exact: true });
  const nativeSwitch = screen.getByRole('switch', /^[01]$/);
  await (await nativeSwitch.count() === 1 ? nativeSwitch : archived).check();
  await expect(archived).toBeChecked();
  await expect(screen.getByText('Untitled Reel', { exact: true })).toBeVisible();
  await tap(screen, screen.getByText('Untitled Reel', { exact: true }));
  await expect(screen.getByTestId('Your Reel')).toBeVisible();
  await expect(screen.getByTestId('BackButton', { visible: true })).toHaveAccessibleName('My Brand');
  await expect(screen.getByPlaceholder('Ask Mira about this Reel', { exact: true, visible: true })).toBeVisible();
  await expect(screen.getByTestId('mira.ask.reel', { visible: true })).toHaveCount(1);
  await app.screenshot('e1-archived-reel-ask');
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await openToday(screen);
  await bottomAboveTabs(app, screen, screen.getByTestId('mira.today.continue'), 'mira.ask.home', 'e1-home-ask-clearance');
});

test('E1 resumes Words, reads the one-page shot list, and goes to the saved shot', { tags: ['@home', '@words', '@shots', '@reel', '@core'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  const step = screen.getByTestId('mira.task.step');
  await expect(step).toHaveText('2 / 6');
  await sendAsk(screen, 'mira.ask.words', 'Use simpler words for the opening');
  const note = screen.getByTestId('mira.words.note');
  await scrollToControl(screen, note);
  await expectFieldValue(note, 'Use simpler words for the opening');
  await tap(screen, screen.getByRole('button', 'Cancel', { exact: true }));
  await launchMira(app, screen, device);
  await expect(step).toHaveText('2 / 6');
  await app.screenshot('e1-words-step');
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await expect(step).toHaveText('3 / 6');
  await launchMira(app, screen, device);
  await expect(step).toHaveText('3 / 6');
  const plan = screen.getByText('Your filming plan', { exact: true });
  await scrollToControl(screen, plan);
  for (const label of ['Where', 'What to bring']) {
    await expect(screen.getByText(label, { exact: true }).first()).toBeAttached();
  }
  const audio = screen.getByText('Audio', { exact: true });
  await scrollToControl(screen, audio);
  await expect(audio).toBeVisible();
  await app.screenshot('e1-shot-list-summary');
  const shoot = screen.getByTestId('mira.shots.film');
  await bottomAboveTabs(app, screen, shoot, 'mira.ask.shots', 'e1-shot-list-action');
  await expect(shoot).toHaveAccessibleName("Got it, I'll go shoot");
  await shoot.tap();
  await expect(step).toHaveText('4 / 6');
  await tap(screen, screen.getByRole('button', 'Mark filmed', { exact: true }));
  await tap(screen, screen.getByRole('button', 'Next', { exact: true }));
  await launchMira(app, screen, device);
  await expect(step).toHaveText('4 / 6');
  await expect(screen.getByText('Shot 2 of 3', { exact: true })).toBeVisible();
  await expect(screen.getByText('1 filmed by you', { exact: true })).toBeVisible();
  await app.screenshot('e1-resume-shot-two');
});

test('D2 wait follows the server steps and opens the first ready card', { tags: ['@home', '@d2', '@core'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo D2 steps';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await startTodayCard(screen, scenario, 1);
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(3);
  const idea = d2Step(screen, 'Finding an idea, done');
  await expect(idea).not.toBeVisible();
  await d2Fixture(scenario, { card: 1, step: 'idea_ready' });
  await expect(idea).toBeVisible();
  await expect(d2Step(screen, 'Writing your words, now')).toBeVisible();
  await expect(d2Step(screen, 'Planning 3 shots, next')).toBeVisible();
  await app.screenshot('wait-idea-ready');
  await d2Fixture(scenario, { card: 1, step: 'script_ready' });
  await expect(d2Step(screen, 'Writing your words, done')).toBeVisible();
  await expect(d2Step(screen, 'Planning 3 shots, now')).toBeVisible();
  await app.screenshot('wait-script-ready');
  await d2Fixture(scenario, { card: 1, step: 'storyboard_ready' });
  await expect(d2Step(screen, 'Planning 3 shots, done')).toBeVisible();
  await expect(screen.getByTestId('mira.today.makeCard.1')).not.toBeVisible();
  await app.screenshot('wait-storyboard-ready');
  await d2Fixture(scenario, { card: 1, finish: true });
  await expect(screen.getByTestId('mira.today.makeCard.1')).toBeVisible();
  await expect(screen.getByTestId('mira.today.page.2')).toHaveAccessibleName('Idea 2 of 3, Mira is making it');
  await d2Fixture(scenario, { finish: true });
  await expect(screen.getByRole('button', /^Idea [1-3] of 3, ready$/)).toHaveCount(3);
});

test('D2 legacy reply without a step keeps the simple wait screen', { tags: ['@home', '@d2'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo D2 legacy';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await startTodayCard(screen, scenario, 1);
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(3);
  await expect(screen.getByText('Mira is making idea 1 of 3', { exact: true, visible: true })).toBeVisible();
  await expect(screen.getByLabel(/^Finding an idea,/)).not.toBeVisible();
  await expect(screen.getByText('About 1 minute', { exact: true })).toBeVisible();
  await app.screenshot('wait-legacy');
  await d2Fixture(scenario, { finish: true });
  await expect(screen.getByRole('button', /^Idea [1-3] of 3, ready$/)).toHaveCount(3);
  await screen.getByTestId('mira.today.page.1').tap();
  await expect(screen.getByTestId('mira.today.makeCard.1')).toBeVisible();
});

test('D2 previews keep drawn frames and refresh an expired picture URL', { tags: ['@d2', '@shots'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo D2 pictures';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await startTodayCard(screen, scenario, 1);
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(3);
  await d2Fixture(scenario, { card: 1, previews: 'pending' });
  await d2Fixture(scenario, { card: 1, finish: true });
  const stats = async () => (await d2Fixture(scenario)).find(item => item.card === 1);
  await expect.poll(async () => (await stats())?.optedIn ?? 0).toBeGreaterThan(0);
  await expect(screen.getByTestId('mira.today.makeCard.1')).toBeVisible();
  await expect(d2Picture(screen, 'Drawn frame', 1)).toBeVisible();
  await app.screenshot('drawn-placeholder');
  await d2Fixture(scenario, { card: 1, previews: 'ready' });
  await expect(d2Picture(screen, 'AI picture', 1)).toBeVisible({ timeout: 45_000 });
  await expect(d2Picture(screen, 'Drawn frame', 2)).toBeVisible();
  await expect(d2Picture(screen, 'Drawn frame', 3)).toBeVisible();
  await app.screenshot('ai-picture-and-drawn-backup');
  const counts = await stats();
  expect(counts?.expiredGets ?? 0).toBeGreaterThan(0);
  expect(counts?.refreshes ?? 0).toBeGreaterThan(0);
  expect(counts?.freshGets ?? 0).toBeGreaterThan(0);
  expect((await d2Fixture(scenario, { finish: true })).map(({ starts, prematureOptIns }) => [starts, prematureOptIns]))
    .toEqual([[1, 0], [1, 0], [1, 0]]);
  await tap(screen, screen.getByTestId('mira.today.makeCard.1'));
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(d2Picture(screen, 'AI picture', 1)).toBeVisible();
  await app.screenshot('fixture-filming-ai-picture');
  await launchMira(app, screen, device);
  await expect(screen.getByText('Shot 1 of 3', { exact: true })).toBeVisible();
  await expect(d2Picture(screen, 'AI picture', 1)).toBeVisible({ timeout: 45_000 });
  await app.screenshot('fixture-reopened-filming-ai-picture');
  expect((await stats())?.starts).toBe(1);
});

test('D2 replays a cut start reply with the same job ID', { tags: ['@d2'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo D2 transport';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await startTodayCard(screen, scenario, 1);
  const starts = async () => (await d2Fixture(scenario)).map(({ card, starts }) => [card, starts]).sort();
  await expect.poll(starts).toEqual([[1, 2], [2, 1], [3, 1]]);
  await d2Fixture(scenario, { card: 1, finish: true });
  await expect(screen.getByTestId('mira.today.makeCard.1')).toBeVisible();
  await app.screenshot('transport-recovered-card');
  await d2Fixture(scenario, { finish: true });
  await expect(screen.getByRole('button', /^Idea [1-3] of 3, ready$/)).toHaveCount(3);
  expect(await starts()).toEqual([[1, 2], [2, 1], [3, 1]]);
});

test('demo moves from an idea to a saved filming plan', { tags: ['@home', '@words', '@shots', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await openToday(screen);
  await expect(makeToday(screen)).toBeVisible({ timeout: 45_000 });
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  await tap(screen, screen.getByTestId('mira.profile.demo'));
  await expect(screen.getByText('Example — not your content')).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Show three ideas', { exact: true }));
  const firstIdea = screen.getByText('One breakfast I actually make', { exact: true });
  await scrollToControl(screen, firstIdea);
  await expect(firstIdea).toBeVisible({ timeout: 45_000 });
  await app.screenshot('mira-demo-ideas');
  await tap(screen, screen.getByRole('button', 'Use this idea', { exact: true }).first());
  await tap(screen, screen.getByRole('button', 'Draft hook, script and caption', { exact: true }));
  const spoken = screen.getByRole('textbox', 'Spoken script', { exact: true });
  await scrollToControl(screen, spoken);
  await expect(spoken).toBeVisible({ timeout: 45_000 });
  expect((await fieldValue(spoken)).length).toBeGreaterThan(0);
  await app.screenshot('mira-demo-script');
  await tap(screen, screen.getByRole('button', 'Make shot list', { exact: true }));
  const plan = screen.getByText('Your filming plan', { exact: true });
  await scrollToControl(screen, plan, 'up');
  await expect(plan).toBeVisible({ timeout: 45_000 });
  const shot = screen.getByText('Shot 1', { exact: true });
  await scrollToControl(screen, shot);
  await expect(shot).toBeVisible();
  for (const field of ['Phone position', 'Distance', 'Framing', 'Seconds', 'Words to say', 'On-screen text']) {
    const label = screen.getByText(field, { exact: true }).first();
    await scrollToControl(screen, label);
    await expect(label).toBeVisible();
  }
  const onScreenText = screen.getByText('My everyday routine', { exact: true });
  await scrollToControl(screen, onScreenText);
  await expect(onScreenText).toBeVisible();
  await app.screenshot('mira-demo-shot-list');
  for (const value of ['5 seconds in the final video', 'Head and shoulders', 'One arm’s length',
    'Stand the phone on a steady shelf at eye level.']) {
    const detail = screen.getByText(value, { exact: true }).first();
    await scrollToControl(screen, detail, 'up');
    await expect(detail).toBeVisible();
  }
  await startShooting(screen);
  await expect(screen.getByText('Shot 1 of 3', { exact: true })).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Mark filmed', { exact: true }));
  const filmedCount = screen.getByText('1 filmed by you', { exact: true });
  await scrollToControl(screen, filmedCount, 'up');
  await expect(filmedCount).toBeVisible();
  await app.screenshot('mira-demo-filming');
  await launchMira(app, screen, device);
  await expect(screen.getByText('1 filmed by you', { exact: true })).toBeVisible({ timeout: 45_000 });
});

test('Profile shows Allow and Decline immediately after each choice', { tags: ['@consent'] }, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_CONSENT_FIXTURE !== '1', 'Use an isolated Debug app with a synthetic paired account.');
  expect(bundleId).toBe('com.prateekranka.creatorcontenthelper.codexverify');
  if (process.env.MIRA_E2E_INSTALL === '1') await device.installApp();
  await device.openApp(bundleId, { relaunch: true, launchArguments: english });
  await dismissSystemVerification(screen);
  await openTab(screen, 'Home');
  await backOut(screen);
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  const review = screen.getByText('Review AI data permission', { exact: true });
  await scrollToControl(screen, review);
  await expect(screen.getByText('Not decided yet', { exact: true })).toBeVisible();
  for (const [action, status] of [
    ['Allow AI partners', 'Allowed'],
    ['Decline AI permission', 'Not allowed yet'],
  ]) {
    await review.tap();
    await tap(screen, screen.getByRole('button', action, { exact: true }));
    await expect(screen.getByText(status, { exact: true })).toBeVisible();
    await app.screenshot(`mira-profile-${status}`);
  }
});


test('Today cards swipe into the matching filming plan and retry one failed card', { tags: ['@home', '@d2', '@words', '@shots', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await openToday(screen);
  await openLegacyIdeas(screen);
  const make = makeToday(screen);
  const title = (label: string) => screen.getByText(label, { exact: true, visible: true });
  const page = (number: number) => screen.getByTestId(`mira.today.page.${number}`);
  const picture = (number: number) => screen.getByTestId(`mira.shot.picture.${number}`, { visible: true });
  const cardView = screen.getByRole('scroll-view', { visible: true }).first();
  const swipeLeft = () => swipeMobileControl(cardView, 'right');
  await expect(make).toBeVisible();
  await make.tap();
  await expect(page(3)).toBeVisible();
  await page(1).tap();
  await expect(title('A quick movement break')).toBeVisible();
  await expect(picture(2)).toBeVisible();
  await app.screenshot('today-movement-card');
  await swipeLeft();
  await expect(title('My simple breakfast')).toBeVisible();
  await expect(picture(2)).toBeVisible();
  await app.screenshot('today-food-card');
  await swipeLeft();
  await expect(title('A small pause in my day')).toBeVisible();
  await expect(picture(2)).toBeVisible();
  await app.screenshot('today-mindset-card');
  await tap(screen, screen.getByTestId('mira.today.makeCard.3'));
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(title('Shot 1 of 3')).toBeVisible({ timeout: 45_000 });
  await expect(picture(1)).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Next', { exact: true }));
  const chosenShot = title('Say the next part');
  await scrollToControl(screen, screen.getByTestId('mira.task.step'), 'up', undefined, { momentum: 'fast' });
  await expect(title('Shot 2 of 3')).toBeVisible();
  await expect(chosenShot).toBeVisible();
  await expect(screen.getByRole('image', 'Shot 2, side view, 20 seconds', { exact: true })).toBeVisible();
  await app.screenshot('today-selected-filming');
  await launchMira(app, screen, device);
  await expect(title('Shot 2 of 3')).toBeVisible();
  await expect(title('Say the next part')).toBeVisible();
  await startTodayCard(screen, 'Demo card failure', 2);
  await expect(page(3)).toBeVisible();
  await page(2).tap();
  const retry = screen.getByRole('button', 'Try again', { exact: true, visible: true });
  await expect(retry).toBeVisible();
  await app.screenshot('today-one-card-failure');
  await tap(screen, retry);
  await expect(title('My simple breakfast')).toBeVisible();
  await page(1).tap();
  await expect(title('A quick movement break')).toBeVisible();
  await page(3).tap();
  await expect(title('A small pause in my day')).toBeVisible();
});

test('Your words gate leads to approved filming and the Done screen', { tags: ['@words', '@shots', '@reel', '@clips'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await openToday(screen);
  await openLegacyIdeas(screen);
  const make = makeToday(screen);
  const title = (label: string) => screen.getByText(label, { exact: true, visible: true });
  const approve = screen.getByTestId('mira.words.approve');
  await expect(make).toBeVisible({ timeout: 45_000 });
  await make.tap();
  await expect(screen.getByTestId('mira.today.page.3')).toBeVisible();
  await screen.getByTestId('mira.today.page.1').tap();
  await expect(title('A quick movement break')).toBeVisible({ timeout: 45_000 });
  await tap(screen, screen.getByTestId('mira.today.makeCard.1'));
  await expect(approve).toBeVisible();
  await expect(screen.getByText('Shot 1 of 3', { exact: true })).not.toBeVisible();
  await app.screenshot('words-gate');

  await launchMira(app, screen, device);
  await expect(approve).toBeVisible({ timeout: 45_000 });
  await app.screenshot('words-gate-after-relaunch');

  await tap(screen, screen.getByTestId('mira.words.change'));
  await expect(screen.getByTestId('mira.words.send')).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Cancel', { exact: true, visible: true }));

  await tap(screen, screen.getByTestId('mira.words.simpler'));
  const newVersion = screen.getByText('Mira\'s new version', { exact: true });
  await scrollToControl(screen, newVersion);
  await expect(newVersion).toBeVisible({ timeout: 45_000 });
  await app.screenshot('words-new-version');
  await tap(screen, screen.getByTestId('mira.words.use'));
  await expect(newVersion).not.toBeVisible();

  await tap(screen, approve);
  if (fixtureSessionArguments.length) {
    const updating = screen.getByText('Updating your shots…', { exact: true, visible: true });
    if (await updating.isVisible()) await app.screenshot('s2-words-updating-shots');
  }
  await startShooting(screen);
  await expect(title('Shot 1 of 3')).toBeVisible({ timeout: 45_000 });
  await app.screenshot('words-approved-filming');
  for (let shot = 1; shot <= 3; shot += 1) {
    const header = screen.getByText(`Shot ${shot} of 3`, { exact: true });
    await scrollToControl(screen, header, 'up');
    await expect(header).toBeVisible();
    const mark = screen.getByRole('button', 'Mark filmed', { exact: true });
    await scrollToControl(screen, mark);
    await tap(screen, mark);
    if (shot < 3) {
      const next = screen.getByRole('button', 'Next', { exact: true });
      await scrollToControl(screen, next);
      await tap(screen, next);
    }
  }
  const finish = screen.getByTestId('mira.filming.finish');
  await scrollToControl(screen, finish);
  await tap(screen, finish);
  await expect(title('3 clips filmed')).toBeVisible();
  const showCaption = screen.getByTestId('mira.delivery.showCaption');
  await expect(showCaption).toHaveCount(1);
  await tap(screen, showCaption);
  const copy = screen.getByTestId('mira.done.copy');
  await scrollToControl(screen, copy);
  await tap(screen, copy);
  const copied = screen.getByRole('button', 'Copied', { exact: true });
  await expect(copied).toBeVisible();
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  const askBounds = await screen.getByTestId('mira.ask.done').boundingBox();
  const copyBounds = await copied.boundingBox();
  expect(copyBounds.y + copyBounds.height).toBeLessThanOrEqual(askBounds.y - 8);
  await app.screenshot('done-screen');
  const addClips = screen.getByTestId('mira.delivery.add');
  await scrollToControl(screen, addClips, 'up');
  await expect(addClips).toBeVisible();
});

const look = process.env.MIRA_E2E_LOOK ?? 'light';

test('Today has one question, chips, Continue rules and start options in Profile', { tags: ['@home', '@brand', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await openToday(screen);
  const make = makeToday(screen);
  const request = homeRequest(screen);
  const dismissKeyboard = () => closeKeyboard(screen, request);
  const visibleKeyboards = async () => (await mobileKeyboard(screen)).count();
  await expect(make).toBeVisible({ timeout: 45_000 });
  await expect(request).toHaveAccessibleName('What can you film today?');
  await expect(homeMic(screen)).toBeVisible();
  await expect(screen.getByText('Plan step by step', { exact: true })).not.toBeVisible();
  await expect(screen.getByText('Try Mamta’s demo notebook', { exact: true })).not.toBeVisible();
  await expect.poll(visibleKeyboards).toBe(0);
  await app.screenshot(`d1-today-${look}`);

  const chip = (label: string) => homeIdeaButton(screen, label);
  await request.tap();
  await expect.poll(visibleKeyboards).toBe(1);
  await dismissKeyboard();
  await chip('Gym').tap();
  await expect.poll(visibleKeyboards).toBe(0);
  await expectFieldValue(request, 'At the gym');
  await chip('Home').tap();
  await expectFieldValue(request, 'At home');
  await chip('10 min').tap();
  await expectFieldValue(request, 'At home, 10 minutes');
  await chip('20 min').tap();
  await expectFieldValue(request, 'At home, 20 minutes');
  await chip('20 min').tap();
  await expectFieldValue(request, 'At home');
  await chip('Outside').tap();
  await expectFieldValue(request, 'Outside');
  await app.screenshot(`d1-today-chips-${look}`);
  await fillText(request, '');
  await expect.poll(visibleKeyboards).toBe(1);
  await screen.getByText('Nothing planned today.', { exact: true, visible: true }).tap();
  await expect.poll(visibleKeyboards).toBe(0);

  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  const stepByStep = screen.getByTestId('mira.profile.stepByStep');
  await scrollToControl(screen, stepByStep);
  await expect(screen.getByText('Opens from My Brand. You choose each part yourself.', { exact: true })).toBeVisible();
  await app.screenshot(`d1-profile-start-options-${look}`);
  await tap(screen, stepByStep);
  await expect(screen.getByText('Choosing an idea', { exact: true })).toBeVisible({ timeout: 45_000 });
  await scrollToControl(screen, screen.getByRole('button', 'Share current plan', { exact: true }));
  await openTab(screen, 'Home');
  await expect(make).toBeVisible();
  await expect(screen.getByText('Untitled Reel', { exact: true })).not.toBeVisible();

  await fillText(request, 'Demo slow cards');
  await expect.poll(visibleKeyboards).toBe(1);
  await app.screenshot('today-keyboard-open');
  await dismissKeyboard();
  await expectFieldValue(request, 'Demo slow cards');
  await expect(make).toBeVisible();
  await expect(make).toBeEnabled();
  const makeBox = await make.boundingBox();
  const pageBox = await screen.getByRole('scroll-view', { visible: true }).first().boundingBox();
  const tabBox = await screen.getByRole('tablist', 'Tab Bar', { exact: true }).boundingBox();
  expect(makeBox.y).toBeGreaterThanOrEqual(pageBox.y);
  expect(makeBox.y + makeBox.height).toBeLessThanOrEqual(Math.min(pageBox.y + pageBox.height, tabBox.y));
  await app.screenshot('today-keyboard-closed');
  await startTodayCard(screen, 'Demo slow cards', 1);
  await expect(screen.getByTestId('mira.today.page.3')).toBeVisible();
  await expect(screen.getByText('About 1 minute', { exact: true })).toBeVisible();
  await expect(screen.getByText('Mira is making idea 1 of 3', { exact: true })).toBeVisible();
  await app.screenshot(`d1-wait-${look}`);
  await expect(screen.getByText('A quick movement break', { exact: true, visible: true })).toBeVisible({ timeout: 30_000 });
  await app.screenshot(`d1-first-card-ready-${look}`);
  await expect(screen.getByText('About 1 minute', { exact: true })).not.toBeVisible({ timeout: 40_000 });
  await screen.getByTestId('mira.today.page.3').tap();
  await expect(screen.getByText('3 of 3', { exact: true })).toBeVisible();
  await expect(screen.getByText('A small pause in my day', { exact: true, visible: true })).toBeVisible();
  await app.screenshot(`d1-card-3-of-3-${look}`);
  await screen.getByTestId('mira.today.page.2').tap();
  await expect(screen.getByText('2 of 3', { exact: true })).toBeVisible();
  await expect(screen.getByText('My simple breakfast', { exact: true, visible: true })).toBeVisible();
  await screen.getByTestId('BackButton').tap();
  await expect(screen.getByTestId('mira.today.continue').first()).toBeVisible();
  await app.screenshot(`d1-today-continue-${look}`);
});

async function startTodayCard(screen: Screen, request: string, card: number) {
  await openToday(screen);
  await openLegacyIdeas(screen);
  if (request) {
    const field = homeRequest(screen);
    await fillText(field, request);
    await closeKeyboard(screen, field);
  }
  await tap(screen, makeToday(screen));
  await expect(screen.getByTestId('mira.today.page.3')).toBeVisible();
  await screen.getByTestId(`mira.today.page.${card}`).tap();
}

async function chooseTodayCard(screen: Screen, card: number, title: string) {
  await startTodayCard(screen, '', card);
  await expect(screen.getByText(title, { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  await tap(screen, screen.getByTestId(`mira.today.makeCard.${card}`));
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
}

async function expandAllReels(screen: Screen) {
  const archived = screen.getByText('Show archived projects', { exact: true });
  if (!await archived.count()) await tap(screen, screen.getByText('All Reels', { exact: true }).first());
  await expect(archived).toBeAttached();
}

async function sendAsk(screen: Screen, askId: string, request: string) {
  const bar = screen.getByTestId(askId, { visible: true });
  await expect(bar).toHaveCount(1);
  await fillText(bar, request);
  await closeKeyboard(screen, bar);
  const send = screen.getByRole('button', 'Send to Mira', { exact: true, visible: true });
  await expect(send).toHaveCount(1);
  await expect(send).toBeVisible();
  await send.tap();
}

async function startShooting(screen: Screen) {
  await expect(screen.getByTestId('Your Reel').first()).toBeAttached({ timeout: 45_000 });
  await tapVisibleControl(screen, screen.getByTestId('mira.shots.film'), { momentum: 'fast' });
}

async function openProjectFromList(screen: Screen, title: string) {
  await openTab(screen, 'My Brand');
  await backOut(screen);
  await expandAllReels(screen);
  const row = screen.getByText(title, { exact: true }).first();
  await scrollToControl(screen, row);
  await row.tap();
}

test('S1 B1 the Projects shot list asks her to approve the words before filming', { tags: ['@brand', '@words', '@shots', '@core'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await openProjectFromList(screen, 'A quick movement break');
  const back = screen.getByTestId('BackButton');
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
  await back.tap();
  const shotsSection = await sectionControl(screen, 'Shots');
  await scrollToControl(screen, shotsSection, 'up');
  await tap(screen, shotsSection);
  const approveLink = screen.getByTestId('mira.shots.approve');
  await scrollToControl(screen, approveLink, 'either');
  await expect(approveLink).toBeVisible();
  await expect(screen.getByRole('button', 'Start filming', { exact: true })).not.toBeVisible();
  await app.screenshot(`s1-b1-shots-approve-${look}`);
  await tap(screen, approveLink);
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(screen.getByText('Shot 1 of 3', { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  await back.tap();
  const continueLink = screen.getByRole('button', 'Continue filming', { exact: true });
  await scrollToControl(screen, continueLink);
  await expect(continueLink).toBeVisible();
  await expect(screen.getByTestId('mira.shots.approve')).not.toBeVisible();
  await app.screenshot(`s1-b1-shots-approved-${look}`);
});

test('S1 B2 open filming closes its controls when the approval is undone', { tags: ['@brand', '@words', '@shots'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await chooseTodayCard(screen, 2, 'My simple breakfast');
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(screen.getByText('Shot 1 of 3', { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  const mark = screen.getByRole('button', 'Mark filmed', { exact: true });
  const next = screen.getByRole('button', 'Next', { exact: true });
  for (let shot = 1; shot <= 2; shot += 1) {
    await tap(screen, mark);
    await tap(screen, next);
  }
  await openProjectFromList(screen, 'My simple breakfast');
  await tap(screen, await sectionControl(screen, 'Shots'));
  await (await menuControl(screen, 'Plan options')).tap();
  await screen.getByRole('button', 'Undo last content change', { exact: true }).tap();
  await openTab(screen, 'Home');
  const message = screen.getByTestId('mira.approveFirst.message');
  await expect(message).toBeVisible();
  await expect(screen.getByRole('button', 'Mark filmed', { exact: true })).not.toBeVisible();
  await expect(screen.getByText('Shot 3 of 3', { exact: true, visible: true })).not.toBeVisible();
  await app.screenshot(`s1-b2-filming-gate-${look}`);

  await launchMira(app, screen, device);
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible({ timeout: 45_000 });
  await expect(message).not.toBeVisible();
  await app.screenshot(`s1-b2-relaunch-words-${look}`);
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(screen.getByText('Shot 3 of 3', { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  await expect(screen.getByText('2 filmed by you', { exact: true, visible: true })).toBeVisible();
  await app.screenshot('m01-filming-progress-after-undo');
  await openTab(screen, 'My Brand');
  await (await menuControl(screen, 'Plan options')).tap();
  await screen.getByRole('button', 'Undo last content change', { exact: true }).tap();
  await openTab(screen, 'Home');
  await expect(message).toBeVisible();
  await tap(screen, screen.getByTestId('mira.approveFirst.words'));
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(screen.getByText('Shot 3 of 3', { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  await scrollToControl(screen, mark);
  await expect(mark).toBeVisible();
  await screen.getByTestId('BackButton').tap();
  const planStep = screen.getByTestId('mira.task.step');
  await scrollToControl(screen, planStep, 'up', undefined, { momentum: 'fast' });
  await expect(planStep).toBeVisible();
  await expect(planStep).toHaveText('3 / 6');
});

test('S1 B3 Continue says Approve your words until she approves', { tags: ['@home', '@words'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await chooseTodayCard(screen, 3, 'A small pause in my day');
  await openToday(screen);
  const continueCard = screen.getByTestId('mira.today.continue').first();
  await expect(continueCard).toBeVisible();
  await expect(screen.getByText('Approve your words', { exact: true })).toBeVisible();
  await expect(screen.getByText('Start filming', { exact: true })).not.toBeVisible();
  await app.screenshot(`s1-b3-continue-approve-${look}`);
  await continueCard.tap();
  await expect(screen.getByTestId('mira.words.approve')).toBeVisible();
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await startShooting(screen);
  await expect(screen.getByText('Shot 1 of 3', { exact: true, visible: true })).toBeVisible({ timeout: 45_000 });
  await openToday(screen);
  await expect(screen.getByText('Continue filming', { exact: true })).toBeVisible();
  await openTab(screen, 'My Brand');
  await backOut(screen);
  await expandAllReels(screen);
  await expect(screen.getByText('Filming · Continue filming', { exact: true }).first()).toBeVisible();
  await app.screenshot(`s1-b3-projects-stage-${look}`);
});

test('S1 B4 a full server shows Waiting to start and sends the idea again by itself', { tags: ['@home', '@d2'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await startTodayCard(screen, 'Demo busy server', 3);
  const waiting = screen.getByTestId('mira.today.waiting.3');
  await expect(waiting).toBeVisible({ timeout: 10_000 });
  await expect(screen.getByText('Mira is making idea 3 of 3', { exact: true, visible: true })).not.toBeVisible();
  await app.screenshot(`s1-b4-waiting-${look}`);
  await screen.getByTestId('BackButton').tap();
  const open = screen.getByTestId('mira.today.continue').first();
  await expect(open).toBeVisible();
  await expect(makeToday(screen)).not.toBeVisible();
  await app.screenshot(`s1-b4-today-open-${look}`);
  await open.tap();
  await expect(screen.getByTestId('mira.today.page.3')).toBeVisible();
  await expect(screen.getByText('About 1 minute', { exact: true })).not.toBeVisible({ timeout: 45_000 });
  await screen.getByTestId('mira.today.page.3').tap();
  await expect(screen.getByText('A small pause in my day', { exact: true, visible: true })).toBeVisible();
  await expect(waiting).not.toBeVisible();
  await app.screenshot(`s1-b4-all-ready-${look}`);
  await screen.getByTestId('BackButton').tap();
  await expect(screen.getByTestId('mira.ask.home')).toBeVisible();
});

test('S1 B5 Stop on an idea that the server never took ends as stopped', { tags: ['@home', '@d2'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await startTodayCard(screen, 'Demo stop unknown', 3);
  await expect(screen.getByTestId('mira.today.waiting.3')).toBeVisible({ timeout: 10_000 });
  await (await menuControl(screen, 'More')).tap();
  await tapMenuItem(screen, 'Stop this idea');
  await expect(screen.getByText('This idea was stopped.', { exact: true, visible: true })).toBeVisible();
  await expect(screen.getByRole('button', 'Try again', { exact: true, visible: true })).toBeVisible();
  await expect(screen.getByTestId('mira.today.waiting.3')).not.toBeVisible();
  await app.screenshot(`s1-b5-stopped-${look}`);
  await screen.getByTestId('mira.today.page.1').tap();
  await expect(screen.getByText('A quick movement break', { exact: true, visible: true })).toBeVisible();
  await screen.getByTestId('BackButton').tap();
  await expect(screen.getByTestId('mira.ask.home')).toBeVisible();
});

test('Profile Look setting', { tags: ['@consent'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device, true);
  await backOut(screen);
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  const setting = screen.getByTestId('mira.profile.look');
  await expect(setting).toBeVisible();
  for (const appearance of ['Dark', 'Light']) {
    const choice = setting.getByRole('button', appearance, { exact: true });
    await choice.tap();
    await expect(choice).toBeSelected();
    await app.screenshot(`profile-look-${appearance.toLowerCase()}`);
  }
});

test('crash log', { tags: ['@consent'] }, async ({ app, screen, device }) => {
  if (process.env.MIRA_E2E_INSTALL === '1') await device.installApp();
  await device.openApp(bundleId, {
    relaunch: true,
    launchArguments: [...fixtureLaunch(), '-MCO_DEBUG_CRASH', '1'],
  });
  await expect.poll(() => appIsRunning(screen), {
    timeout: 20_000,
    interval: 1_000,
    message: 'Mira should stop running after the deliberate debug crash.',
  }).toBe(false);

  await launchMira(app, screen, device);
  await backOut(screen);
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  const accountStatus = screen.getByText(/^(Connect account|Allowed|Not decided yet|Not allowed yet)$/);
  await scrollToControl(screen, accountStatus);
  const reports = screen.getByTestId('mira.profile.problemReports');
  if (await reports.count() > 0) {
    await scrollToControl(screen, reports);
    await expect(reports.getByText('Problem reports', { exact: true })).toBeVisible();
    await app.screenshot('profile-problem-reports-visible');
  } else {
    await app.screenshot('profile-problem-reports-absent');
  }
});

async function bottomAboveTabs(app: App, screen: Screen, end: Locator, askId: string, label: string) {
  await scrollToControl(screen, end);
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  const askBox = await screen.getByTestId(askId).boundingBox();
  const box = await end.boundingBox();
  if (['mira.ask.home', 'mira.ask.deals', 'mira.ask.brand'].includes(askId) || await tabs.isVisible()) {
    const tabBox = await tabs.boundingBox();
    expect(askBox.y + askBox.height).toBeLessThanOrEqual(tabBox.y);
  }
  expect(box.y).toBeGreaterThan(0);
  expect(box.y + box.height).toBeLessThanOrEqual(askBox.y - 8);
  await app.screenshot(label);
}

test('S2 Plan step by step uses plain microphone words and scrolls above the tab bar', { tags: ['@brand', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openToday(screen);
  await expect(makeToday(screen)).toHaveCount(1);
  await expect(homeAskBar(screen)).toHaveCount(0);
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  await tap(screen, screen.getByTestId('mira.profile.stepByStep'));
  const note = screen.getByText('Your voice stays on this phone. Check the words before you send them.', { exact: true });
  await bottomAboveTabs(app, screen, note, 'mira.ask.reel', 's2-microphone-note');
  const timeNote = screen.getByText(
    'You can change these. This is time to get ready and film. Set the Reel length below.', { exact: true },
  );
  await bottomAboveTabs(app, screen, timeNote, 'mira.ask.reel', 's3-filming-time-note');
  await bottomAboveTabs(app, screen, screen.getByRole('button', 'Share current plan', { exact: true }), 'mira.ask.reel', 's2-step-by-step-bottom');
});

test('S2 resumes cards, words, filming plan and filming with content clear of the tab bar', { tags: ['@home', '@words', '@shots', '@reel'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await startTodayCard(screen, '', 1);
  const card = screen.getByTestId('mira.today.makeCard.1');
  await expect(card).toBeVisible();
  await launchMira(app, screen, device);
  await expect(screen.getByTestId('mira.today.page.1')).toBeVisible();
  await screen.getByTestId('mira.today.page.1').tap();
  const selectedCard = screen.getByRole('scroll-view', { visible: true }).filter({ has: card }).last();
  const change = selectedCard.getByRole('button', 'Change something', { exact: true });
  await bottomAboveTabs(app, screen, change, 'mira.ask.todayCards', 's2-resume-today-cards');
  await tap(screen, card);
  const approve = screen.getByTestId('mira.words.approve');
  await launchMira(app, screen, device);
  await expect(approve).toBeVisible();
  await bottomAboveTabs(app, screen, screen.getByTestId('mira.words.change'), 'mira.ask.words', 's2-resume-words');

  await openTab(screen, 'My Brand');
  await backOut(screen);
  await expandAllReels(screen);
  await bottomAboveTabs(app, screen, screen.getByRole('button', 'Delete', { exact: true }).last(), 'mira.ask.brand', 's2-projects-bottom');
  const row = screen.getByText('A quick movement break', { exact: true }).first();
  await scrollToControl(screen, row, 'up');
  await row.tap();
  await screen.getByTestId('BackButton').tap();
  await bottomAboveTabs(app, screen, screen.getByRole('button', 'Share current plan', { exact: true }), 'mira.ask.script', 's2-script-bottom');
  await scrollToControl(screen, screen.getByRole('textbox', 'Project name', { exact: true }), 'up');
  const shots = await sectionControl(screen, 'Shots');
  await scrollToControl(screen, shots, 'up');
  await tap(screen, shots);
  const plan = screen.getByText('Your filming plan', { exact: true });
  await expect(plan).toBeVisible();
  await launchMira(app, screen, device);
  await expect(plan).toBeVisible();
  const opening = screen.getByText("Here's a movement I do between tasks.", { exact: true }).first();
  await bottomAboveTabs(app, screen, opening, 'mira.ask.shots', 's2-shot-one-text');
  await bottomAboveTabs(app, screen, screen.getByText(/^Record for about \d+ seconds\.$/).last(), 'mira.ask.shots', 's2-resume-plan');

  const approval = screen.getByTestId('mira.shots.approve');
  await scrollToControl(screen, approval, 'up');
  await tap(screen, approval);
  await tap(screen, approve);
  await startShooting(screen);
  const filming = screen.getByText('Shot 1 of 3', { exact: true });
  await expect(filming).toBeVisible();
  await launchMira(app, screen, device);
  await expect(filming).toBeVisible();
  await bottomAboveTabs(app, screen,
    screen.getByText('Mira does not record or analyse footage. Filmed is progress you report yourself.', { exact: true }),
    'mira.ask.shooting', 's2-resume-filming');
});

test('S3 relaunch keeps the sample projects', { tags: ['@reel', '@brand'] }, async ({ app, screen, device }) => {
  await device.closeApp();
  await launchMira(app, screen, device);
  await openToday(screen);
  for (let step = 0; step < 2; step += 1) {
    await screen.getByRole('button', 'Profile', { exact: true }).tap();
    await tap(screen, screen.getByTestId('mira.profile.demo'));
    await expect(screen.getByText('Example — not your content')).toBeVisible();
    await backOut(screen);
  }
  await openTab(screen, 'My Brand');
  await backOut(screen);
  await expandAllReels(screen);
  const rows = screen.getByRole('button', 'Rename', { exact: true });
  const count = await rows.count();
  expect(count).toBeGreaterThanOrEqual(2);
  await launchMira(app, screen, device);
  await expandAllReels(screen);
  await expect(rows).toHaveCount(count);
  await app.screenshot('sample-projects-after-relaunch');
});

test('S3 an isolated damaged library restores its last safe save', { tags: ['@reel', '@brand'] }, async ({ app, screen, device }) => {
  expect(fixtureSessionArguments.length).toBe(2);
  const session = fixtureSessionArguments[1];
  await device.openApp(bundleId, {
    relaunch: true,
    launchArguments: [
      ...english, '-MCO_FORCE_FIXTURE_UI', '1', '-MCO_QA_SESSION', `${session}-damaged-${Date.now()}`,
      '-MCO_QA_DAMAGED_LIBRARY', '1',
    ],
  });
  await waitForMobileApp(screen);
  await dismissSystemVerification(screen);
  await expect(screen.getByText(/Recovered your last safe save/)).toBeVisible();
  await app.screenshot('damaged-file-restored');
  await screen.getByRole('button', 'Try opening saved work again', { exact: true }).tap();
  await expect(screen.getByTestId('mira.fixture.profile')).toBeVisible();
  await openTab(screen, 'My Brand');
  await expandAllReels(screen);
  await expect(screen.getByText('Recovered sample Reel', { exact: true })).toBeVisible();
  await app.screenshot('recovered-project');
});

test('S3 editing a confirmed sample brief requires review again', { tags: ['@brand', '@deals'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openToday(screen);
  await screen.getByRole('button', 'Profile', { exact: true }).tap();
  await tap(screen, screen.getByTestId('mira.profile.demo'));
  await expect(screen.getByText('Example — not your content')).toBeVisible();
  const brief = screen.getByRole('button', 'Add brand requirements', { exact: true });
  await tap(screen, brief);
  const original = screen.getByRole('textbox', 'Original brand requirements', { exact: true });
  const keyboard = screen.getByRole('window', 'Next keyboard', { exact: true });
  await fillText(original, 'Caption: Oats from home');
  await original.press('Enter');
  await expect(keyboard).not.toBeVisible();
  await tap(screen, screen.getByRole('button', 'Extract proposed requirements', { exact: true }));
  const close = screen.getByRole('button', 'Close', { exact: true });
  await expect(close).not.toBeVisible();
  const use = screen.getByRole('button', 'Use this', { exact: true });
  await scrollToControl(screen, use, 'up');
  await tap(screen, use);
  await tap(screen, brief);
  const confirm = screen.getByRole('button', 'Confirm these requirements', { exact: true });
  await scrollToControl(screen, confirm);
  await expect(screen.getByText('Unresolved details', { exact: true })).toBeAttached();
  await tap(screen, confirm);
  const confirmed = screen.getByText(/^Brand requirements confirmed ·/);
  await expect(confirmed).toBeAttached();
  await tap(screen, brief);
  await fillText(original, 'Caption: A new caption');
  await original.press('Enter');
  await expect(keyboard).not.toBeVisible();
  await expect(screen.getByText(/^Source changed ·/)).toBeAttached();
  await scrollToControl(screen, confirm);
  await expect(confirm).toBeDisabled();
  await app.screenshot('brief-source-changed');
  await close.tap();
  await expect(confirmed).not.toBeAttached();
});

test('S3 server backoff shows Waiting to try again and can stop', { tags: ['@home', '@d2'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await startTodayCard(screen, 'Demo server retry', 1);
  const selected = screen.getByTestId('mira.today.page.1');
  await expect(selected).toBeSelected();
  await expect(selected).toHaveAccessibleName('Idea 1 of 3, Waiting to try again');
  await expect(screen.getByText('Waiting to try again', { exact: true, visible: true }).first()).toBeVisible();
  await app.screenshot('waiting-to-try-again');
  await stopLeftoverIdeasAfterOpening(screen);
});

async function stopLeftoverIdeasAfterOpening(screen: Screen) {
  await screen.getByTestId('BackButton').tap();
  await stopLeftoverIdeas(screen);
  await expect(homeQuestion(screen)).toBeVisible();
  await expect(homeAskBar(screen)).toHaveCount(0);
}

test('S3 denied speech shows one Settings action and still accepts typing', { tags: ['@home'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openToday(screen);
  const mic = homeMic(screen);
  await expect(mic).toHaveAccessibleName('Speak instead of typing');
  await app.screenshot('mic-idle');
  const settings = screen.getByRole('button', 'Open Settings', { exact: true, visible: true });
  await denySpeechPermission(screen, mic);
  await expect(settings).toHaveCount(1);
  await expect(mic).toHaveAccessibleName('Open Settings');
  await expect(screen.getByRole('alert')).not.toBeVisible();
  await app.screenshot('mic-denied');
  const request = homeRequest(screen);
  await fillText(request, 'Film a sample clip at home');
  await request.press('Enter');
  await expect(screen.getByRole('window', 'Next keyboard', { exact: true })).not.toBeVisible();
  await expectFieldValue(request, 'Film a sample clip at home');
  await app.screenshot('mic-denied-typing');
});

const wordsApprove = (screen: Screen) => screen.getByTestId('mira.words.approve');
const wordsStart = (screen: Screen) => screen.getByTestId('mira.words.start');
const shotUpdate = (screen: Screen) => screen.getByRole('button', 'Update shot list', { exact: true });
const firstShot = (screen: Screen) => screen.getByText('Shot 1 of 3', { exact: true, visible: true });

test('M03 undo restores the previous card title, selected idea and filming constraints', { tags: ['@home', '@reel', '@words', '@shots'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await startTodayCard(screen, '12 minutes at home', 1);
  await tap(screen, screen.getByTestId('mira.today.makeCard.1'));
  await screen.getByTestId('BackButton').tap();
  await screen.getByTestId('mira.today.page.2').tap();
  const second = screen.getByTestId('mira.today.makeCard.2');
  const card = screen.getByRole('scroll-view', { visible: true }).filter({ has: second }).last();
  await tap(screen, card.getByRole('button', 'Change something', { exact: true }));
  const note = screen.getByRole('textbox', 'What would help?', { exact: true });
  const request = '4 minutes in the kitchen';
  await note.tap();
  await expect.poll(async () => (await mobileKeyboard(screen)).count()).toBe(1);
  await fillText(note, request);
  await expect.poll(async () => (await mobileKeyboard(screen)).count()).toBe(1);
  const keyboard = await mobileKeyboard(screen);
  await expect(keyboard).toBeVisible();
  await closeKeyboard(screen, note);
  await expect(note).not.toBeFocused();
  await expectFieldValue(note, request);
  await note.tap();
  await expect(keyboard).toBeVisible();
  await screen.getByText('Change this idea', { exact: true }).tap();
  await expect(keyboard).not.toBeVisible();
  await note.tap();
  await expect(keyboard).toBeVisible();
  const propose = screen.getByRole('button', 'Propose change', { exact: true });
  await expect(propose).toBeVisible();
  await expect(propose).toBeEnabled();
  const [buttonBox, keyboardBox] = await Promise.all([propose.boundingBox(), keyboard.boundingBox()]);
  if (keyboardBox.y > 0) {
    expect(buttonBox.y + buttonBox.height).toBeLessThanOrEqual(keyboardBox.y);
  }
  await app.screenshot('ask-mira-button-above-keyboard');
  await propose.tap();
  await expect(screen.getByText('About 4 min to film', { exact: true })).toBeVisible();
  await tap(screen, second);
  await openProjectFromList(screen, 'My simple breakfast');
  await expect(wordsApprove(screen)).toBeVisible();
  await screen.getByTestId('BackButton').tap();
  await tap(screen, await sectionControl(screen, 'Script'));
  await tap(screen, screen.getByRole('button', 'Undo last content change', { exact: true }));
  const title = screen.getByRole('textbox', 'Project name', { exact: true });
  await scrollToControl(screen, title, 'up');
  await expectFieldValue(title, 'A quick movement break');
  await expect(screen.getByText('Show the movement from start to finish.', { exact: true }).first()).toBeAttached();
  await tap(screen, await sectionControl(screen, 'Shots'));
  await sendAsk(screen, 'mira.ask.shots', 'Explain this plan');
  await tap(screen, screen.getByRole('button', 'Explain this plan', { exact: true }));
  const explanation = screen.getByText(/^This Reel is planned for Home, with 12 minutes/);
  await scrollToControl(screen, explanation);
  await expect(explanation).toBeVisible();
  await app.screenshot('m03-undo-card-constraints');
});

test('M04 updating stale shots routes to explicit approval before generating', { tags: ['@words', '@shots'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await tap(screen, screen.getByTestId('mira.words.simpler'));
  await tap(screen, screen.getByTestId('mira.words.use'));
  await openProjectFromList(screen, 'A quick movement break');
  await screen.getByTestId('BackButton').tap();
  await tap(screen, await sectionControl(screen, 'Shots'));
  await tap(screen, shotUpdate(screen));
  await expect(wordsApprove(screen)).toBeVisible();
  await expect(wordsStart(screen)).not.toBeAttached();
  await app.screenshot('m04-update-requires-approval');
  await tap(screen, wordsApprove(screen));
  await startShooting(screen);
  await expect(firstShot(screen)).toBeVisible({ timeout: 45_000 });
});

test('M05 M06 Projects proposal needs Use this and mismatched dialogue blocks open filming', { tags: ['@brand', '@words', '@shots'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await tap(screen, wordsApprove(screen));
  await startShooting(screen);
  await expect(firstShot(screen)).toBeVisible();
  await app.screenshot('m05-hook-prefixed-script-filming');
  await screen.getByTestId('BackButton').tap();
  await screen.getByTestId('BackButton').tap();
  await openProjectFromList(screen, 'A quick movement break');
  await tap(screen, await sectionControl(screen, 'Shots'));
  await sendAsk(screen, 'mira.ask.shots', 'Replace the first shot words with sugar.');
  const note = screen.getByRole('textbox', 'What would help?', { exact: true });
  await expect(note).toBeVisible();
  await expectFieldValue(note, 'Replace the first shot words with sugar.');
  await tap(screen, screen.getByRole('button', 'Propose change', { exact: true }));
  await openTab(screen, 'Home');
  await expect(wordsStart(screen)).toBeVisible({ timeout: 60_000 });
  await expect(firstShot(screen)).not.toBeAttached();
  await app.screenshot('m06-words-awaits-explicit-filming');
  await tap(screen, wordsStart(screen));
  await startShooting(screen);
  await expect(firstShot(screen)).toBeVisible();
  await openTab(screen, 'My Brand');
  const use = screen.getByRole('button', 'Use this', { exact: true });
  await tap(screen, use);
  const warning = screen.getByText('Mira needs to update the shots', { exact: true });
  await scrollToControl(screen, warning);
  await expect(warning).toBeVisible();
  await expect(screen.getByTestId('mira.shots.film')).not.toBeAttached();
  await openTab(screen, 'Home');
  await expect(warning).toBeVisible();
  await expect(shotUpdate(screen)).toHaveCount(1);
  await expect(firstShot(screen)).not.toBeAttached();
  await expect(screen.getByText('Add the sugar.', { exact: true })).not.toBeAttached();
  await expect(screen.getByRole('button', 'Mark filmed', { exact: true })).not.toBeAttached();
  await app.screenshot('m05-wrong-dialogue-blocked');
});

test('M13 permission withdrawal stops a waiting card with its request still saved', { tags: ['@home', '@consent'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  const request = 'Demo permission withdrawn while waiting';
  await startTodayCard(screen, request, 3);
  const waiting = screen.getByTestId('mira.today.waiting.3');
  await expect(waiting).toBeVisible();
  const third = screen.getByTestId('mira.today.page.3');
  await expect(third).toHaveAccessibleName('Idea 3 of 3, did not load', { timeout: 45_000 });
  await third.tap();
  await expect(third).toBeSelected();
  await expect(screen.getByText('This idea was stopped.', { exact: true })).toBeVisible({ timeout: 45_000 });
  await expect(screen.getByText('AI permission is off. Your words are saved.', { exact: true })).toBeVisible();
  await expect(waiting).not.toBeAttached();
  await app.screenshot('m13-permission-withdrawal-stopped');
  await expect(screen.getByTestId('mira.today.makeCard.3')).not.toBeAttached();
});

test('M14 a different account cannot start a saved unsent card', { tags: ['@home', '@consent'] }, async ({ app, screen, device }) => {
  const relaunch = async (owner: string) => {
    await device.openApp(bundleId, { relaunch: true, launchArguments: [
      ...english, '-MCO_FORCE_FIXTURE_UI', '1', '-MCO_QA_SESSION', `${sampleSession}-ownership`,
      '-MCO_QA_FIXTURE_CREATOR', owner,
    ] });
    await waitForMobileApp(screen);
    await dismissSystemVerification(screen);
  };
  await relaunch('B8C9289A-D541-40BA-91B0-64D9390D188A');
  await startTodayCard(screen, 'Demo stop unknown', 3);
  await expect(screen.getByTestId('mira.today.waiting.3')).toBeVisible();
  await relaunch('89725BE6-737E-4F48-A2D9-78A11B720D7F');
  await screen.getByTestId('mira.today.page.3').tap();
  await expect(screen.getByText('This belongs to another account', { exact: true })).toBeVisible();
  await expect(screen.getByTestId('mira.today.waiting.3')).not.toBeAttached();
  await app.screenshot('m14-unsent-card-account-refused');
});

test('M16 Home filming preserves the My Brand Script section for the same Reel', { tags: ['@home', '@shots', '@brand', '@words'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await tap(screen, wordsApprove(screen));
  await startShooting(screen);
  await expect(firstShot(screen)).toBeVisible();
  await openProjectFromList(screen, 'A quick movement break');
  const script = await sectionControl(screen, 'Script');
  const share = screen.getByRole('button', 'Share current plan', { exact: true });
  await tap(screen, script);
  await expect(script).toBeSelected();
  await scrollToControl(screen, share);
  await openTab(screen, 'Home');
  await expect(firstShot(screen)).toBeVisible();
  await openTab(screen, 'My Brand');
  await scrollToControl(screen, script, 'up', undefined, { momentum: 'fast' });
  await expect(script).toBeSelected();
  await launchMira(app, screen, device);
  await expect(await sectionControl(screen, 'Script')).toBeSelected();
  await app.screenshot('m16-projects-script-section');
  await scrollToControl(screen, share);
  await openTab(screen, 'Home');
  await expect(firstShot(screen)).toBeVisible();
});

test('M17 a rejected update keeps Retry as the next step and retry reaches filming', { tags: ['@home', '@shots', '@d2'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await startTodayCard(screen, 'Demo rejected shot update', 1);
  await tap(screen, screen.getByTestId('mira.today.makeCard.1'));
  await tap(screen, screen.getByTestId('mira.words.simpler'));
  await tap(screen, screen.getByTestId('mira.words.use'));
  await tap(screen, wordsApprove(screen));
  const rejection = screen.getByText('Mira needs to update the shots.', { exact: true, visible: true });
  await expect(rejection).toBeVisible({ timeout: 45_000 });
  await expect(screen.getByRole('button', 'OK', { exact: true, visible: true })).toHaveCount(1);
  await device.alert('accept');
  await expect(rejection).not.toBeVisible();
  const retry = screen.getByTestId('mira.words.shots.retry');
  await scrollToControl(screen, retry);
  await expect(retry).toBeVisible();
  await expect(screen.getByTestId('mira.words.change')).not.toBeAttached();
  await expect(wordsStart(screen)).not.toBeAttached();
  await app.screenshot('m17-rejected-update-retry');
  await tap(screen, retry);
  await startShooting(screen);
  await expect(firstShot(screen)).toBeVisible({ timeout: 45_000 });
});

test('M19 missing Instagram permission offers Connect again in the sample library', { tags: ['@insights', '@consent', '@core'] }, async ({ app, screen, device }) => {
  await device.openApp(bundleId, { relaunch: true, launchArguments: [...fixtureLaunch(), '-MCO_INSIGHTS_SCENARIO', 'permission'] });
  await waitForMobileApp(screen);
  await dismissSystemVerification(screen);
  await openToday(screen);
  await screen.getByTestId('mira.fixture.profile').tap();
  await tap(screen, screen.getByTestId('mira.profile.insights'));
  await expect(screen.getByText('Permission needed', { exact: true })).toBeVisible();
  const reconnect = screen.getByRole('button', 'Connect again', { exact: true });
  await expect(reconnect).toBeVisible();
  await app.screenshot('m19-instagram-reconnect');
  await tap(screen, reconnect);
  await expect(screen.getByText('Instagram connection is unavailable in the sample library.', { exact: true })).toBeVisible();
});

const typeSampleInterviewAnswer = (answer: Locator, value: string) =>
  answer.pressSequentially(value, { delay: 0, timeout: 90_000 });

test('E2 interview accepts typing with speech denied, and the edited brand doc survives relaunch', { tags: ['@brand'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await openTab(screen, 'My Brand');
  await screen.getByTestId('mira.brand.start').tap();
  await answerBrandInterview(app, screen, next => tap(screen, next), {
    checkDeniedSpeech: true, enterAnswer: typeSampleInterviewAnswer,
  });
  const pillar = screen.getByTestId('mira.brand.pillars.1');
  await expect(pillar).toBeVisible();
  expect(await pillar.inputValue()).toBe('Training after 60');
  await fillText(pillar, 'HYROX after 60');
  await expect(pillar).toBeFocused();
  await app.screenshot('e2-brand-doc-review');
  await closeKeyboard(screen, pillar);
  const confirm = screen.getByTestId('mira.brand.confirm');
  await tap(screen, confirm);
  const saved = screen.getByTestId('mira.brand.saved');
  const savedPillar = saved.filter({ hasText: /^HYROX after 60$/ });
  await expect(savedPillar).toBeAttached();
  await app.screenshot('e2-brand-doc-confirmed');
  await launchMira(app, screen, device);
  await expect(savedPillar).toBeVisible();
  await expect(saved.filter({ hasText: /^Share more training Reels$/ })).toBeAttached();
  await expect(confirm).not.toBeAttached();
});

for (const [instagram, override] of [
  ['notconnected', 'ask'], ['ready', 'ask'], ['ready', 'not-now'], ['ready', 'allow'],
]) {
  test(`E2 Instagram results permission: ${instagram} / ${override}`, { tags: ['@brand', '@home', '@consent', '@insights'] }, async ({ app, screen, device }) => {
    const overrides = ['-MCO_INSIGHTS_SCENARIO', instagram, '-MCO_QA_INSTAGRAM_RESULTS', override];
    await launchMira(app, screen, device, false, overrides);
    const prompt = screen.getByTestId('mira.instagramResults.question');
    const make = makeToday(screen);
    if (instagram === 'ready' && override === 'ask') {
      await openToday(screen);
      await expect(prompt).not.toBeAttached();
      await tap(screen, make);
      await expect(prompt).toBeVisible();
      await app.screenshot('e2-instagram-permission-from-pick');
      await launchMira(app, screen, device, false, overrides);
    }
    await openTab(screen, 'My Brand');
    await expect(prompt).not.toBeAttached();
    await screen.getByTestId('mira.brand.start').tap();
    if (instagram === 'ready' && override === 'ask') {
      await expect(prompt).toHaveText('Use your Instagram results to pick ideas');
      await expect(screen.getByTestId('mira.instagramResults.allow')).toBeVisible();
      await expect(screen.getByTestId('mira.instagramResults.notNow')).toBeVisible();
      await app.screenshot('e2-instagram-permission');
      return;
    }
    await expect(screen.getByTestId('mira.brand.answer')).toBeVisible();
    await expect(prompt).not.toBeAttached();
    if (instagram === 'notconnected') return;
    await answerBrandInterview(app, screen, next => tap(screen, next), { enterAnswer: typeSampleInterviewAnswer });
    const item = screen.getByTestId('mira.brand.dos.1');
    await scrollToControl(screen, item);
    expect(await item.inputValue()).toBe(override === 'allow' ? 'Build on your Instagram results' : 'Show simple steps');
    await tap(screen, screen.getByTestId('mira.brand.confirm'));
    await openTab(screen, 'Home');
    await tap(screen, make);
    await expect(screen.getByTestId('mira.pick.reason')).toHaveText(override === 'allow'
      ? 'Your early-morning training Reels reach the most people.'
      : 'This fits the themes you confirmed in My Brand.');
    await expect(prompt).not.toBeAttached();
    await app.screenshot(`e2-instagram-${override}-pick`);
  });
}

test('E2 Home shows another idea and asks for pictures only for the Reel she makes', { tags: ['@ghost', '@home', '@reel', '@shots', '@d2'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo E2 pick';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await openToday(screen);
  const input = homeRequest(screen);
  await fillText(input, scenario);
  await closeKeyboard(screen, input);
  await tap(screen, makeToday(screen));
  await expect(screen.getByTestId('mira.pick.wait')).toBeVisible();
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(1);
  await d2Fixture(scenario, { card: 1, finish: true });

  const title = screen.getByTestId('mira.pick.title');
  const reason = screen.getByTestId('mira.pick.reason');
  await expect(title).toHaveText('A quiet breakfast');
  await expect(reason).toHaveText('You can film this in one place with things you already have.');
  await app.screenshot('e2-pick-with-reason');

  await sendAsk(screen, 'mira.ask.home', 'Show another idea');
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(2);
  await d2Fixture(scenario, { card: 2, finish: true });
  await expect(title).toHaveText('A table by the window');
  await expect(reason).toBeVisible();
  expect((await d2Fixture(scenario)).map(item => item.optedIn)).toEqual([0, 0]);
  await app.screenshot('e2-another-idea');

  await tap(screen, screen.getByTestId('mira.pick.make'));
  await openPickedShotList(app, screen);
  const shotPicture = screen.getByTestId('mira.shot.picture.1');
  const picture = shotPicture.getByRole('image', 'AI picture for shot 1', { exact: true, visible: true });
  await scrollToControl(screen, screen.getByTestId('mira.shot.picture.1'));
  await expect(picture).toBeVisible({ timeout: 45_000 });
  const stats = await d2Fixture(scenario);
  expect(stats.find(item => item.card === 1)?.optedIn).toBe(0);
  expect(stats.find(item => item.card === 2)?.optedIn).toBeGreaterThan(0);
  expect(stats.map(item => item.starts)).toEqual([1, 1]);
  expect(stats.every(item => item.dealChecklist === undefined)).toBe(true);
  await app.screenshot('e2-picked-shot-list-pictures');
  await launchMira(app, screen, device);
  const film = screen.getByTestId('mira.shots.film');
  await scrollToControl(screen, film, 'down', undefined, { momentum: 'fast' });
  await expect(film).toBeVisible();
});

const e3Button = (screen: Screen, name: string) => screen.getByRole('button', name, { exact: true });
const e3Text = (screen: Screen, value: string) => screen.getByText(value, { exact: true });

async function pasteDeal(screen: Screen, device: Device, brief: string) {
  await openTab(screen, 'Deals');
  await tap(screen, e3Button(screen, 'Paste a brief'));
  await expect(e3Button(screen, 'Read this brief')).toBeDisabled();
  await device.setClipboard(brief);
  await expect(screen.getByTestId('mira.deals.paste')).toBeEnabled();
  await tap(screen, screen.getByTestId('mira.deals.paste'));
  const field = screen.getByRole('textbox', 'Brand brief', { exact: true });
  expect(await field.inputValue()).toBe(brief);
  return field;
}

async function confirmSampleDeal(screen: Screen, device: Device) {
  await pasteDeal(screen, device, e3Brief);
  await tap(screen, e3Button(screen, 'Read this brief'));
  await expect(e3Text(screen, 'Check these details against your brief.')).toBeVisible();
  await tap(screen, e3Button(screen, 'Looks right'));
}

test('E3 paste reads six deliverables, shows unresolved terms and saves only on confirmation', { tags: ['@deals', '@home'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await pasteDeal(screen, device, e3Brief);
  await app.screenshot('e3-paste-brief');
  await tap(screen, e3Button(screen, 'Read this brief'));
  await expect(e3Text(screen, 'Peak Sip')).toBeVisible();
  await expect(e3Text(screen, '₹25,000 + GST')).toBeAttached();
  await expect(e3Text(screen, 'Due 8 December 2026.')).toBeAttached();
  await app.screenshot('e3-deal-review');
  for (const excerpt of e3Deliverables) await expect(e3Text(screen, excerpt)).toBeAttached();
  await expect(e3Text(screen, '#ad')).toBeAttached();
  const discount = e3Text(screen, 'SIP20');
  await scrollToControl(screen, discount);
  await expect(discount).toBeVisible();
  const unresolved = e3Text(screen, 'Ask the brand for the shop link.');
  await scrollToControl(screen, unresolved);
  await expect(unresolved).toBeVisible();
  await app.screenshot('e3-unresolved');
  await openToday(screen);
  await expect(e3Button(screen, 'Open deal for Peak Sip')).toHaveCount(0);
  await openTab(screen, 'Deals');
  await tap(screen, e3Button(screen, 'Looks right'));
  await expect(e3Text(screen, 'Peak Sip')).toBeVisible();
  await launchMira(app, screen, device);
  await openTab(screen, 'Deals');
  await tap(screen, e3Button(screen, 'Open deal for Peak Sip'));
  await expect(e3Text(screen, 'Peak Sip')).toBeVisible();
  await scrollToControl(screen, discount);
  await expect(discount).toBeVisible();
  await expect(e3Button(screen, 'Looks right')).toHaveCount(0);
});

test('E3 tracker records four dates in order and keeps them after relaunch', { tags: ['@deals', '@home'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await confirmSampleDeal(screen, device);
  const steps = [
    ['Posted', 'Mark as posted'], ['Brand told', 'Mark brand told'],
    ['Confirmed', 'Mark as confirmed'], ['Paid', 'Mark as paid'],
  ] as const;
  const dates: string[] = [];
  for (const [label, action] of steps) {
    const row = device.locator(`role=Other label="${label}"`);
    await scrollToControl(screen, row);
    await expect(row).toHaveValue('Pending');
    await tap(screen, e3Button(screen, action));
    await expect(row).toHaveValue(/\d{4}/);
    dates.push(await row.inputValue());
  }
  await app.screenshot('e3-tracker-paid');
  await launchMira(app, screen, device);
  await openTab(screen, 'Deals');
  await tap(screen, e3Button(screen, 'Open deal for Peak Sip'));
  for (const [index, [label, action]] of steps.entries()) {
    const row = device.locator(`role=Other label="${label}"`);
    await scrollToControl(screen, row);
    await expect(row).toHaveValue(dates[index]!);
    await expect(e3Button(screen, action)).toHaveCount(0);
  }
  await e3Button(screen, 'Close').tap();
  await openToday(screen);
  await expect(e3Button(screen, 'Open deal for Peak Sip')).toHaveCount(0);
});

test('E3 Home shows the reviewed deal fee and deadline and opens that deal', { tags: ['@home', '@deals'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await confirmSampleDeal(screen, device);
  await e3Button(screen, 'Close').tap();
  await openToday(screen);
  await expect(e3Text(screen, 'Peak Sip')).toBeVisible();
  await expect(e3Text(screen, '₹25,000 + GST')).toBeVisible();
  await expect(e3Text(screen, 'Due 8 December 2026.')).toBeVisible();
  await app.screenshot('e3-home-deal');
  await tap(screen, e3Button(screen, 'Open deal for Peak Sip'));
  const markPosted = e3Button(screen, 'Mark as posted');
  await scrollToControl(screen, markPosted);
  await expect(markPosted).toBeVisible();
});

test('E2 and E3 Home sends the reviewed deal and opens its mapped shot list', { tags: ['@home', '@deals', '@reel', '@shots', '@d2'] }, async ({ app, screen, device }) => {
  const scenario = 'Demo E2 pick';
  await d2Fixture(scenario, { begin: true });
  await launchMira(app, screen, device);
  await confirmSampleDeal(screen, device);
  await e3Button(screen, 'Close').tap();
  await openToday(screen);
  await sendAsk(screen, 'mira.ask.home', scenario);
  await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(1);
  const [request] = await d2Fixture(scenario);
  expect(request.dealChecklist?.revision).toBe(1);
  expect(request.dealChecklist?.items.map(item => item.excerpt)).toEqual(e3Deliverables);
  expect(request.dealChecklist?.items.find(item => item.kind === 'onScreenText')?.requiredText).toBe('SIP20');
  await d2Fixture(scenario, { card: 1, finish: true });
  await expect(screen.getByTestId('mira.pick.reason')).toBeVisible();
  await expect(e3Button(screen, 'Open deal for Peak Sip')).toBeAttached();
  await app.screenshot('e2e3-home-pick-and-deal');
  await tap(screen, screen.getByTestId('mira.pick.make'));
  await openPickedShotList(app, screen);
  const code = e3Text(screen, 'SIP20');
  await scrollToControl(screen, code);
  await expect(code).toBeVisible();
  await app.screenshot('e2e3-picked-deal-shot-list');
  const mapping = e3Text(screen, 'Brand requirements included in the plan');
  await scrollToControl(screen, mapping, 'down', undefined, { momentum: 'fast' });
  await expect(mapping).toBeVisible();
});

test('E3 a failed read keeps the pasted brief available for correction', { tags: ['@deals'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  const field = await pasteDeal(screen, device, 'Peak Sip sent the fee but did not include the terms.');
  await tap(screen, e3Button(screen, 'Read this brief'));
  await expect(e3Text(screen, "Mira couldn't read this brief. Your text is still here.")).toBeAttached();
  expect(await field.inputValue()).toBe('Peak Sip sent the fee but did not include the terms.');
  await device.setClipboard(e3Brief);
  await tap(screen, screen.getByTestId('mira.deals.paste'));
  expect(await field.inputValue()).toBe(e3Brief);
  await tap(screen, e3Button(screen, 'Read this brief'));
  const confirm = e3Button(screen, 'Looks right');
  await scrollToControl(screen, confirm);
  await expect(confirm).toBeVisible();
});

test('E3 Notes Send Copy hands text to Deals and waits for Read this brief', { tags: ['@deals', '@phone-only'] }, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_E3_NOTES !== '1', 'Enable after the signed extension is installed and Notes is ready.');
  const brief = 'Mira E3 Notes share sample. Fee ₹5,000. Due 8 December 2026.';
  await device.openApp('com.apple.mobilenotes');
  await e3Button(screen, 'New Note').tap();
  const field = screen.getByRole('textbox', { visible: true });
  await field.fill(brief);
  await device.dismissKeyboard();
  await e3Button(screen, 'Share').tap();
  const collaboration = e3Button(screen, 'Collaborate');
  if (await collaboration.isVisible()) {
    await collaboration.tap();
    await e3Button(screen, 'Send Copy').tap();
  }
  await app.screenshot('e3-notes-share-sheet');
  await e3Button(screen, 'Mira').tap();
  await e3Button(screen, 'Save brief to Mira').tap();
  await expect(e3Text(screen, 'Saved to Mira. Open Mira to read the brief in Deals.')).toBeVisible();
  await e3Button(screen, 'Done').tap();
  await device.openApp(bundleId, {
    relaunch: true, launchArguments: [...fixtureLaunch(), '-MCO_QA_SHARE_BRIEF', brief],
  });
  const draft = screen.getByRole('textbox', 'Brand brief', { exact: true });
  await expect(draft).toBeVisible();
  expect(await draft.inputValue()).toBe(brief);
  await expect(e3Button(screen, 'Read this brief')).toBeVisible();
  await expect(e3Button(screen, 'Looks right')).toHaveCount(0);
  await app.screenshot('e3-shared-brief-in-deals');
});

const e4Fixture = ['-MCO_QA_E4', '1', '-MCO_QA_DISABLE_DAILY_NOTE', '1'];
const e4Control = (screen: Screen, id: string) => screen.getByTestId(`mira.delivery.${id}`);
const editControl = (screen: Screen, id: string) => screen.getByTestId(`mira.edit.${id}`);
const joinedReel = { tags: ['@reel', '@shots', '@phone-only', 'joined-reel'] };
const joinedDealReel = { tags: [...joinedReel.tags, '@deals'] };

const ghost = (screen: Screen, id: string) => screen.getByTestId(`mira.ghost.${id}`);
const ghostPlayerButton = (screen: Screen, name: string) => screen.getByRole('button', name, { exact: true });
async function ghostPixels(app: App, label: string) {
  const screenshot = await app.screenshot(`${label}-${randomUUID().slice(0, 8)}`);
  const [capture, ...others] = globSync(join(miraConfig.output, 'artifacts', '*', '*', '*', '*', screenshot));
  expect(Boolean(capture) && others.length === 0).toBe(true);
  return PNG.sync.read(readFileSync(capture));
}

function ghostCenter(image: PNG) {
  const pixel = 4 * (Math.floor(image.height * 0.42) * image.width + Math.floor(image.width / 2));
  return [...image.data.subarray(pixel, pixel + 3)];
}

function matchesColor(actual: number[], expected: number[]) {
  return actual.length === 3 && actual.every((value, index) => Math.abs(value - expected[index]) < 20);
}

async function expectHomePicture(app: App, screen: Screen, color: number[], label: string) {
  const play = ghost(screen, 'home.play');
  await expect(play).toHaveCount(1);
  const box = await play.boundingBox();
  await expect.poll(async () => {
    const image = await ghostPixels(app, label);
    let matches = 0;
    for (let y = Math.ceil(box.y); y < box.y + box.height; y += 4) {
      for (let x = Math.ceil(box.x); x < box.x + box.width; x += 4) {
        const index = 4 * (y * image.width + x);
        if (matchesColor([...image.data.subarray(index, index + 3)], color)) matches++;
      }
    }
    return matches;
  }, { timeout: 20_000, interval: 750 }).toBeGreaterThan(50);
}

function drawingShape(image: PNG) {
  const middle: number[] = [];
  for (let y = Math.floor(image.height * 0.30); y < image.height * 0.60; y++) {
    for (let x = Math.floor(image.width * 0.2); x < image.width * 0.8; x++) {
      middle.push(image.data[4 * (y * image.width + x)]);
    }
  }
  const peak = middle.reduce((largest, value) => Math.max(largest, value), 0);
  expect(peak).toBeGreaterThan(20);
  const strokes = middle.map(value => value > peak / 2);
  expect(strokes.filter(Boolean).length).toBeGreaterThan(middle.length * 0.05);
  return { strokes, peak };
}

async function expectMovingClip(app: App, screen: Screen, shot: number) {
  const clip = ghost(screen, `player.clip.${shot}`);
  await expect(clip).toHaveCount(1);
  await expect(clip).toHaveAccessibleName(`Clip for shot ${shot}`);
  await expect.poll(async () => matchesColor(ghostCenter(await ghostPixels(app, 'ghost-real-clip')),
    [38, 85, 149]), { timeout: 3_000, interval: 250 }).toBe(true);
  await expect.poll(async () => matchesColor(ghostCenter(await ghostPixels(app, 'ghost-clip-playing')),
    [31, 176, 127]), { timeout: 5_000, interval: 250 }).toBe(true);
}

async function expectGhostStill(screen: Screen, kind: 'AI picture' | 'Drawn frame', number: number) {
  const frame = ghost(screen, `player.frame.${number}`);
  await expect(frame).toHaveCount(1);
  await expect(frame).toHaveAccessibleName(`${kind} for shot ${number}`);
}

async function openGhostDelivery(app: App, screen: Screen, device: Device, extra: string[] = []) {
  await launchMira(app, screen, device, false, [...e4Fixture, ...extra]);
  await openToday(screen);
  const resume = screen.getByTestId('mira.today.continue');
  await expect(resume).toHaveCount(1);
  await tap(screen, resume);
  await expect(ghost(screen, 'clips.play')).toHaveCount(1);
  await expect(ghost(screen, 'clips.play')).toBeVisible();
}

async function playGhost(screen: Screen, placement: 'home' | 'clips' | 'shots') {
  const play = ghost(screen, `${placement}.play`);
  await expect(play).toHaveCount(1);
  await expect(play).toBeVisible();
  await play.tap();
  await expect(ghost(screen, 'player.title')).toBeVisible();
}

async function closeGhost(screen: Screen) {
  const close = ghost(screen, 'player.close');
  await expect(close).toHaveCount(1);
  await close.tap();
  await expect(ghost(screen, 'player.title')).toHaveCount(0);
}

test('Ghost Reel plays a prepared Home pick in shot order without requesting pictures',
  { tags: ['@ghost', '@core'], video: 'on' }, async ({ app, screen, device }) => {
    const scenario = 'Demo E2 pick';
    await d2Fixture(scenario, { begin: true });
    await launchMira(app, screen, device);
    await openToday(screen);
    const input = homeRequest(screen);
    await fillText(input, scenario);
    await closeKeyboard(screen, input);
    await tap(screen, makeToday(screen));
    await expect.poll(async () => (await d2Fixture(scenario)).length).toBe(1);
    await d2Fixture(scenario, { card: 1, finish: true, previews: 'prepared' });

    const make = screen.getByTestId('mira.pick.make');
    await expect(make).toHaveCount(1);
    await expect(make).toHaveAccessibleName('Make this one');
    await expect.poll(async () => (await d2Fixture(scenario))[0].freshGets).toBeGreaterThan(0);
    await expect(ghost(screen, 'home.play')).toBeVisible();
    await expectHomePicture(app, screen, [247, 206, 122], 'ghost-inline-first');
    await expectHomePicture(app, screen, [206, 122, 247], 'ghost-inline-second');
    await app.screenshot('ghost-home');

    await playGhost(screen, 'home');
    await expect(ghost(screen, 'player.hook')).toHaveText('Here’s how I start the day.');
    await expectGhostStill(screen, 'AI picture', 1);
    expect(matchesColor(ghostCenter(await ghostPixels(app, 'ghost-home-player')), [247, 206, 122])).toBe(true);
    await expect(ghost(screen, 'player.words')).toHaveText('Add the fruit slowly.');
    await expectGhostStill(screen, 'AI picture', 2);
    expect(matchesColor(ghostCenter(await ghostPixels(app, 'ghost-second-picture')), [206, 122, 247])).toBe(true);
    await expect(ghostPlayerButton(screen, 'Pause')).toHaveCount(1);
    await ghostPlayerButton(screen, 'Pause').tap();
    await expect(ghostPlayerButton(screen, 'Play')).toHaveCount(1);
    await closeGhost(screen);
    const jobs = await d2Fixture(scenario);
    expect(jobs.map(job => [job.starts, job.optedIn])).toEqual([[1, 0]]);

    await expect(screen.getByTestId('mira.pick.another')).toHaveCount(0);
    await tap(screen, make);
    await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
    await openPickedShotList(app, screen);
    const shots = ghost(screen, 'shots.play');
    await scrollToControl(screen, shots);
    await expect(shots).toBeVisible();
    await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
    await expect(ghost(screen, 'shots.progress')).toHaveText('0 of 3 shots filmed');
    await app.screenshot('ghost-filming-strip');
  });

test('Ghost Reel plays one matched clip and keeps the other shots as ghosts',
  { tags: ['@ghost', '@core'], video: 'on' }, async ({ app, screen, device }) => {
    const oneClip = ['-MCO_QA_GHOST_ONE_CLIP', '1'];
    await openGhostDelivery(app, screen, device, oneClip);
    await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
    const progress = ghost(screen, 'clips.progress');
    await expect(progress).toHaveText('0 of 3 shots filmed');
    await tap(screen, e4Control(screen, 'fixtures'));
    await expect(progress).toHaveText('1 of 3 shots filmed', { timeout: 45_000 });
    await launchMira(app, screen, device, false, [...e4Fixture, ...oneClip]);
    await expect(progress).toHaveText('1 of 3 shots filmed');
    await expectDeliveryClip(screen, 2, 'E4FixtureShort');
    await expect(e4Control(screen, 'clip.1')).toHaveCount(0);
    await expect(e4Control(screen, 'clip.3')).toHaveCount(0);
    await scrollToControl(screen, ghost(screen, 'clips.play'), 'up');
    await app.screenshot('ghost-add-clips');

    await playGhost(screen, 'clips');
    await expect(screen.getByText('Shot 1 — not filmed yet', { exact: true })).toBeVisible();
    await app.screenshot('ghost-unfilmed-shot');
    await expectGhostStill(screen, 'Drawn frame', 1);
    await expectMovingClip(app, screen, 2);
    await expect(screen.getByText('Shot 3 — not filmed yet', { exact: true })).toBeVisible();
    await expectGhostStill(screen, 'Drawn frame', 3);
    await closeGhost(screen);
    await expect(progress).toHaveText('1 of 3 shots filmed');
  });

test('Ghost Reel rewinds a one-shot clip when she taps Play again',
  { tags: ['@ghost'], video: 'on' }, async ({ app, screen, device }) => {
    await openGhostDelivery(app, screen, device, ['-MCO_QA_GHOST_ONE_SHOT', '1', '-MCO_QA_GHOST_ONE_CLIP', '1']);
    const add = e4Control(screen, 'fixtures');
    await expect(add).toHaveCount(1);
    await tap(screen, add);
    const play = ghost(screen, 'clips.play');
    await scrollToControl(screen, play, 'up');
    await expect(ghost(screen, 'clips.progress')).toHaveText('1 of 1 shot filmed');
    await playGhost(screen, 'clips');
    await expectMovingClip(app, screen, 1);
    const replay = ghostPlayerButton(screen, 'Play again');
    await expect(replay).toHaveCount(1);
    await replay.tap();
    await expectMovingClip(app, screen, 1);
    await closeGhost(screen);
  });

test('Ghost Reel uses existing shot drawings when an older Reel has no pictures',
  { tags: ['@ghost'] }, async ({ app, screen, device }) => {
    await openGhostDelivery(app, screen, device);
    await playGhost(screen, 'clips');
    await expectGhostStill(screen, 'Drawn frame', 1);
    await expect(screen.getByText('Shot 1 — not filmed yet', { exact: true })).toHaveCount(1);
    drawingShape(await ghostPixels(app, 'ghost-drawn-fallback'));
    await closeGhost(screen);
    const add = e4Control(screen, 'add');
    await scrollToControl(screen, add);
    await expect(add).toBeEnabled();
  });

test('Ghost Reel uses still frames with fades and advances with Reduce Motion',
  { tags: ['@ghost'], video: 'on' }, async ({ app, screen, device }) => {
    await openGhostDelivery(app, screen, device, ['-MCO_QA_GHOST_REDUCE_MOTION', '1']);
    await playGhost(screen, 'clips');
    await expectGhostStill(screen, 'Drawn frame', 1);
    const hook = ghost(screen, 'player.hook');
    await expect(hook).toHaveCount(1);
    const first = drawingShape(await ghostPixels(app, 'ghost-reduce-motion-first'));
    await expect(hook).toHaveCount(0);
    const later = drawingShape(await ghostPixels(app, 'ghost-reduce-motion-later'));
    await expectGhostStill(screen, 'Drawn frame', 1);
    expect(later.strokes.length).toBe(first.strokes.length);
    const shifted = first.strokes.filter((stroke, index) => stroke !== later.strokes[index]).length;
    expect(shifted / first.strokes.length).toBeLessThan(0.001);
    await expect(screen.getByText('Shot 2 — not filmed yet', { exact: true })).toBeVisible();
    await expectGhostStill(screen, 'Drawn frame', 2);
    await app.screenshot('ghost-reduce-motion-next');
    await expectGhostStill(screen, 'Drawn frame', 3);
    let bright = 0;
    await expect.poll(async () => {
      bright = drawingShape(await ghostPixels(app, 'ghost-reduce-motion-last-shot')).peak;
      return bright;
    }).toBeGreaterThan(later.peak * 0.85);
    await expect(ghostPlayerButton(screen, 'Play again')).toHaveCount(1);
    const end = drawingShape(await ghostPixels(app, 'ghost-reduce-motion-end'));
    expect(end.peak).toBeLessThan(bright * 0.6);
  });

async function openSampleDelivery(app: App, screen: Screen, device: Device, extra: string[] = []) {
  await launchMira(app, screen, device, false, [...e4Fixture, ...extra]);
  await openToday(screen);
  const resume = screen.getByTestId('mira.today.continue');
  await expect(resume).toHaveCount(1);
  await tap(screen, resume);
  await expect(e4Control(screen, 'add')).toHaveCount(1);
  await expect(e4Control(screen, 'add')).toBeVisible();
  await expect(e4Control(screen, 'savePhotos')).toHaveCount(0);
  await tap(screen, e4Control(screen, 'fixtures'));
  await expect(e4Control(screen, 'clip.1')).toBeVisible({ timeout: 45_000 });
}

async function startSampleEdit(screen: Screen) {
  const join = e4Control(screen, 'join');
  await scrollToControl(screen, join);
  await expect(join).toHaveCount(1);
  await expect(join).toHaveAccessibleName('Make my Reel');
  await expect(join).toBeEnabled({ timeout: 45_000 });
  await join.tap();
  const player = editControl(screen, 'player');
  await expect(player).toHaveCount(1, { timeout: 120_000 });
  await expect(player).toBeVisible();
}

async function useSampleEdit(screen: Screen) {
  const use = editControl(screen, 'use');
  await expect(use).toHaveCount(1);
  await expect(use).toHaveAccessibleName('Use this one');
  await expect(use).toBeEnabled();
  await use.tap();
  await expect(editControl(screen, 'player')).toHaveCount(0);
  await expect(e4Control(screen, 'savePhotos')).toHaveCount(1);
  await expect(e4Control(screen, 'add')).toHaveCount(0);
}

async function joinSampleDelivery(app: App, screen: Screen, screenshot: string) {
  await startSampleEdit(screen);
  await useSampleEdit(screen);
  const watch = e3Button(screen, 'Watch your Reel');
  await expect(watch).toHaveCount(1);
  await tap(screen, watch);
  const player = e4Control(screen, 'player');
  await expect(player).toBeVisible();
  await app.screenshot(screenshot);
  const preview = screen.getByRole('window', 'Your Reel is ready', { exact: true });
  const heading = preview.getByText('Your Reel is ready', { exact: true });
  await expect(heading).toHaveCount(1);
  const box = await heading.boundingBox();
  if (!box) throw new Error('The preview heading has no bounds.');
  const x = box.x + box.width / 2;
  await screen.swipe({
    from: { x, y: box.y + box.height / 2 },
    to: { x, y: Math.max(1, box.y - box.height) },
  });
  await expect(player).toBeVisible();
  const close = preview.getByRole('button', 'Close', { exact: true, visible: true });
  await expect(close).toHaveCount(1);
  await close.tap();
  await expect.poll(() => player.count(), { timeout: 30_000, interval: 1_000 }).toBe(0);
  await expect(e4Control(screen, 'savePhotos')).toHaveCount(1);
  await expect(e4Control(screen, 'add')).toHaveCount(0);
}

async function editDuration(player: Locator) {
  const value = await player.inputValue();
  expect(value).toMatch(/^\d+(?:\.\d+)? sec$/);
  return Number.parseFloat(value);
}

function editFixtureMedia() {
  const udid = process.env.MIRA_E2E_DEVICE;
  const driver = process.env.MIRA_E2E_DRIVER_SESSION;
  if (!udid || !driver || driver !== fixtureSessionArguments[1] || !sampleSession.startsWith(driver + '-')) {
    throw new Error('The edit check needs its own simulator fixture session.');
  }
  const container = execFileSync('xcrun', ['simctl', 'get_app_container', udid, bundleId, 'data'],
    { encoding: 'utf8', timeout: 15_000 }).trim();
  return join(container, 'Library', 'Application Support', `Mira-Fixtures-${sampleSession}`, 'Media');
}

function selectedEditFile(media: string) {
  type Draft = { position: number; reviews: { current: { export: { id: string } } }[] };
  type Plan = { editDraft?: Draft };
  const notebook = JSON.parse(readFileSync(join(media, '..', 'mira-v2.json'), 'utf8'));
  const plans: (Plan | string)[] = Object.values(notebook.projects[0].delivery.plans);
  const drafts = plans.flatMap(plan => typeof plan === 'object' && plan.editDraft ? [plan.editDraft] : []);
  expect(drafts).toHaveLength(1);
  return `${drafts[0].reviews[drafts[0].position].current.export.id}.mp4`;
}

function readEditMovie(file: string) {
  const duration = Number(execFileSync('ffprobe', ['-v', 'error', '-show_entries', 'format=duration',
    '-of', 'csv=p=0', file], { encoding: 'utf8', timeout: 10_000 }));
  const opening = [...execFileSync('ffmpeg', ['-nostdin', '-loglevel', 'error', '-ss', '0.5', '-i', file,
    '-vf', 'crop=4:4:(iw-4)/2:(ih-4)/2,scale=1:1', '-frames:v', '1', '-f', 'rawvideo', '-pix_fmt', 'rgb24', '-'],
    { timeout: 10_000 })];
  const cover = readFileSync(file.replace(/\.mp4$/, '.jpg'));
  expect([...cover.subarray(0, 2)]).toEqual([255, 216]);
  return { file, duration, opening, digest: createHash('sha256').update(readFileSync(file)).digest('hex') };
}

test('The recommended edit plays first, can be changed and undone, then opens sharing',
  { tags: ['@edit', '@core'], video: 'on' }, async ({ app, screen, device }) => {
    await openSampleDelivery(app, screen, device, ['-MCO_QA_EDIT', '1']);
    await startSampleEdit(screen);

    const player = editControl(screen, 'player');
    const position = editControl(screen, 'position');
    const reason = editControl(screen, 'reason');
    const share = e4Control(screen, 'instagram');
    await expect(position).toHaveCount(1);
    await expect(position).toBeVisible();
    await expect(position).toHaveText('Version 1 of 3');
    await expect(reason).toHaveCount(1);
    await expect(reason).toBeVisible();
    await expect(reason).toHaveText('This version starts with a different shot and gets moving sooner.');
    await expect(share).toHaveCount(0);
    const media = editFixtureMedia();
    const staged = () => globSync(join(media, 'EditReviews', '**', '*.mp4'));
    expect(staged()).toHaveLength(3);
    const movies = staged().map(readEditMovie);
    const expectedShots = [[45, 130, 97], [50, 96, 158], [159, 82, 59]];
    const ordered = expectedShots.map(color => {
      const matches = movies.filter(movie => matchesColor(movie.opening, color));
      expect(matches).toHaveLength(1);
      return matches[0];
    });
    const original = await editDuration(player);
    expect(selectedEditFile(media)).toBe(basename(ordered[0].file));
    expect(Math.abs(original - ordered[0].duration)).toBeLessThan(0.1);
    await expect.poll(async () => matchesColor(ghostCenter(await ghostPixels(app, 'edit-playing')), expectedShots[0]))
      .toBe(true);
    await app.screenshot('edit-best-first');
    await expect.poll(async () => matchesColor(ghostCenter(await ghostPixels(app, 'edit-next-shot')), expectedShots[1]))
      .toBe(true);

    const durations = new Set([original]);
    for (const number of [2, 3]) {
      await swipeMobileControl(player, 'right');
      await expect(position).toHaveText(`Version ${number} of 3`);
      await expect.poll(async () => !durations.has(await editDuration(player))).toBe(true);
      const duration = await editDuration(player);
      durations.add(duration);
      expect(Math.abs(duration - ordered[number - 1].duration)).toBeLessThan(0.1);
      await app.screenshot(`edit-version-${number}`);
    }
    expect(durations.size).toBe(3);
    for (const number of [2, 1]) {
      await swipeMobileControl(player, 'left');
      await expect(position).toHaveText(`Version ${number} of 3`);
    }
    await expect.poll(() => editDuration(player)).toBe(original);

    const request = editControl(screen, 'request');
    const send = editControl(screen, 'send');
    const undo = editControl(screen, 'undo');
    await expect(screen.getByTestId('mira.ask.done')).toHaveCount(0);
    const mic = screen.getByRole('button', 'Speak instead of typing', { exact: true, visible: true });
    await expect(mic).toHaveCount(1);
    await denySpeechPermission(screen, mic);
    await expect(request).toHaveCount(1);
    await fillText(request, 'Faster.');
    await expect(send).toHaveCount(1);
    await expect(send).toBeEnabled();
    await send.tap();
    await expect.poll(() => editDuration(player), { timeout: 120_000, interval: 500 }).toBeLessThan(original);
    await expect(undo).toHaveCount(1);
    await expect(undo).toHaveAccessibleName('Undo');
    await expect(undo).toBeEnabled();
    const added = staged().filter(file => !movies.some(movie => movie.file === file));
    expect(added).toHaveLength(1);
    const faster = readEditMovie(added[0]);
    expect(faster.duration).toBeLessThan(ordered[0].duration);
    expect(faster.digest).not.toBe(ordered[0].digest);
    expect(matchesColor(faster.opening, expectedShots[0])).toBe(true);
    await app.screenshot('edit-faster');
    await launchMira(app, screen, device, false, [...e4Fixture, '-MCO_QA_EDIT', '1']);
    await expect(undo).toHaveCount(1);
    await expect(position).toHaveText('Version 1 of 3');
    expect(Math.abs(await editDuration(player) - faster.duration)).toBeLessThan(0.1);
    expect(selectedEditFile(media)).toBe(basename(added[0]));
    expect(readEditMovie(added[0]).digest).toBe(faster.digest);
    await undo.tap();
    await expect.poll(() => editDuration(player)).toBe(original);
    await expect(position).toHaveText('Version 1 of 3');
    await expect(undo).toHaveCount(0);
    await expect.poll(() => selectedEditFile(media)).toBe(basename(ordered[0].file));
    expect(readEditMovie(ordered[0].file).digest).toBe(ordered[0].digest);
    await app.screenshot('edit-undone');

    await swipeMobileControl(player, 'right');
    await expect(position).toHaveText('Version 2 of 3');
    await useSampleEdit(screen);
    await launchMira(app, screen, device, false, [...e4Fixture, '-MCO_QA_EDIT', '1']);
    const saved = readEditMovie(join(media, basename(ordered[1].file)));
    expect(saved.digest).toBe(ordered[1].digest);
    await scrollToControl(screen, share);
    await expect(share).toHaveCount(1);
    await expect(share).toHaveAccessibleName('Share to Instagram');
    await expect(share).toBeVisible();
    await expect(share).toBeEnabled();
    await expect(e4Control(screen, 'posted')).toHaveCount(0);
    await app.screenshot('edit-share');
  });

async function checkSampleDelivery(screen: Screen) {
  await tap(screen, e4Control(screen, 'brief'));
  const check = screen.getByTestId(/^mira\.delivery\.check\.onScreenText\./);
  await expect(check).toHaveText('Can fix', { timeout: 45_000 });
  return check;
}

async function sampleTrackerPending(screen: Screen, device: Device, field: 'Posted' | 'Brand told') {
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true });
  if (!await tabs.isVisible()) await backOut(screen);
  const deals = tabs.getByRole('tab', 'Deals', { exact: true });
  const tab = await deals.count() ? deals : tabs.getByRole('button', 'Deals', { exact: true });
  await expect(tab).toHaveCount(1);
  await tab.tap();
  const deal = e3Button(screen, 'Open deal for Peak Sip');
  await expect(deal).toHaveCount(1);
  await tap(screen, deal);
  const row = screen.getByLabel(field, { exact: true });
  await scrollToControl(screen, row);
  await expect(row).toHaveCount(1);
  await expect(row).toBeVisible();
  await expect(device.locator(`label="${field}" value=Pending`)).toHaveCount(1);
}

async function cancelSampleVideoShare(app: App, screen: Screen, screenshot: string) {
  const share = e4Control(screen, 'instagram');
  await expect(share).toHaveCount(1);
  await tap(screen, share);
  const sheet = screen.getByTestId('ShareSheet.RemoteContainerView');
  await expect(sheet).toHaveCount(1);
  await expect(sheet).toBeVisible({ timeout: 30_000 });
  const caption = sheet.getByTestId('LP.CaptionBar.BottomCaption');
  await expect(caption).toHaveCount(1);
  await expect(caption).toContainText('Video');
  const close = sheet.getByTestId('header.closeButton');
  await expect(close).toHaveCount(1);
  await expect(close).toBeVisible();
  await app.screenshot(screenshot);
  await close.tap();
  await expect.poll(() => sheet.count(), { timeout: 30_000, interval: 1_000 }).toBe(0);
  const delivery = screen.getByRole('navigation', 'Your Reel', { exact: true });
  await expect(delivery).toHaveCount(1);
  await expect(delivery).toBeVisible();
  await expect(e4Control(screen, 'posted')).toHaveCount(1);
}

async function expectDeliveryClip(screen: Screen, slot: number, name: string) {
  const clip = e4Control(screen, `clip.${slot}`);
  await scrollToControl(screen, clip);
  await expect(clip).toHaveText(name);
}

async function matchAndSwapSampleClips(app: App, screen: Screen, device: Device) {
  await openSampleDelivery(app, screen, device);
  await expectDeliveryClip(screen, 1, 'E4FixtureShort');
  await expectDeliveryClip(screen, 2, 'E4FixtureMedium');
  await expectDeliveryClip(screen, 3, 'E4FixtureLong');
  const swap = e4Control(screen, 'swap.2');
  await scrollToControl(screen, swap, 'up');
  await app.screenshot('e4-clip-matching');
  await swap.tap();
  await tapMenuItem(screen, 'E4FixtureLong · swap');
  await expectDeliveryClip(screen, 2, 'E4FixtureLong');
  await expectDeliveryClip(screen, 3, 'E4FixtureMedium');
  await app.screenshot('e4-swapped-clips');
  await launchMira(app, screen, device, false, e4Fixture);
  await expectDeliveryClip(screen, 2, 'E4FixtureLong');
  await expectDeliveryClip(screen, 3, 'E4FixtureMedium');
}

test('E4 sample clips match by length and keep swaps after relaunch', { tags: ['@reel', '@shots'] }, async ({ app, screen, device }) => {
  await matchAndSwapSampleClips(app, screen, device);
  await app.screenshot('e4-persisted-clip-order');
});

const clipsCase = { tags: ['@clips', '@clips-fixture'], platforms: ['ios'] };
const clipResult = (screen: Screen) => screen.getByText('I found 4 of 5 shots.', { exact: true });
const clipButton = (screen: Screen, name: string | RegExp) =>
  screen.getByRole('button', name, { exact: true, visible: true });
const photosPrompt = (screen: Screen) => screen.getByTestId(/^kTCCServicePhotos(?:-staged)?-alert$/, { visible: true });
const speechPrompt = (screen: Screen) => screen.getByTestId('kTCCServiceSpeechRecognition-alert', { visible: true });

async function openClipFinder(app: App, screen: Screen, device: Device, denySpeechFirst = false) {
  const date = process.env.MIRA_E2E_CLIPS_DATE;
  const udid = process.env.MIRA_E2E_DEVICE;
  const pool = ['55806CE9-F67E-4C13-9A5E-CC33F6661EFE', '9B8EA2C0-C0EC-413F-BA28-81E584D6E09C'];
  if (!date || !udid || !pool.includes(udid) || process.env.MIRA_E2E_DRIVER_SESSION !== fixtureSessionArguments[1]) {
    throw new Error('Run scripts/mira-sim-pair.sh with --tag @clips to set up the simulator Photos clips.');
  }
  execFileSync('xcrun', ['simctl', 'privacy', udid, 'reset', 'all', bundleId], { timeout: 15_000 });
  await launchMira(app, screen, device, false,
    ['-MCO_QA_CLIPS', date, '-AppleTimeZone', 'UTC', '-MCO_QA_DISABLE_DAILY_NOTE', '1']);
  await openToday(screen);
  if (denySpeechFirst) {
    const mic = clipButton(screen, 'Speak instead of typing');
    await expect(mic).toHaveCount(1);
    await mic.tap();
    await expect(speechPrompt(screen)).toBeVisible();
    await app.screenshot('clips-speech-permission');
    await respondToSpeech(screen, 'deny');
    await expect(clipButton(screen, 'Open Settings')).toHaveCount(1);
  }
  const resume = screen.getByTestId('mira.today.continue');
  await expect(resume).toHaveCount(1);
  await tap(screen, resume);
  const find = screen.getByTestId('mira.clips.find');
  await expect(find).toHaveCount(1);
  await expect(find).toHaveAccessibleName('Find my clips');
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  await expect(photosPrompt(screen)).toHaveCount(0);
  await expect(speechPrompt(screen)).toHaveCount(0);
  await app.screenshot('clips-find');
  await tap(screen, find);
  await expect(photosPrompt(screen)).toBeVisible();
}

async function respondToPhotos(screen: Screen, decision: 'allow' | 'deny') {
  const prompt = photosPrompt(screen);
  const action = prompt.getByTestId(`kTCCServicePhotos-${decision}-button`);
  await expect(action).toHaveCount(1);
  await action.tap();
  await expect(prompt).not.toBeVisible();
}

async function respondToSpeech(screen: Screen, decision: 'allow' | 'deny') {
  const prompt = speechPrompt(screen);
  if (decision === 'allow') {
    await expect.poll(async () => await prompt.isVisible() || await clipResult(screen).isVisible()).toBe(true);
    if (!await prompt.isVisible()) return;
  } else {
    await expect(prompt).toBeVisible();
  }
  const action = prompt.getByTestId(`kTCCServiceSpeechRecognition-${decision}-button`);
  await expect(action).toHaveCount(1);
  await action.tap();
  await expect(prompt).not.toBeVisible();
}

async function expectFourFound(screen: Screen) {
  const result = clipResult(screen);
  await expect(result).toBeVisible({ timeout: 90_000 });
  await expect(result).toHaveCount(1);
  const missing = screen.getByText('Shot 3 is missing.', { exact: true });
  await scrollToControl(screen, missing);
  await expect(missing).toHaveCount(1);
  await expect(missing).toBeVisible();
  await expect(clipButton(screen, 'Film it now')).toHaveCount(1);
  await expect(clipButton(screen, 'Pick it myself')).toHaveCount(1);
}

async function openClipDetail(screen: Screen, shot: number, filename: string) {
  const slot = screen.getByTestId(`mira.clips.slot.${shot}`);
  await scrollToControl(screen, slot, 'up');
  await expect(slot).toHaveCount(1);
  await slot.tap();
  const source = screen.getByTestId('mira.clips.source');
  await expect(source).toHaveCount(1);
  await expect(source).toHaveText(filename);
}

test('Clip finder matches four of five Photos shots, saves a replacement across restart and starts the join', { ...clipsCase, tags: [...clipsCase.tags, '@core'], video: 'on' }, async ({ app, screen, device }) => {
  await openClipFinder(app, screen, device);
  await app.screenshot('clips-photos-permission');
  await respondToPhotos(screen, 'allow');
  await respondToSpeech(screen, 'allow');
  await expectFourFound(screen);
  await app.screenshot('clips-four-of-five');
  await openClipDetail(screen, 1, 'shot-1.mov');
  const change = clipButton(screen, 'Use a different clip');
  await expect(change).toHaveCount(1);
  await app.screenshot('clips-match-detail');
  await change.tap();
  const title = screen.getByText('Choose a video', { exact: true });
  await expect(title).toBeVisible();
  await expect(screen.getByTestId(/^mira\.clips\.candidate\./)).toHaveCount(3);
  await app.screenshot('clips-other-videos');
  const replacement = clipButton(screen, /^shot-2\.mov\b[\s\S]*Move from Shot 2$/);
  await expect(replacement).toHaveCount(1);
  await replacement.tap();
  await expect(title).not.toBeVisible();
  const moved = screen.getByText('I found 3 of 5 shots.', { exact: true });
  await scrollToControl(screen, moved, 'up');
  await expect(moved).toHaveCount(1);
  await expect(moved).toBeVisible();
  await launchMira(app, screen, device, false, ['-AppleTimeZone', 'UTC', '-MCO_QA_DISABLE_DAILY_NOTE', '1']);
  await expect(moved).toHaveCount(1);
  await expect(moved).toBeVisible();
  const empty = screen.getByTestId('mira.clips.missing.2');
  await scrollToControl(screen, empty);
  await expect(empty).toHaveCount(1);
  await expect(empty).toHaveText('Shot 2 is missing.');
  await openClipDetail(screen, 1, 'shot-2.mov');
  await app.screenshot('clips-saved-replacement');
  await expect(change).toHaveCount(1);
  await change.tap();
  const original = clipButton(screen, /^shot-1\.mov\b/);
  await expect(original).toHaveCount(1, { timeout: 90_000 });
  await original.tap();
  await expect(title).not.toBeVisible();
  const more = clipButton(screen, 'Find more clips');
  await scrollToControl(screen, more, 'up');
  await expect(more).toHaveCount(1);
  await more.tap();
  await expectFourFound(screen);
  const make = screen.getByRole('button', 'Make my Reel', { exact: true });
  await scrollToControl(screen, make, 'up');
  await expect(make).toHaveCount(1);
  await tap(screen, make);
  const joining = screen.getByText('Joining your Reel…', { exact: true, visible: true });
  const player = editControl(screen, 'player');
  await expect.poll(async () => await joining.count() === 1 || await player.count() === 1).toBe(true);
});

test('Clip finder opens the system picker after Photos access is denied', clipsCase, async ({ app, screen, device }) => {
  await openClipFinder(app, screen, device);
  await respondToPhotos(screen, 'deny');
  const explanation = screen.getByText('Mira can’t look through Photos. You can still pick your videos.', { exact: true });
  await expect(explanation).toHaveCount(1);
  await expect(explanation).toBeVisible();
  await expect(speechPrompt(screen)).toHaveCount(0);
  await app.screenshot('clips-photos-denied');
  const pick = clipButton(screen, 'Pick videos');
  await expect(pick).toHaveCount(1);
  await tap(screen, pick);
  const cancel = clipButton(screen, 'Cancel');
  await expect(cancel).toBeVisible();
  await expect(cancel).toHaveCount(1);
  const videos = screen.getByLabel(/^Video, /i, { visible: true });
  await expect.poll(() => videos.count(), { timeout: 45_000 }).toBeGreaterThan(0);
  await app.screenshot('clips-manual-picker');
  await cancel.tap();
  await expect(explanation).toBeVisible();
});

test('Clip finder still matches Photos videos after Speech access is denied', clipsCase, async ({ app, screen, device }) => {
  await openClipFinder(app, screen, device, true);
  await respondToPhotos(screen, 'allow');
  await expectFourFound(screen);
  await expect(speechPrompt(screen)).toHaveCount(0);
  await app.screenshot('clips-speech-denied-matches');
  const firstConfirmation = screen.getByTestId('mira.clips.confirm.1');
  await scrollToControl(screen, firstConfirmation, 'up');
  await expect(firstConfirmation).toHaveCount(1);
  await expect(firstConfirmation).toHaveAccessibleName('Yes, use this clip for Shot 1');
  await firstConfirmation.tap();
  await expect(firstConfirmation).toHaveCount(0);
  const film = screen.getByTestId('mira.clips.film.3');
  await scrollToControl(screen, film);
  await expect(film).toHaveCount(1);
  await film.tap();
  const shot = screen.getByText('Shot 3 of 5', { exact: true, visible: true });
  await expect(shot).toHaveCount(1);
  await expect(shot).toBeVisible();
});

test('E4 sample clips match by length, can swap, persist, and join in the new order', joinedReel, async ({ app, screen, device }) => {
  await matchAndSwapSampleClips(app, screen, device);
  await joinSampleDelivery(app, screen, 'e4-joined-reel');
});

test('E4 brief check only marks the missing discount code met after an approved render', joinedDealReel, async ({ app, screen, device }) => {
  await openSampleDelivery(app, screen, device);
  await joinSampleDelivery(app, screen, 'e4-reel-before-fix');
  const code = await checkSampleDelivery(screen);
  await expect(screen.getByTestId(/^mira\.delivery\.check\.caption\./)).toHaveText('Met');
  await expect(screen.getByTestId(/^mira\.delivery\.check\.shot\./)).toHaveText('Missing');
  await expect(e4Control(screen, 'adjustment')).toHaveCount(0);
  const apply = e3Button(screen, 'Apply fix for Show the discount code');
  await scrollToControl(screen, apply);
  await app.screenshot('e4-brief-can-fix');
  await tap(screen, apply);
  await expect(code).toHaveText('Met', { timeout: 120_000 });
  await expect(e4Control(screen, 'adjustment')).toHaveText('I added SIP20.');
  await app.screenshot('e4-brief-fixed');
  await tap(screen, e3Button(screen, 'Watch your Reel'));
  await expect(e4Control(screen, 'player')).toBeVisible();
  await app.screenshot('e4-reel-with-discount');
});

test('E4 Instagram share sheet can close with the tracker still pending', joinedDealReel, async ({ app, screen, device }) => {
  await openSampleDelivery(app, screen, device);
  await joinSampleDelivery(app, screen, 'e4-instagram-reel');
  await checkSampleDelivery(screen);
  await cancelSampleVideoShare(app, screen, 'e4-instagram-share-sheet');
  await sampleTrackerPending(screen, device, 'Posted');
  await app.screenshot('e4-instagram-posted-pending');
});

test('E4 WhatsApp keeps Send above the keyboard and leaves the brand tracker pending', joinedDealReel, async ({ app, screen, device }) => {
  await openSampleDelivery(app, screen, device);
  await joinSampleDelivery(app, screen, 'e4-whatsapp-reel');
  await checkSampleDelivery(screen);
  await cancelSampleVideoShare(app, screen, 'e4-whatsapp-share-sheet');
  await tap(screen, e4Control(screen, 'posted'));
  const confirmed = e3Text(screen, 'Mira recorded that you posted the Reel.');
  await scrollToControl(screen, confirmed, 'either');
  await expect(confirmed).toBeVisible();
  const write = e4Control(screen, 'note');
  await expect(write).toHaveCount(1);
  await tap(screen, write);
  const message = e4Control(screen, 'whatsapp.note');
  await expect(message).toHaveCount(1);
  await expect(message).toContainText('Hi Peak Sip');
  const phone = e4Control(screen, 'whatsapp.phone');
  await expect(phone).toHaveCount(1);
  await tap(screen, phone);
  const keyboard = await mobileKeyboard(screen);
  await expect(keyboard).toHaveCount(1);
  await expect(keyboard).toBeVisible();
  const sampleNumber = '12025550143';
  await phone.fill(sampleNumber);
  await expectFieldValue(phone, sampleNumber);
  await expect(keyboard).toBeVisible();
  const send = device.locator('id=mira.delivery.whatsapp role=button hittable enabled');
  await expect(send).toHaveCount(1);
  await expect(send).toBeVisible();
  await expect(send).toBeEnabled();
  await app.screenshot('e4-whatsapp-send-above-keyboard');
  await closeKeyboard(screen, phone);
  await expectFieldValue(phone, sampleNumber);
  await expect(e4Control(screen, 'sent')).not.toBeAttached();
  await sampleTrackerPending(screen, device, 'Brand told');
  await app.screenshot('e4-whatsapp-brand-told-pending');
});

const e5Note = (screen: Screen) => screen.getByTestId('mira.home.dailyNote.text');
const e5Action = (screen: Screen) => screen.getByTestId('mira.home.dailyNote.action');
const e5PostAction = (screen: Screen, index: number) => screen.getByTestId(`mira.home.whatWorked.action.${index}`);

async function e5Fixture(update: Record<string, string | boolean | number> = {}) {
  const address = process.env.MIRA_D2_FIXTURE_CONTROL;
  test.skip(!address || !process.env.MIRA_E2E_D2_ENDPOINT, 'Set both D2 fixture endpoints for E5.');
  const response = await fetch(`${address}/control`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ scenario: 'E5', ...update }),
  });
  expect(response.ok).toBe(true);
  return await response.json() as {
    calls: number; starts: string[]; statuses: string[];
    job: { id: string; input: { snapshots: unknown[]; openReels: { title: string }[]; openDeals: { title: string }[] } };
    picks: { bestPostPatterns?: string[] }[];
  };
}

async function openE5(app: App, screen: Screen, device: Device, permission = 'allow') {
  await launchMira(app, screen, device, false, ['-MCO_QA_E5_NOTE', '1', '-MCO_QA_INSTAGRAM_RESULTS', permission]);
  await openToday(screen);
}

test('E5 How you are doing shows observed counts, weekly changes and missing comparisons', { tags: ['@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none' });
  await openE5(app, screen, device);
  await expect(e5Note(screen)).toHaveText('You have 1,212 followers.');
  await scrollToControl(screen, e3Text(screen, "How you're doing"));
  for (const value of ['Followers, 1,212', '+12 this week', 'Reach, 690', '−10 this week', 'Saves, 15', 'Not enough data yet']) {
    const metric = e3Text(screen, value);
    await scrollToControl(screen, metric);
    await expect(metric).toHaveCount(1);
  }
  await app.screenshot('e5-how-youre-doing');
  const { job } = await e5Fixture();
  expect(job.input.snapshots).toMatchObject([{ followers: 1200 }, { followers: 1212, saves7d: 15 }]);
});

test('E5 missing data and legacy reports keep actual counts without inventing a baseline', { tags: ['@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none', insights: 'missing' });
  await openE5(app, screen, device);
  await expect(e3Text(screen, 'Not enough data yet')).toBeAttached();
  await expect(e3Text(screen, 'What worked')).not.toBeAttached();
  await expect(e5Note(screen)).toHaveText('Here is what matters today.');
  expect((await e5Fixture()).job.input.snapshots).toEqual([]);
  await e5Fixture({ begin: true, action: 'none', insights: 'legacy' });
  await openE5(app, screen, device);
  await expect(e3Text(screen, '+12 this week')).toBeAttached();
  await expect(e3Text(screen, 'What worked')).not.toBeAttached();
  await expect(e5Note(screen)).toBeAttached();
  expect((await e5Fixture()).job.input.snapshots).toEqual([{ followers: 1212 }]);
});

test('E5 Mira noticed offers one Make idea action and starts a Home pick', { tags: ['@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'makeIdea' });
  await openE5(app, screen, device);
  await expect(e5Action(screen)).toHaveCount(1);
  await expect(e5Action(screen)).toHaveAccessibleName('Make an idea');
  await app.screenshot('e5-mira-noticed-make-idea');
  await tap(screen, e5Action(screen));
  await expect(screen.getByTestId('mira.pick.make')).toBeAttached();
  expect((await e5Fixture()).picks).toEqual([expect.objectContaining({ operation: 'pickIdea' })]);
  await app.screenshot('e5-mira-noticed-pick');
});

test('E5 Mira noticed continues the exact unfinished Reel without Instagram permission', { tags: ['@home', '@insights', '@d2', '@reel', '@words'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await openToday(screen);
  await e5Fixture({ begin: true, action: 'continueReel' });
  await openE5(app, screen, device, 'not-now');
  await expect(e5Note(screen)).toHaveText('Here is what matters today.');
  const { job } = await e5Fixture();
  expect(job.input.snapshots).toEqual([]);
  expect(job.input.openReels.map(reel => reel.title)).toEqual(['A quick movement break']);
  await expect(e5Action(screen)).toHaveCount(1);
  await expect(e5Action(screen)).toHaveAccessibleName('Continue this Reel');
  await tap(screen, e5Action(screen));
  await expect(screen.getByTestId('mira.words.approve')).toBeAttached();
  await app.screenshot('e5-mira-noticed-continue-reel');
});

test('E5 Mira noticed opens the exact deal and drops its action when paid', { tags: ['@home', '@insights', '@d2', '@deals'] }, async ({ app, screen, device }) => {
  await launchMira(app, screen, device);
  await confirmSampleDeal(screen, device);
  await e3Button(screen, 'Close').tap();
  await openToday(screen);
  await e5Fixture({ begin: true, action: 'openDeal' });
  await openE5(app, screen, device, 'not-now');
  await expect(e5Action(screen)).toHaveCount(1);
  await expect(e5Action(screen)).toHaveAccessibleName('Open this deal');
  expect((await e5Fixture()).job.input.openDeals.map(deal => deal.title)).toEqual(['Peak Sip']);
  await tap(screen, e5Action(screen));
  await expect(e3Text(screen, 'Peak Sip')).toBeVisible();
  await app.screenshot('e5-mira-noticed-open-deal');
  for (const title of ['Mark as posted', 'Mark brand told', 'Mark as confirmed', 'Mark as paid']) {
    await tap(screen, e3Button(screen, title));
  }
  await e3Button(screen, 'Close').tap();
  await openToday(screen);
  await expect(e5Note(screen)).toBeAttached();
  await expect(e5Action(screen)).toHaveCount(0);
  expect((await e5Fixture()).calls).toBe(1);
});

test('E5 action none has no button and same-day Home reentry sends no request', { tags: ['@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none' });
  await openE5(app, screen, device);
  await expect(e5Note(screen)).toHaveText('You have 1,212 followers.');
  await expect(e5Action(screen)).toHaveCount(0);
  const initial = await e5Fixture();
  expect(initial.calls).toBe(1);
  expect(initial.starts).toEqual([initial.job.id]);
  await openTab(screen, 'Deals');
  await openToday(screen);
  await expect(e5Note(screen)).toHaveText('You have 1,212 followers.');
  expect(await e5Fixture()).toEqual(initial);
  await openE5(app, screen, device);
  await expect(e5Note(screen)).toHaveText('You have 1,212 followers.');
  const reopened = await e5Fixture();
  expect(reopened.calls).toBe(1);
  expect(reopened.starts).toHaveLength(2);
  expect(reopened.starts[1]).not.toBe(initial.job.id);
  expect(reopened.statuses).toEqual([initial.job.id, initial.job.id]);
  await app.screenshot('e5-mira-noticed-reused');
});

test('E5 accepts the cached revision and hides the Instagram note after permission changes', { tags: ['@home', '@insights', '@d2', '@consent'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'makeIdea', seedRevision: 4 });
  await openE5(app, screen, device);
  await expect(e5Note(screen)).toHaveText('You have 1,212 followers.');
  await openE5(app, screen, device, 'not-now');
  await expect.poll(async () => (await e5Fixture()).statuses.length).toBe(2);
  await expect(e5Note(screen)).not.toBeAttached();
  await expect(e5Action(screen)).toHaveCount(0);
  const cached = await e5Fixture();
  expect(cached.calls).toBe(1);
  expect(cached.starts).not.toContain(cached.job.id);
  expect(cached.statuses).toEqual([cached.job.id, cached.job.id]);
});

test('E5 a failed note leaves Home available and sends no second start on reentry', { tags: ['@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none', fail: true });
  await openE5(app, screen, device);
  const unavailable = screen.getByTestId('mira.home.dailyNote.unavailable');
  await expect(unavailable).toBeAttached();
  await openTab(screen, 'My Brand');
  await openToday(screen);
  await expect(unavailable).toBeAttached();
  await expect(makeToday(screen)).toHaveCount(1);
  await expect(makeToday(screen)).toBeEnabled();
  expect((await e5Fixture()).starts).toHaveLength(1);
});

test('E5 What worked sends the chosen post pattern and keeps it for another Home pick', { tags: ['@ghost', '@home', '@insights', '@d2'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none' });
  await openE5(app, screen, device);
  await expect(e5Note(screen)).toBeAttached();
  await scrollToControl(screen, e3Text(screen, 'What worked'));
  const posts = [
    ['A mango bowl in one minute', 'Likes, 38', 'Saves, 11'],
    ['My walk before breakfast', 'Comments, 0', 'Saves, 4'],
  ];
  for (const [index, values] of posts.entries()) {
    const action = e5PostAction(screen, index);
    await scrollToControl(screen, action);
    for (const value of values) await expect(e3Text(screen, value)).toHaveCount(1);
    await expect(action).toHaveAccessibleName('Make one like this');
  }
  await app.screenshot('e5-what-worked');
  await tap(screen, e5PostAction(screen, 1));
  await scrollToControl(screen, screen.getByTestId('mira.pick.title'), 'up');
  await expect(e3Text(screen, 'A quiet breakfast')).toBeVisible();
  await app.screenshot('e5-what-worked-pick');
  await sendAsk(screen, 'mira.ask.home', 'Show another idea');
  await expect(e3Text(screen, 'A table by the window')).toBeVisible();
  const { picks } = await e5Fixture();
  expect(picks.map(pick => pick.bestPostPatterns)).toEqual([['My walk before breakfast'], ['My walk before breakfast']]);
});

test('E5 What worked asks before sharing a post and declining leaves Home without a pick', { tags: ['@home', '@insights', '@d2', '@consent'] }, async ({ app, screen, device }) => {
  await e5Fixture({ begin: true, action: 'none' });
  await openE5(app, screen, device, 'not-now');
  await tap(screen, e5PostAction(screen, 0));
  await expect(screen.getByTestId('mira.instagramResults.question')).toBeVisible();
  await screen.getByTestId('mira.instagramResults.notNow').tap();
  await expect(screen.getByTestId('mira.pick.make')).not.toBeAttached();
  expect((await e5Fixture()).picks).toEqual([]);
});

const cameraControl = (screen: Screen, id: string) => screen.getByTestId(`mira.camera.${id}`);

type CameraMode = 'video' | 'denied' | 'photos-library' | 'photos-pending' | 'early-words';

async function launchCamera(app: App, screen: Screen, device: Device, mode: CameraMode) {
  await launchMira(app, screen, device, false, ['-MCO_QA_CAMERA', mode]);
}

async function openSampleCamera(app: App, screen: Screen, device: Device, mode: CameraMode) {
  await launchCamera(app, screen, device, mode);
  await chooseTodayCard(screen, 1, 'A quick movement break');
  await tap(screen, screen.getByTestId('mira.words.approve'));
  await expect(screen.getByText('Your filming plan', { exact: true })).toBeVisible({ timeout: 45_000 });
  const film = screen.getByTestId('mira.shots.film');
  await scrollToControl(screen, film, 'down', undefined, { momentum: 'fast' });
  await expect(film).toHaveCount(1);
  await film.tap();
}

async function leaveCameraForClips(screen: Screen) {
  const close = cameraControl(screen, 'close');
  await expect(close).toHaveCount(1);
  await close.tap();
  await expect(close).not.toBeAttached();
  const plan = screen.getByTestId('Your Reel', { visible: true });
  const back = screen.getByTestId('BackButton', { visible: true });
  const checklistAction = screen.getByRole('button', 'Film with Mira', { exact: true });
  await scrollToControl(screen, checklistAction, 'up');
  await expect(checklistAction).toHaveCount(1);
  await expect(back).toHaveCount(1);
  await expect(back).toHaveAccessibleName('Your Reel');
  await back.tap();
  await expect(plan).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Add your clips', { exact: true }));
}

test('Physical front camera records a reviewable take', { tags: ['@camera', '@phone-only'] }, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_PHYSICAL_CAMERA !== '1', 'Select the prepared physical iPhone for this check.');
  await openSampleCamera(app, screen, device, 'video');
  const record = screen.getByTestId('mira.camera.record', { visible: true });
  const permission = screen.getByTestId(/^kTCCService(?:Camera|Microphone|SpeechRecognition)-alert$/, { visible: true });
  const denied = cameraControl(screen, 'permission');
  await expect.poll(async () => await record.count() + await permission.count() + await denied.count(),
    { timeout: 35_000 }).toBeGreaterThan(0);
  if (await permission.count() || await denied.count()) {
    await app.screenshot('camera-phone-access-gate');
    throw new Error('The physical camera requires a permission decision. The test preserved the existing permission state.');
  }
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  await expect(record).toBeEnabled();
  await app.screenshot('camera-physical-preview');
  const help = cameraControl(screen, 'help');
  await expect(help).toHaveCount(1);
  await help.tap();
  await expect(cameraControl(screen, 'moreHelp')).toBeVisible();
  await app.screenshot('camera-physical-framing-help');
  await screen.getByRole('button', 'Done', { exact: true, visible: true }).tap();
  const stop = screen.getByTestId('mira.camera.stop', { visible: true });
  await expect.poll(async () => await record.count() + await stop.count()).toBeGreaterThan(0);
  if (await record.count()) await record.tap();
  await expect(stop).toBeVisible({ timeout: 25_000 });
  await app.screenshot('camera-physical-recording');
  await expect(cameraControl(screen, 'keep')).toBeVisible({ timeout: 55_000 });
  await expect(cameraControl(screen, 'selectedTake')).toHaveText('Take 1');
  await expect(cameraControl(screen, 'framingVerdict')).toBeVisible();
  await tap(screen, screen.getByLabel('Play this take', { exact: true }));
  await app.screenshot('camera-physical-take-review');
  await cameraControl(screen, 'close').tap();
  await expect(screen.getByRole('button', 'Film with Mira', { exact: true })).toBeAttached();
});

test('Camera gives a framing tip, films automatically, and saves matching movies in Mira and Photos', { tags: ['@camera', '@core', '@clips-fixture'], video: 'on' }, async ({ app, screen, device }) => {
  const expectCopies = prepareCameraLibrary(sampleSession, bundleId, 'grant');
  await openSampleCamera(app, screen, device, 'photos-library');
  const tip = cameraControl(screen, 'tip');
  await expect(tip).toHaveText(/^(Step back one step\.|Move a little left\.)$/);
  await app.screenshot('camera-framing-tip');
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  await expect(tip).toHaveText('Ready');
  await expect(cameraControl(screen, 'count')).toHaveCount(1);
  await app.screenshot('camera-ready-count');
  await expect(cameraControl(screen, 'stop')).toBeVisible();
  await app.screenshot('camera-recording');

  const keep = cameraControl(screen, 'keep');
  await expect(keep).toBeVisible({ timeout: 45_000 });
  await expect(cameraControl(screen, 'framingVerdict')).toHaveText('You stayed in frame.');
  await expect(cameraControl(screen, 'wordsVerdict')).toHaveText('Mira could not check the words.');
  await expect(cameraControl(screen, 'pick')).toBeVisible();
  await app.screenshot('camera-take-review');
  await keep.tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  await expectCopies(1);
  await app.screenshot('camera-next-shot');

  await launchCamera(app, screen, device, 'photos-library');
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  for (const number of [2, 3]) {
    await expect(cameraControl(screen, 'shot')).toHaveText(`Shot ${number} of 3`);
    const record = cameraControl(screen, 'record');
    await expect(record).toHaveCount(1);
    await record.tap();
    await expect(cameraControl(screen, 'stop')).toBeVisible();
    await expect(keep).toBeVisible({ timeout: 50_000 });
    await expect(cameraControl(screen, 'wordsVerdict')).toHaveText(
      number === 2 ? 'Add your voice later.' : 'No words for this shot.');
    await keep.tap();
  }
  await expect(cameraControl(screen, 'shot')).toHaveCount(0);
  await expect(screen.getByText('3 clips filmed', { exact: true })).toBeVisible();
  await expectCopies(3);
  for (const number of [1, 2, 3]) {
    await expectDeliveryClip(screen, number, `Shot ${number} · Mira`);
  }
  const join = screen.getByTestId('mira.delivery.join');
  await scrollToControl(screen, join);
  await expect(join).toHaveCount(1);
  await expect(join).toBeEnabled();
  await app.screenshot('camera-all-kept-clips');
});

test('Camera offers shot help and keeps earlier takes available after Try again', { tags: ['@camera'] }, async ({ app, screen, device }) => {
  await openSampleCamera(app, screen, device, 'video');
  const help = cameraControl(screen, 'help');
  await expect(help).toHaveCount(1);
  await help.tap();
  const moreHelp = cameraControl(screen, 'moreHelp');
  await expect(moreHelp).toHaveCount(1);
  await expect(moreHelp).toBeVisible();
  await expect(screen.getByText('One arm’s length', { exact: true })).toBeVisible();
  await expect(screen.getByText('Sit at a table with the phone supported by heavy books.', { exact: true })).toBeVisible();
  await app.screenshot('camera-more-help');
  const done = screen.getByRole('button', 'Done', { exact: true, visible: true });
  await expect(done).toHaveCount(1);
  await done.tap();

  const record = cameraControl(screen, 'record');
  await expect(record).toBeEnabled();
  await record.tap();
  const tryAgain = cameraControl(screen, 'retake');
  await expect(tryAgain).toBeVisible({ timeout: 45_000 });
  await expect(tryAgain).toHaveAccessibleName('Try again');
  await tryAgain.tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  await expect(cameraControl(screen, 'keep')).toBeVisible({ timeout: 45_000 });

  const selected = cameraControl(screen, 'selectedTake');
  await expect(selected).toHaveText(/^Take [12]$/);
  const otherTake = await selected.textContent() === 'Take 1' ? 2 : 1;
  for (const take of [1, 2]) {
    await expect(cameraControl(screen, `take.${take}`)).toHaveCount(1);
  }
  const pick = cameraControl(screen, 'pick');
  await expect(pick).toHaveText('Mira’s pick');
  await launchCamera(app, screen, device, 'video');
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  for (const take of [1, 2]) {
    await expect(cameraControl(screen, `take.${take}`)).toHaveCount(1);
  }
  await cameraControl(screen, `take.${otherTake}`).tap();
  await expect(selected).toHaveText(`Take ${otherTake}`);
  await expect(pick).toHaveText(`Mira’s pick is take ${3 - otherTake}`);
  await app.screenshot('camera-retake-selection');
  await cameraControl(screen, 'keep').tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  await leaveCameraForClips(screen);
  await expectDeliveryClip(screen, 1, `Shot 1 · Take ${otherTake} · Mira`);
});

test('Camera keeps a short take in review for another try', { tags: ['@camera'] }, async ({ app, screen, device }) => {
  await openSampleCamera(app, screen, device, 'video');
  const record = cameraControl(screen, 'record');
  await expect(record).toHaveCount(1);
  await record.tap();
  const stop = cameraControl(screen, 'stop');
  await expect(stop).toHaveCount(1);
  await stop.tap();
  const keep = cameraControl(screen, 'keep');
  await expect(keep).toHaveCount(1);
  await keep.tap();
  await expect(screen.getByText('This take is too short. Try again and film for at least 5 seconds.', { exact: true })).toBeVisible();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  const retake = cameraControl(screen, 'retake');
  await expect(retake).toHaveCount(1);
  await retake.tap();
  await expect(record).toBeVisible();
});

test('Camera keeps the spoken take when she finishes the words early', { tags: ['@camera'] }, async ({ app, screen, device }) => {
  await openSampleCamera(app, screen, device, 'early-words');
  const shot = cameraControl(screen, 'shot');
  await expect(shot).toHaveText('Shot 1 of 3');
  await expect(cameraControl(screen, 'stop')).toBeVisible({ timeout: 30_000 });
  const keep = cameraControl(screen, 'keep');
  await expect(keep).toBeVisible({ timeout: 30_000 });
  await expect(cameraControl(screen, 'wordsVerdict')).toHaveText('You said all the words.');
  await expect(keep).toHaveCount(1);
  await keep.tap();
  await expect(shot).toHaveText('Shot 2 of 3');
  await leaveCameraForClips(screen);
  await expectDeliveryClip(screen, 1, 'Shot 1 · Mira');
});

test('Camera opens the next shot when Photos add access is denied and keeps the take', { tags: ['@camera', '@clips-fixture'], video: 'on' }, async ({ app, screen, device }) => {
  const expectCopies = prepareCameraLibrary(sampleSession, bundleId, 'revoke');
  await openSampleCamera(app, screen, device, 'photos-library');
  const keep = cameraControl(screen, 'keep');
  await expect(keep).toBeVisible({ timeout: 45_000 });
  await expect(keep).toHaveCount(1);
  await keep.tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  const notice = cameraControl(screen, 'photosNotice');
  await expect(notice).toHaveCount(1);
  await expect(notice).toHaveText('Saved in Mira. Not saved to Photos.');
  await expectCopies(1);
  await expect(cameraControl(screen, 'record')).toBeEnabled();
  await expect(cameraControl(screen, 'retryPhotos')).toHaveCount(0);
  await app.screenshot('camera-photos-denied-next-shot');

  await launchCamera(app, screen, device, 'photos-library');
  const shot = cameraControl(screen, 'shot');
  for (const number of [2, 3]) {
    await expect(shot).toHaveText(`Shot ${number} of 3`);
    const record = cameraControl(screen, 'record');
    await expect(record).toHaveCount(1);
    await record.tap();
    await expect(keep).toBeVisible({ timeout: 50_000 });
    await keep.tap();
  }
  await expect(shot).toHaveCount(0);
  await expect(notice).toHaveCount(1);
  await expect(notice).toHaveText('Saved in Mira. Not saved to Photos.');
  await expect(screen.getByText('3 clips filmed', { exact: true })).toBeVisible();
  await expectCopies(3);
  await app.screenshot('camera-photos-denied-delivery');
  for (const number of [1, 2, 3]) {
    await expectDeliveryClip(screen, number, `Shot ${number} · Mira`);
  }
});

test('Camera keeps both interrupted shots in Mira and saves only the retried shot to Photos', { tags: ['@camera', '@clips-fixture'] }, async ({ app, screen, device }) => {
  const expectCopies = prepareCameraLibrary(sampleSession, bundleId, 'grant');
  await openSampleCamera(app, screen, device, 'photos-pending');
  const keep = cameraControl(screen, 'keep');
  const saving = cameraControl(screen, 'savingPhotos');
  const retry = cameraControl(screen, 'retryPhotos');
  const next = cameraControl(screen, 'continue');
  const record = cameraControl(screen, 'record');
  await expect(keep).toBeVisible({ timeout: 45_000 });
  await keep.tap();
  await expect(saving).toBeVisible();

  await launchCamera(app, screen, device, 'photos-pending');
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 1 of 3');
  await expect(keep).toHaveCount(0);
  await expect(retry).toHaveCount(1);
  await expect(next).toHaveCount(1);
  await app.screenshot('camera-photos-retry-after-relaunch');
  await next.tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  await expectCopies(1, false);
  await expect(record).toHaveCount(1);
  await record.tap();
  await expect(keep).toBeVisible({ timeout: 50_000 });
  await keep.tap();
  await expect(saving).toBeVisible();

  await launchCamera(app, screen, device, 'photos-library');
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 2 of 3');
  await expect(retry).toHaveCount(1);
  await retry.tap();
  await expect(cameraControl(screen, 'shot')).toHaveText('Shot 3 of 3');
  await expectCopies(2);
  await leaveCameraForClips(screen);
  await expectDeliveryClip(screen, 1, 'Shot 1 · Mira');
  await expectDeliveryClip(screen, 2, 'Shot 2 · Mira');
  const swap = screen.getByTestId('mira.delivery.swap.2');
  await tap(screen, swap);
  await tapMenuItem(screen, 'Shot 2 · Mira');
});

test('Camera denial offers the external filming checklist and clip import', { tags: ['@camera'] }, async ({ app, screen, device }) => {
  await openSampleCamera(app, screen, device, 'denied');
  await expect(cameraControl(screen, 'permission')).toHaveText('Camera access is off');
  await expect(cameraControl(screen, 'record')).toHaveCount(0);
  const fallback = cameraControl(screen, 'fallback');
  await expect(fallback).toHaveAccessibleName('Film with your camera');
  await app.screenshot('camera-permission-denied');
  await fallback.tap();
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  await expect(screen.getByText('Shot 1 of 3', { exact: true })).toBeVisible();
  await tap(screen, screen.getByRole('button', 'Mark filmed', { exact: true }));
  await expect(screen.getByRole('button', 'Mark not filmed', { exact: true })).toHaveCount(1);
  await app.screenshot('camera-external-filming');

  const back = screen.getByTestId('BackButton', { visible: true });
  await expect(back).toHaveCount(1);
  await back.tap();
  await tap(screen, screen.getByRole('button', 'Add your clips', { exact: true }));
  const addClips = screen.getByTestId('mira.delivery.add');
  await expect(addClips).toHaveCount(1);
  await expect(addClips).toBeVisible();
});

test("Camera voice can be switched off in Profile and stays off after relaunch", { tags: ['@camera'] }, async ({ app, screen, device }) => {
  const profile = screen.getByTestId('mira.fixture.profile', { visible: true });
  const voice = screen.getByTestId('mira.profile.cameraVoice');
  await launchMira(app, screen, device);
  await expect(profile).toHaveCount(1);
  await profile.tap();
  await scrollToControl(screen, voice);
  await expect(voice).toHaveAccessibleName("Mira's voice");
  await expect(voice).toBeChecked();
  await expect(voice).toHaveCount(1);
  await voice.tap();
  await expect(voice).not.toBeChecked();
  await app.screenshot('camera-voice-off');

  const done = screen.getByRole('button', 'Done', { exact: true, visible: true });
  await expect(done).toHaveCount(1);
  await done.tap();
  await launchMira(app, screen, device);
  await expect(profile).toHaveCount(1);
  await profile.tap();
  await scrollToControl(screen, voice);
  await expect(voice).toHaveCount(1);
  await expect(voice).not.toBeChecked();
});

test('Camera recovers the original shot and films the revised plan after an interrupted Keep', { tags: ['@camera'] }, async ({ app, screen, device }) => {
  await openSampleCamera(app, screen, device, 'photos-pending');
  const keep = cameraControl(screen, 'keep');
  await expect(keep).toBeVisible({ timeout: 45_000 });
  await expect(keep).toHaveCount(1);
  await keep.tap();
  await expect(cameraControl(screen, 'savingPhotos')).toBeVisible();
  await device.closeApp();
  revisePendingCameraBoard(sampleSession, bundleId);

  await launchCamera(app, screen, device, 'video');
  const shot = cameraControl(screen, 'shot');
  await expect(shot).toHaveText('Shot 1 of 3');
  const next = cameraControl(screen, 'continue');
  await expect(next).toHaveCount(1);
  await next.tap();
  await expect(shot).toHaveText('Shot 1 of 2');
  const record = cameraControl(screen, 'record');
  await expect(record).toHaveCount(1);
  await expect(record).toBeEnabled();
  await record.tap();
  await expect(cameraControl(screen, 'stop')).toBeVisible();
  await expect(keep).toBeVisible({ timeout: 45_000 });
  await keep.tap();
  await expect(shot).toHaveText('Shot 2 of 2');
});

const historyControl = (screen: Screen, id: string) => screen.getByTestId(`mira.history.${id}`);
const historyTags = ['@history', '@core'];
const historyLaunchArguments = ['-MCO_QA_HISTORY', '1'];
const historyWatchArguments = [...historyLaunchArguments, '-MCO_QA_HISTORY_SPEECH_DENIED', '1'];
const historyCreatorID = 'E6000000-0000-4000-8000-000000000001';
const historyConnectionVersion = '2026-11-30T00:00:00Z';
const firstHistoryPoint = 'Show the full exercise in the first shot.';
const revisedHistoryPoint = 'Start with one close-up of the movement.';

async function historyFixture(update: {
  begin?: boolean; missingComments?: boolean; suggestPool?: boolean; suggest?: boolean; finish?: boolean; release?: boolean;
  declineUnavailable?: boolean; restoreDecline?: boolean; concurrentEdit?: boolean;
  watch?: { total: number; failIndex?: number; holdIndex?: number; retryIndex?: number };
} = {}) {
  const address = process.env.MIRA_D2_FIXTURE_CONTROL;
  if (!address || !process.env.MIRA_E2E_D2_ENDPOINT) throw new Error('Set both D2 fixture endpoints for E6.');
  const response = await fetch(`${address}/control`, {
    method: 'POST', headers: { 'Content-Type': 'application/json' }, body: JSON.stringify({ scenario: 'E6', ...update }),
  });
  expect(response.ok).toBe(true);
  return await response.json() as {
    state: {
      decision: string; stage: string | null; commentsMissing: boolean; revision: number; poolPending: boolean;
      watchProcessed?: number; watchTotal?: number;
    };
    requests: { action: string; index?: number; text?: string; revision?: number }[];
    runStarts: number; providerBatches: number; commentReads: number;
    watch: null | {
      next: number[]; downloads: number[]; interrupted: number[]; inFlight: number; maxInFlight: number;
      submissions: { index: number; frameCount: number; validFrames: number; distinctFrames: number;
        hasTranscript: boolean; shapeValid: boolean }[];
    };
  };
}

async function allowHistory(screen: Screen) {
  await expect(historyControl(screen, 'consent')).toHaveCount(1);
  const allow = historyControl(screen, 'allow');
  await expect(allow).toHaveCount(1);
  await allow.tap();
}

async function openHistoryProfile(screen: Screen) {
  const profile = screen.getByTestId('mira.fixture.profile');
  await expect(profile).toHaveCount(1);
  await profile.tap();
}

async function openHistorySummary(screen: Screen) {
  const summary = historyControl(screen, 'profile.summary');
  await expect(summary).toHaveCount(1);
  await tap(screen, summary);
  await expect(historyControl(screen, 'summary')).toBeVisible();
}

test('E6 allows post history, shows progress in both places and opens the finished summary after relaunch', { tags: historyTags, video: 'on' }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await expect(historyControl(screen, 'allow')).toBeVisible();
  await expect(historyControl(screen, 'disclosure')).toHaveText(
    'Mira sends captions, comment text, numbers, a few pictures from Reels, and the words spoken in them to OpenAI.',
  );
  await expect(historyControl(screen, 'localMedia')).toHaveText('The video and sound stay on your phone.');
  expect(await historyFixture()).toMatchObject({ runStarts: 0, providerBatches: 0 });
  await app.screenshot('e6-history-consent');
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  const progress = historyControl(screen, 'home.progress');
  await expect(progress).toHaveCount(1);
  await scrollToControl(screen, progress);
  await expect(progress).toHaveText('Mira is reading your posts… 40 of 212');
  await app.screenshot('e6-history-home-progress');
  await openHistoryProfile(screen);
  await expect(historyControl(screen, 'profile.progress')).toHaveText('Mira is reading your posts… 40 of 212');
  await app.screenshot('e6-history-profile-progress');
  await device.closeApp();
  expect(await historyFixture({ finish: true })).toMatchObject({
    state: { decision: 'allowed', stage: 'complete' }, runStarts: 1, providerBatches: 1,
  });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  await openHistorySummary(screen);
  await expect(historyControl(screen, 'point.1')).toHaveText(firstHistoryPoint);
  await expect(historyControl(screen, 'example.1')).toHaveAccessibleName('My first sled push');
  await expect(historyControl(screen, 'reconnect')).not.toBeAttached();
  await app.screenshot('e6-history-summary');
  const lastExample = historyControl(screen, 'example.3');
  await scrollToControl(screen, lastExample);
  await expect(lastExample).toHaveAccessibleName('Three rounds at the gym');
});

test('E6 Not now sends only the consent decision and Home stays usable', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  const notNow = historyControl(screen, 'notNow');
  await expect(notNow).toHaveCount(1);
  await notNow.tap();
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect(makeToday(screen)).toBeEnabled();
  const statusRequests = (await historyFixture()).requests.filter(request => request.action === 'status').length;
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await expect(makeToday(screen)).toBeEnabled();
  await expect.poll(async () => (await historyFixture()).requests.filter(request => request.action === 'status').length)
    .toBeGreaterThan(statusRequests);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect(historyControl(screen, 'home.progress')).not.toBeAttached();
  const result = await historyFixture();
  expect(result).toMatchObject({ state: { decision: 'declined', stage: null }, runStarts: 0, providerBatches: 0, commentReads: 0 });
  expect(result.requests.filter(request => request.action !== 'status')).toEqual([
    { action: 'decline', creatorID: historyCreatorID, connectionVersion: historyConnectionVersion },
  ]);
  await app.screenshot('e6-history-declined-home');
});

test('E6 history with missing comments shows the reconnect prompt and the summary', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, missingComments: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  expect(await historyFixture({ finish: true })).toMatchObject({
    state: { stage: 'complete', commentsMissing: true }, runStarts: 1, providerBatches: 1, commentReads: 0,
  });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  const reconnect = historyControl(screen, 'reconnect');
  await expect(reconnect).toHaveCount(1);
  await scrollToControl(screen, reconnect);
  await expect(reconnect).toBeEnabled();
  await app.screenshot('e6-history-reconnect');
  await tap(screen, reconnect);
  const reconnectAction = screen.getByRole('button', 'Connect again', { exact: true, visible: true });
  await expect(reconnectAction).toHaveCount(1);
  await expect(reconnectAction).toBeEnabled();
  const back = screen.getByTestId('BackButton', { visible: true });
  await expect(back).toHaveCount(1);
  await back.tap();
  await openHistorySummary(screen);
  await expect(historyControl(screen, 'point.1')).toHaveText(firstHistoryPoint);
});

async function selectFirstHistoryPoint(screen: Screen) {
  const change = historyControl(screen, 'change.1');
  await expect(change).toHaveCount(1);
  await tap(screen, change);
  const ask = historyControl(screen, 'ask');
  await expect(ask).toHaveCount(1);
  return ask;
}

async function reviewHistoryDraft(screen: Screen) {
  const send = screen.getByRole('button', 'Send to Mira', { exact: true, visible: true });
  await expect(send).toHaveCount(1);
  await send.tap();
}

test('E6 Change this saves an Ask Mira correction and keeps the example after relaunch', { tags: historyTags, video: 'on' }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await historyFixture({ finish: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  await openHistorySummary(screen);
  await expect(historyControl(screen, 'point.1')).toHaveText(firstHistoryPoint);
  const choose = historyControl(screen, 'chooseChange');
  await expect(choose).toHaveCount(1);
  await tap(screen, choose);
  await app.screenshot('e6-history-choose-point');
  const ask = await selectFirstHistoryPoint(screen);
  await fillText(ask, revisedHistoryPoint);
  await app.screenshot('e6-history-edit-point');
  await reviewHistoryDraft(screen);
  const save = historyControl(screen, 'saveChange');
  await expect(save).toHaveCount(1);
  await app.screenshot('e6-history-ask-mira');
  await save.tap();
  await expect(historyControl(screen, 'point.1')).toHaveText(revisedHistoryPoint);
  const result = await historyFixture();
  expect(result.state.revision).toBe(2);
  expect(result.requests.filter(request => request.action === 'change')).toEqual([
    { action: 'change', creatorID: historyCreatorID, connectionVersion: historyConnectionVersion, index: 0, text: revisedHistoryPoint, revision: 1 },
  ]);
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  await openHistorySummary(screen);
  await expect(historyControl(screen, 'point.1')).toHaveText(revisedHistoryPoint);
  await expect(historyControl(screen, 'example.1')).toHaveAccessibleName('My first sled push');
  await app.screenshot('e6-history-correction-saved');
});

test('E6 approves the suggested accounts with one tap before checking their Reels', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, suggestPool: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  expect(await historyFixture({ suggest: true })).toMatchObject({ state: { poolPending: true }, providerBatches: 0 });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  const review = historyControl(screen, 'pool');
  await expect(review).toHaveCount(1);
  await tap(screen, review);
  await expect(historyControl(screen, 'pool.title')).toBeVisible();
  const approve = historyControl(screen, 'pool.approve');
  await expect(approve).toHaveCount(1);
  await app.screenshot('e6-history-suggested-accounts');
  await approve.tap();
  await expect.poll(async () => (await historyFixture()).state.poolPending).toBe(false);
  const result = await historyFixture({ finish: true });
  expect(result.requests.filter(request => request.action === 'approvePool')).toEqual([
    { action: 'approvePool', creatorID: historyCreatorID, connectionVersion: historyConnectionVersion,
      handles: ['fixture_stride_training', 'fixture_sled_club'] },
  ]);
  expect(result).toMatchObject({ state: { stage: 'complete' }, providerBatches: 1 });
});

test('E6 phone watcher resumes the interrupted Reel after Mira closes', { tags: historyTags, video: 'on' }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, watch: { total: 3, holdIndex: 1 } });
  await launchMira(app, screen, device, false, historyWatchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect.poll(async () => (await historyFixture()).watch).toMatchObject({
    inFlight: 1, submissions: [{ index: 0, validFrames: 6 }],
  });
  const homeProgress = historyControl(screen, 'home.progress');
  await expect(homeProgress).toHaveCount(1);
  await scrollToControl(screen, homeProgress);
  await expect(homeProgress).toHaveText('Mira is watching your Reels… 1 of 3');
  await app.screenshot('e6-history-watching-home');
  await openHistoryProfile(screen);
  await expect(historyControl(screen, 'profile.progress')).toHaveText('Mira is watching your Reels… 1 of 3');
  await app.screenshot('e6-history-watching-profile');

  await device.closeApp();
  await expect.poll(async () => (await historyFixture()).watch).toMatchObject({
    inFlight: 0, submissions: [{ index: 0 }],
  });
  const closed = await historyFixture();
  expect(closed.state.watchProcessed).toBe(1);
  expect(closed.watch?.interrupted.length).toBeGreaterThan(0);
  expect(closed.watch?.interrupted.every(index => index === 1)).toBe(true);
  const downloadsBeforeRestart = closed.watch?.downloads.length ?? 0;
  await launchMira(app, screen, device, false, historyWatchArguments);
  await expect.poll(async () => {
    const watch = (await historyFixture()).watch;
    return watch?.inFlight === 1 && watch.downloads.length > downloadsBeforeRestart
      && watch.downloads.at(-1) === 1;
  }).toBe(true);
  await historyFixture({ release: true });
  await expect.poll(async () => (await historyFixture()).state.stage).toBe('complete');
  const result = await historyFixture();
  expect(result).toMatchObject({ runStarts: 1, providerBatches: 1, state: { watchProcessed: 3 } });
  expect(result.watch?.maxInFlight).toBe(1);
  for (const positions of [result.watch?.next, result.watch?.downloads]) {
    expect(positions?.[0]).toBe(0);
    expect(positions?.at(-1)).toBe(2);
    expect(positions?.slice(1, -1).length).toBeGreaterThanOrEqual(2);
    expect(positions?.slice(1, -1).every(index => index === 1)).toBe(true);
  }
  expect(result.watch?.submissions.map(item => item.index)).toEqual([0, 1, 2]);
  await openHistoryProfile(screen);
  await openHistorySummary(screen);
  await expect(historyControl(screen, 'point.1')).toHaveText(firstHistoryPoint);
});

test('E6 phone watcher advances to the next Reel after a failed download', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, watch: { total: 2, failIndex: 0 } });
  await launchMira(app, screen, device, false, historyWatchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect.poll(async () => (await historyFixture()).state.stage).toBe('complete');
  const result = await historyFixture();
  expect(result.state.watchProcessed).toBe(2);
  expect(result.watch).toMatchObject({ next: [0, 1], downloads: [0, 1], maxInFlight: 1 });
  expect(result.watch?.submissions).toMatchObject([
    { index: 0, frameCount: 0, hasTranscript: false, shapeValid: true },
    { index: 1, frameCount: 6, validFrames: 6, shapeValid: true },
  ]);
});

test('E6 phone watcher sends only small JPEGs when speech recognition is denied', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, watch: { total: 1 } });
  await launchMira(app, screen, device, false, historyWatchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect.poll(async () => (await historyFixture()).state.stage).toBe('complete');
  const result = await historyFixture();
  expect(result.watch).toMatchObject({ next: [0], downloads: [0], maxInFlight: 1 });
  expect(result.watch?.submissions).toEqual([
    { index: 0, frameCount: 6, validFrames: 6, distinctFrames: 6, hasTranscript: false, shapeValid: true },
  ]);
});

test('E6 retries the same Reel after a temporary CDN error and submits its pictures once', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, watch: { total: 1, retryIndex: 0 } });
  await launchMira(app, screen, device, false, historyWatchArguments);
  await allowHistory(screen);
  await expect.poll(async () => (await historyFixture()).state.stage).toBe('complete');
  const result = await historyFixture();
  expect(result.watch?.downloads).toEqual([0, 0]);
  expect(result.watch?.submissions).toEqual([
    { index: 0, frameCount: 6, validFrames: 6, distinctFrames: 6, hasTranscript: false, shapeValid: true },
  ]);
});

test('E6 Not now opens Home while offline and sends her decision once the server returns', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true, declineUnavailable: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  const notNow = historyControl(screen, 'notNow');
  await expect(notNow).toHaveCount(1);
  await notNow.tap();
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect(makeToday(screen)).toBeEnabled();
  await expect.poll(async () => (await historyFixture()).requests.some(request => request.action === 'decline')).toBe(true);
  expect((await historyFixture()).state.decision).toBe('pending');
  await device.closeApp();
  await historyFixture({ restoreDecline: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await expect.poll(async () => (await historyFixture()).state.decision).toBe('declined');
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await expect(makeToday(screen)).toBeEnabled();
  const result = await historyFixture();
  expect(result.requests.filter(request => !['status', 'decline'].includes(request.action))).toEqual([]);
  expect(result.runStarts).toBe(0);
});

test('E6 keeps her correction when another edit reaches the server first', { tags: historyTags }, async ({ app, screen, device }) => {
  await historyFixture({ begin: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await allowHistory(screen);
  await expect(historyControl(screen, 'consent')).not.toBeAttached();
  await historyFixture({ finish: true });
  await launchMira(app, screen, device, false, historyLaunchArguments);
  await openHistoryProfile(screen);
  await openHistorySummary(screen);
  const choose = historyControl(screen, 'chooseChange');
  await expect(choose).toHaveCount(1);
  await tap(screen, choose);
  await fillText(await selectFirstHistoryPoint(screen), revisedHistoryPoint);
  await reviewHistoryDraft(screen);
  await historyFixture({ concurrentEdit: true });
  const save = historyControl(screen, 'saveChange');
  await expect(save).toHaveCount(1);
  await save.tap();
  const ask = await selectFirstHistoryPoint(screen);
  await expectFieldValue(ask, revisedHistoryPoint);
  await reviewHistoryDraft(screen);
  await expect(save).toHaveCount(1);
  await save.tap();
  await expect(historyControl(screen, 'point.1')).toHaveText(revisedHistoryPoint);
  const result = await historyFixture();
  expect(result.state.revision).toBe(3);
  expect(result.requests.filter(request => request.action === 'change').map(({ revision, text }) => [revision, text])).toEqual([
    [1, revisedHistoryPoint], [2, revisedHistoryPoint],
  ]);
});
