import { test, type Device } from '@e2e-dev/mobile';
import { expect, type App, type Locator, type Screen } from 'e2e';
import { appendFileSync, mkdirSync, readFileSync } from 'node:fs';
import { resolve } from 'node:path';
import { e3Brief, e3Deliverables } from './fixtures/mira-deal-brief';
import { answerBrandInterview, openLegacyIdeas, openPickedShotList, miraTabControl, miraReelRows, openMiraReelsList, switchMiraTab as tab } from './mira-e2-support';
import {
  backOut, closeKeyboard, dialogByText, dismissPopover, expectFieldValue, fieldValue, mobileScrollViews,
  scrollToControl, swipeMobileControl, tapMenuItem, tapVisibleControl, waitForMobileApp,
} from './mobile-support';
import { launchArguments as e5LaunchArguments, passiveLaunchArguments as launchArguments } from '../e2e.mira.config';

const evidence = resolve(
  process.env.MIRA_E2E_LIVE_LEDGER_DIR ?? process.env.MIRA_E2E_OUTPUT ?? 'work/evidence/mira-live-journey',
);
const ledgerPath = resolve(evidence, 'live-requests.jsonl');
const timeout = 240_000;
const pictureLimit = process.env.MIRA_E2E_LIVE_PICTURE_LIMIT === '15' ? 15 : 9;
const maxPicturesPerCard = 5;
const pictureLimitReason = 'not run (picture limit not provable)';
const recorded = (path = ledgerPath) => {
  try {
    return readFileSync(path, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line) as Entry);
  } catch (error) {
    if (error instanceof Error && 'code' in error && error.code === 'ENOENT') return [];
    throw error;
  }
};

type Entry = {
  scenario: number; action: string; calls?: number; title?: string; at?: string;
  card?: number; pictures?: number; pictureSlots?: number; shots?: number; milliseconds?: number;
};

function record(entry: Entry) {
  mkdirSync(evidence, { recursive: true });
  appendFileSync(ledgerPath, `${JSON.stringify({ at: new Date().toISOString(), ...entry })}\n`, { mode: 0o600 });
}

function fitsPictureBudget(cards: number) {
  const reserved = recorded().reduce((total, entry) => total + (entry.pictureSlots ?? 0), 0);
  return reserved + cards * maxPicturesPerCard <= pictureLimit;
}

function reservePictures(scenario: number, action: string, cards: number) {
  if (!fitsPictureBudget(cards)) throw new Error(pictureLimitReason);
  record({ scenario, action, pictureSlots: cards * maxPicturesPerCard });
}

async function request(scenario: number, action: string, calls: number, tap: () => Promise<void>) {
  const prior = recorded();
  const limit = Math.min(6, Number(process.env.MIRA_E2E_LIVE_REQUEST_LIMIT ?? '6'));
  expect(prior.reduce((total, entry) => total + (entry.calls ?? 0), 0) + calls).toBeLessThanOrEqual(limit);
  expect(prior.filter(entry => entry.scenario === scenario && entry.action === action && entry.calls)).toHaveLength(0);
  record({ scenario, action, calls });
  await tap();
  record({ scenario, action: `${action} tap returned` });
}

const text = (screen: Screen, name: string | RegExp) => screen.getByText(name, { exact: true, visible: true });
const button = (screen: Screen, name: string | RegExp) => screen.getByRole('button', name, { exact: true });
const back = (screen: Screen) => screen.getByTestId('BackButton', { visible: true });
const approve = (screen: Screen) => screen.getByTestId('mira.words.approve');
const keyboardWindow = (screen: Screen) => screen.getByRole('window', 'Next keyboard', { exact: true });

async function waitForNavigation(screen: Screen) {
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  await expect.poll(async () => await tabs.count() === 1 || await back(screen).count() === 1,
    { timeout: 45_000 }).toBe(true);
}

async function launch(app: App, screen: Screen, device: Device) {
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true });
  await app.open();
  try {
    await tabs.count();
  } catch (error) {
    if (!(error instanceof Error && /is not running/.test(error.message))) throw error;
    await device.openApp('com.prateekranka.creatorcontenthelper', { relaunch: true, launchArguments });
    await waitForMobileApp(screen);
  }
  await expect(screen.getByTestId('sign-in.welcome')).not.toBeVisible();
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.isVisible()) {
    await verification.getByRole('button', 'Not Now', { exact: true }).tap();
  }
  await waitForNavigation(screen);
}

async function root(screen: Screen, name: string) {
  await tab(screen, name);
  await backOut(screen);
  await expect(await miraTabControl(screen, 'Profile')).toBeVisible();
}

async function menu(screen: Screen, name: string) {
  const popup = screen.getByRole('pop-up-button', name, { exact: true });
  await (await popup.count() ? popup : button(screen, name)).tap();
}

async function openProject(screen: Screen, title: string) {
  await root(screen, 'My Brand');
  await openMiraReelsList(screen);
  await tapVisibleControl(screen, miraReelRows(screen).filter({ hasText: title }));
}

function todayTitle() {
  const title = recorded().findLast(entry => entry.action === 'selected Today project')?.title;
  test.skip(!title, 'The Today scenario has no selected live project.');
  return title!;
}

async function fit(screen: Screen, locator: Locator, direction: 'up' | 'down' = 'down') {
  await scrollToControl(screen, locator, direction);
  await expect(locator).toBeVisible();
}

async function selectShots(screen: Screen) {
  const tab = screen.getByRole('tab', 'Shots', { exact: true });
  await tapVisibleControl(screen, await tab.count() ? tab.first() : button(screen, 'Shots').first());
}

async function waitForOutput(screen: Screen, output: Locator, message: string, limit = timeout) {
  await expect.poll(async () => {
    const failure = screen.getByText(/^(Mira could not finish\.|Could not check this idea\.|Allow AI to write ideas first\.|The network connection was lost\.)/, { visible: true });
    if (await (await dialogByText(screen, 'Mira')).isVisible() || await failure.isVisible()) {
      return 'Mira reported a generation failure';
    }
    return await output.count() ? 'ready' : 'waiting';
  }, { timeout: limit, interval: 3_000, message }).not.toBe('waiting');
  await expect(output).toHaveCount(1);
}

async function todayKeyboard(app: App, screen: Screen, device: Device) {
  const field = screen.getByRole('textbox', 'What can you film today?', { exact: true });
  await scrollToControl(screen, field, 'either');
  const ideaCard = (await mobileScrollViews(screen)).filter({ has: field }).first();
  const restingMake = ideaCard.getByRole('button', "Make today's Reel", { exact: true });
  const pinnedMake = screen.getByTestId('mira.today.make');
  await expect(field).toHaveCount(1);
  await expect(restingMake).toHaveCount(1);
  await expect(field).toBeVisible();
  await expect(restingMake).toBeVisible();
  const prompt = 'At the gym, sled push';
  await field.fill(prompt);
  await expectFieldValue(field, prompt);
  const keyboard = keyboardWindow(screen);
  await expect(keyboard).toHaveCount(1);
  await expect(keyboard).toBeVisible();
  await expect(pinnedMake).toHaveCount(1);
  await expect(pinnedMake).toBeVisible();
  await expect(pinnedMake).toBeEnabled();
  await expect(device.locator('id=mira.today.make role=button hittable enabled')).toHaveCount(1);
  await app.screenshot('keyboard-open');
  await closeKeyboard(screen, field);
  await expect(keyboard).not.toBeVisible();
  await expectFieldValue(field, prompt);
  await app.screenshot('keyboard-closed');

  const gym = ideaCard.getByRole('button', 'Gym', { exact: true });
  const ten = ideaCard.getByRole('button', '10 min', { exact: true });
  await expect(gym).toHaveCount(1);
  await expect(ten).toHaveCount(1);
  await expect(gym).toBeSelected();
  await field.tap();
  await expect(keyboard).toBeVisible();
  const makeBox = await pinnedMake.boundingBox();
  expect(makeBox).not.toBeNull();
  await scrollToControl(screen, ten, 'down', makeBox!.y);
  await expect(ten).toHaveCount(1);
  await expect(ten).toBeVisible();
  await expect(ten).toBeEnabled();
  await ten.tap();
  await expect(ten).toBeSelected();
  await expect(keyboard).not.toBeVisible();
  await expectFieldValue(field, `${prompt}, 10 minutes`);
  await expect(restingMake).toHaveCount(1);
  await expect(restingMake).toBeVisible();
  await expect(restingMake).toBeEnabled();
  await app.screenshot('today-chip-after-keyboard');
}

test('1 Today keyboard only keeps the request and the Make button reachable', { tags: ['@home', '@phone-only'] }, async ({ app, screen, device }) => {
  const session = process.env.MIRA_E2E_FIXTURE_SESSION;
  expect(session).toMatch(/^mira-t2-phone-/);
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true,
    launchArguments: [...launchArguments, '-MCO_FORCE_FIXTURE_UI', '1', '-MCO_QA_SESSION', `${session}-today-${Date.now()}`],
  });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.isVisible()) await verification.getByRole('button', 'Not Now', { exact: true }).tap();
  await tab(screen, 'Home');
  await expect(await miraTabControl(screen, 'Profile')).toBeVisible();
  await todayKeyboard(app, screen, device);
});

test('E1 live Home makes ideas and opens Words and the one-page shot list', {
  timeout: 720_000, tags: ['@home', '@words', '@shots', '@insights', '@d2', '@phone-only'],
}, async ({ app, screen, device }) => {
  const cards = 3;
  test.skip(!fitsPictureBudget(cards), pictureLimitReason);
  reservePictures(1, 'Reserve pictures for the Today batch before launch', cards);
  await launch(app, screen, device);
  const prior = recorded().find(entry => entry.scenario === 1 && entry.calls);
  let started = prior?.at ? Date.parse(prior.at) : Date.now();
  if (!prior) {
    await checkHomeInsights(app, screen);
    const idea = screen.getByText('Nothing planned today Want an idea?', { exact: true });
    if (await idea.count()) {
      await fit(screen, idea, 'up');
      await root(screen, 'Home');
      await todayKeyboard(app, screen, device);
    }
    await openLegacyIdeas(screen);
    const prompt = screen.getByTestId('mira.today.request');
    const value = 'At home, 10 minutes to film a breakfast Reel';
    await prompt.fill(value);
    await closeKeyboard(screen, prompt);
    await expectFieldValue(prompt, value);
    const make = screen.getByTestId('mira.today.make');
    await app.screenshot('e1-live-legacy-idea-request');
    started = Date.now();
    await request(1, 'Compare three ideas from Profile', 3, () => make.tap());
  } else {
    const step = screen.getByTestId('mira.task.step');
    const screenStep = await step.count() ? await step.textContent() : undefined;
    if (screenStep === '2 / 6' || screenStep === '3 / 6') {
      await captureE1Plan(app, screen);
      return;
    }
    expect(await screen.getByTestId('mira.today.page.1').count(),
      'The first live batch must still be open before retrying without another request.').toBe(1);
  }
  const deadline = Date.now() + timeout;
  const ready = screen.getByRole('button', /^Idea [1-3] of 3, ready$/);
  const failed = screen.getByRole('button', /^Idea [1-3] of 3, (did not load|needs an update)$/);
  const steps = ['Writing your words, now', 'Planning 3 shots, now', 'Planning 3 shots, done'];
  const observed = new Map<string, number>();
  await expect.poll(async () => {
    if (await failed.count() || await (await dialogByText(screen, 'Mira')).isVisible()
      || await screen.getByTestId('mira.today.aiPermissionNeeded').isVisible()) return 'failed';
    if (await ready.count() === 3) return 'ready';
    for (const [index, step] of steps.entries()) {
      if (!await screen.getByLabel(step, { exact: true, visible: true }).isVisible()) continue;
      const page = await screen.getByText(/^[1-3] of 3$/, { visible: true }).first().textContent();
      const key = page ?? 'current card';
      const previous = observed.get(key) ?? -1;
      expect(index).toBeGreaterThanOrEqual(previous);
      if (index > previous) {
        observed.set(key, index);
        record({ scenario: 1, action: step, card: Number(page?.[0]) || undefined, milliseconds: Date.now() - started });
        await app.screenshot(`live-wait-${key[0]}-${index + 1}`);
      }
      break;
    }
    return 'waiting';
  }, { timeout: Math.max(1, deadline - Date.now()), interval: 1_000 }).not.toBe('waiting');
  await expect(ready).toHaveCount(3);
  await app.screenshot('cards-ready');

  const titles: string[] = [];
  const pictureCounts: number[] = [];
  const pictureDeadline = Date.now() + 300_000;
  const aiPictures = /^AI picture for shot [1-5]$/;
  for (let card = 1; card <= 3; card += 1) {
    await screen.getByTestId(`mira.today.page.${card}`).tap();
    await expect(text(screen, `${card} of 3`)).toBeVisible();
    const makeCard = screen.getByTestId(`mira.today.makeCard.${card}`);
    const cardView = screen.getByRole('scroll-view').filter({ has: makeCard }).last();
    const heading = cardView.getByRole('text', { visible: true }).first();
    await expect(heading).toBeVisible();
    const title = (await heading.textContent())?.trim() ?? '';
    expect(title.length).toBeGreaterThan(0);
    titles.push(title);
    const shots = await cardView.getByTestId(/^mira\.shot\.picture\.[1-5]$/).count();
    expect(shots).toBeGreaterThanOrEqual(3);
    const pictures = cardView.getByRole('image', aiPictures, { visible: true });
    if (Date.now() < pictureDeadline) {
      await expect(pictures).toHaveCount(shots, { timeout: pictureDeadline - Date.now() }).catch(async error => {
        if (!(error instanceof Error && 'code' in error && error.code === 'ASSERTION_FAILED')) throw error;
      });
    }
    const count = await pictures.count();
    pictureCounts.push(count);
    record({ scenario: 1, action: 'Today card pictures', card, title, pictures: count, shots,
      milliseconds: Date.now() - started });
    await app.screenshot(`card-${card}`);
  }

  const chosenIndex = pictureCounts[2] > 0 ? 2 : pictureCounts.findIndex(count => count > 0);
  expect(chosenIndex).toBeGreaterThanOrEqual(0);
  expect(pictureCounts.reduce((total, count) => total + count, 0)).toBeLessThanOrEqual(pictureLimit);
  const chosen = titles[chosenIndex];
  await screen.getByTestId(`mira.today.page.${chosenIndex + 1}`).tap();
  await tapVisibleControl(screen, screen.getByTestId(`mira.today.makeCard.${chosenIndex + 1}`));
  record({ scenario: 1, action: 'selected Today project', title: chosen, calls: 0 });
  await captureE1Plan(app, screen);
});

async function checkHomeInsights(app: App, screen: Screen) {
  await root(screen, 'Home');
  await app.screenshot('e1-live-home');
  const insights = screen.getByText("How you're doing", { exact: true });
  await scrollToControl(screen, insights, 'either', undefined, { timeout: 150_000 });
  await expect(insights).toBeVisible();
  for (const label of ['Followers', 'Reach', 'Saves']) {
    await expect(screen.getByText(label, { exact: true })).toBeAttached();
  }
  await app.screenshot('e1-live-home-insights');
}

test('Smoke checks Home insights', {
  timeout: 600_000, tags: ['@home', '@insights', '@phone-smoke', '@phone-only'],
}, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await checkHomeInsights(app, screen);
});

test('TF1 live Home shows insights, three unfinished Reels, See all and What worked in order', {
  tags: ['@home', '@tf1', '@core', '@phone-only'],
}, async ({ app, screen, device }) => {
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true, launchArguments: ['-MCO_QA_DISABLE_DAILY_NOTE', '1'],
  });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.isVisible()) {
    await verification.getByRole('button', 'Not Now', { exact: true }).tap();
  }
  await root(screen, 'Home');
  const progress = text(screen, "How you're doing");
  await expect(progress).toBeVisible();
  await app.screenshot('home-how-youre-doing');

  const inProgress = screen.getByTestId('mira.home.inProgress');
  const seeAll = screen.getByTestId('mira.home.seeAll');
  const whatWorked = text(screen, 'What worked');
  const sections = [
    { label: 'how-youre-doing', control: progress },
    { label: 'in-progress', control: inProgress },
    { label: 'see-all', control: seeAll },
    { label: 'what-worked', control: whatWorked },
  ];
  const ask = await screen.getByTestId('mira.ask.home', { visible: true }).boundingBox();
  const feed = await (await mobileScrollViews(screen)).filter({ has: progress }).boundingBox();
  if (!ask || !feed) throw new Error('The Home feed or Ask Mira bar has no bounds.');
  const top = feed.y;
  const bottom = Math.min(feed.y + feed.height, ask.y) - 20;
  const center = feed.x + feed.width / 2;
  const observed = new Set<string>();
  const titles = new Set<string>();
  const continueButton = screen.getByTestId('mira.today.continue');
  const cards = screen.getByRole('listitem').filter({ has: continueButton });

  for (let page = 0; page < 18 && !observed.has('what-worked'); page += 1) {
    for (const { label, control } of sections) {
      if (observed.has(label) || await control.count() !== 1) continue;
      const frame = await control.boundingBox();
      if (!frame || frame.y < top || frame.y + frame.height > bottom) continue;
      observed.add(label);
      if (label !== 'how-youre-doing') await app.screenshot('home-' + label);
    }
    for (const card of await cards.all()) {
      const frame = await card.getByTestId('mira.today.continue').boundingBox();
      if (!frame || frame.y + frame.height / 2 < top || frame.y + frame.height / 2 > bottom) continue;
      const title = await card.textContent();
      expect(title).toBeTruthy();
      titles.add(title!);
    }
    if (!observed.has('what-worked')) {
      const stride = (bottom - top) * 0.15;
      await screen.swipe({ from: { x: center, y: bottom }, to: { x: center, y: bottom - stride } });
    }
  }
  expect([...observed]).toEqual(sections.map(section => section.label));
  expect(titles.size).toBe(3);
});

async function captureE1Plan(app: App, screen: Screen) {
  const aiPictures = /^AI picture for shot [1-5]$/;
  const step = screen.getByTestId('mira.task.step');
  if (await approve(screen).count()) {
    await expect(step).toHaveText('2 / 6');
    await app.screenshot('e1-live-words');
    await tapVisibleControl(screen, approve(screen));
  }
  await expect(step).toHaveText('3 / 6');
  await fit(screen, screen.getByText('Your filming plan', { exact: true }));
  await app.screenshot('e1-live-shot-list-summary');
  const firstPicture = screen.getByRole('image', aiPictures).first();
  await fit(screen, firstPicture);
  await app.screenshot('e1-live-shot-list-picture');
  const shoot = screen.getByTestId('mira.shots.film');
  await fit(screen, shoot);
  await expect(shoot).toHaveAccessibleName("Got it, I'll go shoot");
  await app.screenshot('e1-live-shot-list-action');
}

test('2 Your words opens filming and reaches Done', { tags: ['@home', '@words', '@shots', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = todayTitle();
  await launch(app, screen, device);
  await root(screen, 'Home');
  const resume = screen.getByTestId('mira.today.continue');
  await fit(screen, resume);
  expect(await resume.textContent()).toContain(title);
  await tapVisibleControl(screen, resume);
  await fit(screen, approve(screen));
  await app.screenshot('words-gate');
  await tapVisibleControl(screen, approve(screen));
  const first = text(screen, /^Shot 1 of [1-9]\d*$/);
  await expect(first).toBeVisible();
  await app.screenshot('words-approved');
  const count = Number((await first.textContent())?.split(' ').at(-1));
  const mark = button(screen, 'Mark filmed');
  for (let shot = 1; shot <= count; shot += 1) {
    await fit(screen, text(screen, `Shot ${shot} of ${count}`), 'up');
    await tapVisibleControl(screen, mark);
    await expect(button(screen, 'Mark not filmed')).toBeVisible();
    if (shot < count) await tapVisibleControl(screen, button(screen, 'Next'));
  }
  await tapVisibleControl(screen, screen.getByTestId('mira.filming.finish'));
  await expect(text(screen, count === 1 ? '1 clip filmed' : `${count} clips filmed`)).toBeVisible();
  const showCaption = screen.getByTestId('mira.delivery.showCaption');
  await expect(showCaption).toHaveCount(1);
  await tapVisibleControl(screen, showCaption);
  await expect(screen.getByTestId('mira.done.copy')).toHaveCount(1);
  await app.screenshot('done');
});

test('3 S1 B1–B3 gate the shot list, open filming and Continue', { tags: ['@home', '@words', '@shots', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = todayTitle();
  await launch(app, screen, device);
  const currentShot = text(screen, /^Shot \d+ of \d+$/);
  if (await screen.getByTestId('mira.delivery.showCaption').isVisible()) await back(screen).tap();
  const homeCard = screen.getByRole('listitem').filter({ has: screen.getByText(title, { exact: true }) });
  const resume = homeCard.getByTestId('mira.today.continue');
  if (!await currentShot.isVisible()) {
    await root(screen, 'Home');
    await fit(screen, resume);
    await tapVisibleControl(screen, resume);
  }
  if (await approve(screen).count()) {
    await tapVisibleControl(screen, approve(screen));
  }
  await fit(screen, currentShot, 'up');
  const filming = button(screen, /^(Start|Continue) filming$/);
  await openProject(screen, title);
  if (await currentShot.isVisible()) await back(screen).tap();
  if (!await screen.getByRole('pop-up-button', 'Plan options', { exact: true }).count()
    && !await button(screen, 'Plan options').count()) await selectShots(screen);
  await menu(screen, 'Plan options');
  await button(screen, 'Undo last content change').tap();
  await root(screen, 'Home');
  await tapVisibleControl(screen, resume);
  await expect(approve(screen)).toBeVisible();
  await expect(button(screen, 'Mark filmed')).not.toBeVisible();
  await expect(text(screen, /^Shot \d+ of \d+$/)).not.toBeVisible();
  await app.screenshot('b2-filming-closed');

  await openProject(screen, title);
  if (await approve(screen).isVisible()) await back(screen).tap();
  await selectShots(screen);
  const shotGate = screen.getByTestId('mira.shots.approve');
  await fit(screen, shotGate, 'up');
  await expect(filming).not.toBeVisible();
  await app.screenshot('b1-shot-list-approval');
  await tapVisibleControl(screen, shotGate);
  await fit(screen, approve(screen));
  await root(screen, 'Home');
  await fit(screen, resume);
  await expect(text(screen, 'Approve your words')).toBeVisible();
  await expect(text(screen, 'Start filming')).not.toBeVisible();
  await app.screenshot('b3-continue-approval');
  await tapVisibleControl(screen, resume);
  await tapVisibleControl(screen, approve(screen));
  await expect(text(screen, /^Shot \d+ of \d+$/)).toBeVisible();
  await root(screen, 'Home');
  await fit(screen, resume);
  await expect(text(screen, 'Continue filming')).toBeVisible();
  await app.screenshot('b3-continue-filming');
});

test('4 Make it simpler returns one live revision', { tags: ['@home', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = todayTitle();
  await launch(app, screen, device);
  await openProject(screen, title);
  const simpler = screen.getByTestId('mira.words.simpler');
  const opening = screen.getByText('Your opening line', { exact: true });
  while (!await opening.count() && await back(screen).isVisible()) await back(screen).tap();
  if (!await opening.count()) {
    await openProject(screen, title);
    await selectShots(screen);
    const shotGate = screen.getByTestId('mira.shots.approve');
    if (!await shotGate.count()) {
      await menu(screen, 'Plan options');
      await button(screen, 'Undo last content change').tap();
    }
    await tapVisibleControl(screen, shotGate);
  }
  const proposal = screen.getByText("Mira's new version", { exact: true });
  const use = screen.getByTestId('mira.words.use');
  const requested = recorded().some(entry => entry.scenario === 4 && entry.action === 'Make it simpler' && entry.calls);
  const words = screen.getByRole('scroll-view', { visible: true }).first().getByRole('text');
  const wordsAfter = async (heading: string, count: number) => {
    const lines = await words.allTextContents();
    const index = lines.indexOf(heading);
    expect(index).toBeGreaterThanOrEqual(0);
    const copy = lines.slice(index + 1, index + 1 + count);
    expect(copy).toHaveLength(count);
    for (const line of copy) expect(line.trim().length).toBeGreaterThan(0);
    return copy;
  };
  await fit(screen, opening, 'up');
  if (!requested && await proposal.count()) {
    await tapVisibleControl(screen, use);
    await fit(screen, opening, 'up');
    await expect(proposal).toHaveCount(0);
  }
  const oldOpening = await wordsAfter('Your opening line', 1);
  const oldSpoken = await wordsAfter('What you say', 1);
  if (!requested) {
    await fit(screen, simpler);
    await request(4, 'Make it simpler', 1, () => tapVisibleControl(screen, simpler));
  }
  await fit(screen, opening, 'up');
  await waitForOutput(screen, proposal, 'Wait for the simpler live revision.');
  await fit(screen, proposal);
  const [newOpening, newSpoken] = await wordsAfter("Mira's new version", 2);
  expect([newOpening, newSpoken]).not.toEqual([...oldOpening, ...oldSpoken]);
  await app.screenshot('change-result');
  await tapVisibleControl(screen, use);
  await fit(screen, opening, 'up');
  await expect(proposal).toHaveCount(0);
  expect(await wordsAfter('Your opening line', 1)).toEqual([newOpening]);
  expect(await wordsAfter('What you say', 1)).toEqual([newSpoken]);
  record({ scenario: 4, action: 'simpler revision applied', title });
  await app.screenshot('change-applied');
});

async function startStepByStep(screen: Screen) {
  await root(screen, 'My Brand');
  await tab(screen, 'Profile');
  await tapVisibleControl(screen, screen.getByTestId('mira.profile.stepByStep'));
  await expect(text(screen, 'Choosing an idea')).toBeVisible();
}

async function closeWithDone(app: App, screen: Screen, field: Locator, value: string, label: string) {
  const keyboard = keyboardWindow(screen);
  await expect(keyboard).toBeVisible();
  await app.screenshot(`${label}-open`);
  await field.press('Enter');
  await expect(keyboard).not.toBeVisible();
  await expectFieldValue(field, value);
  await app.screenshot(`${label}-closed`);
}

test('5 Projects Plan step by step makes a live filming plan', { tags: ['@brand', '@words', '@shots', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  const field = screen.getByRole('textbox', 'Tell Mira', { exact: true });
  const prompt = 'At home, show the first step of making my morning chai.';
  const projectName = screen.getByRole('textbox', 'Project name', { exact: true });
  const generate = async (label: string, result: Locator, returnToProject = false) => {
    const action = button(screen, label);
    await fit(screen, action);
    await request(5, label, 1, () => tapVisibleControl(screen, action));
    if (returnToProject) await fit(screen, projectName, 'up');
    await waitForOutput(screen, result, `Wait for the result of ${label}.`, 150_000);
  };
  const moreIdeas = button(screen, 'More ideas');
  const history = recorded().filter(entry => entry.scenario === 5);
  const alreadyRequested = (action: string) => history.some(entry => entry.action === action && entry.calls);
  const selectedTitle = history.findLast(entry => entry.action === 'selected step-by-step project')?.title;
  if (selectedTitle) {
    await openProject(screen, selectedTitle);
  } else if (alreadyRequested('Show three ideas')) {
    await fit(screen, field, 'up');
    await expectFieldValue(field, prompt);
    await fit(screen, moreIdeas);
  } else {
    await startStepByStep(screen);
    await fit(screen, field);
    await field.fill(prompt);
    await closeWithDone(app, screen, field, prompt, 'step-by-step-tell-mira-keyboard');
    const initialTitle = await fieldValue(projectName);
    await projectName.tap();
    const keyboard = keyboardWindow(screen);
    await expect(keyboard).toBeVisible();
    await app.screenshot('step-by-step-project-name-keyboard-open');
    const heading = text(screen, 'What do you have time for?');
    await expect(heading).toBeVisible();
    await heading.tap();
    await expect(keyboard).not.toBeVisible();
    await expectFieldValue(projectName, initialTitle);
    await app.screenshot('step-by-step-project-name-keyboard-closed');
    await generate('Show three ideas', moreIdeas);
  }
  if (!selectedTitle) {
    const pick = button(screen, 'Use this idea').first();
    await fit(screen, pick);
    await app.screenshot('step-by-step-live-idea');
    await tapVisibleControl(screen, pick);
  }
  await fit(screen, projectName, 'up');
  const title = await fieldValue(projectName);
  expect(title.trim().length).toBeGreaterThan(0);
  expect(title).not.toBe('Untitled Reel');
  if (selectedTitle) expect(title).toBe(selectedTitle);
  else record({ scenario: 5, action: 'selected step-by-step project', title });
  const script = screen.getByRole('textbox', 'Hook · spoken opening', { exact: true });
  if (alreadyRequested('Draft hook, script and caption')) {
    if (!await script.count()) {
      const recheck = button(screen, 'Check again');
      await fit(screen, recheck);
      record({ scenario: 5, action: 'Recheck the saved script job', calls: 0 });
      await tapVisibleControl(screen, recheck);
      await waitForOutput(screen, script, 'Wait for the saved script job.', 150_000);
      await app.screenshot('step-by-step-saved-script-recovered');
    }
  } else {
    await generate('Draft hook, script and caption', script);
  }
  const shots = screen.getByText('Your filming plan', { exact: true });
  await generate('Make shot list', shots, true);
  await fit(screen, shots, 'up');
  await expect(screen.getByText(/^About \d+ seconds edited · [1-9]\d* shots?$/)).toHaveCount(1);
  await app.screenshot('step-by-step-filming-plan');
  await launch(app, screen, device);
  await fit(screen, shots, 'up');
  const lastDetail = screen.getByText('More filming details', { exact: true }).last();
  await fit(screen, lastDetail);
  const detailBox = await lastDetail.boundingBox();
  const viewport = (await mobileScrollViews(screen)).first();
  const viewportBox = await viewport.boundingBox();
  expect(detailBox.y + detailBox.height).toBeLessThanOrEqual(viewportBox.y + viewportBox.height);
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  await app.screenshot('step-by-step-first-shot-after-relaunch');
  await fit(screen, projectName, 'up');
  await expectFieldValue(projectName, title);
});

test('Profile can leave the keyboard and switch tabs without editing the saved name', { tags: ['@consent', '@phone-smoke', '@phone-only'] }, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await root(screen, 'Home');
  await tab(screen, 'Profile');
  const field = screen.getByRole('textbox', 'Your name', { exact: true });
  await fit(screen, field);
  const value = await fieldValue(field);
  await field.tap();
  await closeWithDone(app, screen, field, value, 'profile-name-keyboard');
  await tab(screen, 'Home');
  await tab(screen, 'Profile');
  await scrollToControl(screen, field, 'either');
  await expectFieldValue(field, value);
});

test('Keyboard manual idea closes with Done and keeps the title', { tags: ['@brand', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await startStepByStep(screen);
  await tapVisibleControl(screen, button(screen, 'Add my own idea'));
  const field = screen.getByRole('textbox', 'Idea title', { exact: true });
  const title = 'Morning chai';
  await field.fill(title);
  await closeWithDone(app, screen, field, title, 'manual-idea-keyboard');
  await fit(screen, button(screen, 'Use my idea'));
  await button(screen, 'Cancel').tap();
});

test('6 Profile changes Look from Dark to Light and shows Problem reports', { tags: ['@consent', '@phone-only'] }, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await root(screen, 'Home');
  await tab(screen, 'Profile');
  const look = screen.getByTestId('mira.profile.look');
  await expect(look).toBeVisible();
  for (const appearance of ['Dark', 'Light']) {
    const choice = look.getByRole('button', appearance, { exact: true });
    await choice.tap();
    await expect(choice).toBeSelected();
    await app.screenshot(`look-${appearance.toLowerCase()}`);
  }
  const reports = screen.getByTestId('mira.profile.problemReports');
  const reportTitle = reports.getByText('Problem reports', { exact: true });
  await fit(screen, reportTitle);
  await app.screenshot('problem-reports');
});


test('S2 saved live plan scrolls the final shot fully into view', { tags: ['@brand', '@shots', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = recorded().findLast(entry => entry.action === 'selected step-by-step project')?.title;
  test.skip(!title, 'The live step-by-step project is required.');
  await launch(app, screen, device);
  await root(screen, 'My Brand');
  await openMiraReelsList(screen);
  const savedPlan = miraReelRows(screen).filter({ hasText: title! });
  await tapVisibleControl(screen, savedPlan);
  if (await text(screen, /^Shot \d+ of \d+$/).isVisible()) await back(screen).tap();
  await selectShots(screen);
  const summary = screen.getByText(/^About \d+ seconds edited · [1-9]\d* shots?$/);
  await fit(screen, summary, 'up');
  const shotCount = (await summary.textContent()).match(/ · (\d+) shots?$/)?.[1];
  expect(shotCount).toBeTruthy();
  await fit(screen, screen.getByText(`Shot ${shotCount}`, { exact: true }));

  const list = screen.getByRole('scroll-view', { visible: true }).first();
  const listBox = await list.boundingBox();
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  const swipe = () => swipeMobileControl(list, 'down');
  for (let step = 0; step < 4; step += 1) await swipe();
  const detail = screen.getByText('More filming details', { exact: true, visible: true }).last();
  await expect(detail).toBeVisible();
  const bottom = async () => {
    const box = await detail.boundingBox();
    return box!.y + box!.height;
  };
  const settledBottom = await bottom();
  await swipe();
  await expect.poll(bottom).toBeCloseTo(settledBottom, 0);
  expect(settledBottom).toBeLessThanOrEqual(listBox.y + listBox.height);
  await app.screenshot('final-shot-fully-visible');

  await launch(app, screen, device);
  const start = button(screen, /^(Start|Continue) filming$/);
  await fit(screen, start, 'up');
  await tapVisibleControl(screen, start);
  const currentShot = text(screen, new RegExp(`^Shot \\d+ of ${shotCount}$`));
  await expect(currentShot).toBeVisible();
  const filming = text(screen, (await currentShot.textContent())!);
  await expect(filming).toBeVisible();
  await launch(app, screen, device);
  await expect(filming).toBeVisible();
  const footer = text(screen, 'Mira does not record or analyse footage. Filmed is progress you report yourself.');
  await fit(screen, footer);
  const footerBox = await footer.boundingBox();
  const filmingListBox = await (await mobileScrollViews(screen)).first().boundingBox();
  expect(footerBox.y + footerBox.height).toBeLessThanOrEqual(filmingListBox.y + filmingListBox.height);
  await expect(screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true })).toHaveCount(0);
  await app.screenshot('filming-bottom-after-relaunch');
});

test('S2 All Reels scrolls its final row fully into view', { tags: ['@brand', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await root(screen, 'My Brand');
  await openMiraReelsList(screen);
  const list = (await mobileScrollViews(screen)).first();
  const listBox = await list.boundingBox();
  const swipe = () => swipeMobileControl(list, 'down');
  const lastDelete = screen.getByRole('button', 'Delete', { exact: true, visible: true }).last();
  const rowPosition = async () => {
    const box = await lastDelete.boundingBox();
    return box!.y + box!.height;
  };
  for (let step = 0; step < 16; step += 1) await swipe();
  const settledPosition = await rowPosition();
  await swipe();
  await expect.poll(rowPosition).toBeCloseTo(settledPosition, 0);
  expect(settledPosition).toBeLessThanOrEqual(listBox.y + listBox.height);
  await app.screenshot('all-reels-final-row');
});

test('Astra live smoke opens filming from approved Today words within three requests', { tags: ['@home', '@words', '@shots', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  expect(process.env.MIRA_E2E_LIVE_REQUEST_LIMIT).toBe('3');
  await launch(app, screen, device);
  await root(screen, 'Home');
  await openLegacyIdeas(screen);
  const prompt = screen.getByTestId('mira.today.request');
  await prompt.fill('At the gym, sled push');
  await closeKeyboard(screen, prompt);
  const make = screen.getByTestId('mira.today.make');
  await request(28, 'Make one Today batch', 3, () => make.tap());
  await expect(screen.getByRole('button', /^Idea [1-3] of 3, ready$/).first()).toBeVisible({ timeout });
  let card = 0;
  for (const index of [1, 2, 3]) {
    const ready = button(screen, `Idea ${index} of 3, ready`);
    if (!await ready.count()) continue;
    await ready.tap();
    card = index;
    break;
  }
  expect(card).toBeGreaterThan(0);
  await app.screenshot('live-today-card');
  await tapVisibleControl(screen, screen.getByTestId(`mira.today.makeCard.${card}`));
  await expect(text(screen, 'What you say')).toBeVisible();
  await app.screenshot('live-your-words');
  await tapVisibleControl(screen, approve(screen));
  const shoot = screen.getByTestId('mira.shots.film');
  await expect(shoot).toBeAttached({ timeout: 45_000 });
  await tapVisibleControl(screen, shoot);
  await expect(text(screen, /^Shot 1 of [3-5]$/)).toBeVisible({ timeout: 45_000 });
  await expect(text(screen, 'Mira needs to update the shots')).not.toBeAttached();
  await app.screenshot('live-approved-shots-filming');
});

const e2Limits = { brandDoc: 2, pickIdea: 4, otherText: 4 };
type E2Operation = keyof typeof e2Limits;
type E2Reservation = { operation: E2Operation; action: string; count: number };

async function reserveE2(operation: E2Operation, action: string, count: number, run: () => Promise<void>) {
  const path = resolve(evidence, 'e2-reservations.jsonl');
  let reservations: E2Reservation[] = [];
  try {
    reservations = readFileSync(path, 'utf8').trim().split('\n').filter(Boolean).map(line => JSON.parse(line));
  } catch (error) {
    if (!(error instanceof Error && 'code' in error && error.code === 'ENOENT')) throw error;
  }
  expect(reservations.filter(entry => entry.action === action)).toHaveLength(0);
  const reserved = reservations.filter(entry => entry.operation === operation).reduce((sum, entry) => sum + entry.count, 0);
  expect(reserved + count).toBeLessThanOrEqual(e2Limits[operation]);
  mkdirSync(evidence, { recursive: true });
  appendFileSync(path, `${JSON.stringify({ at: new Date().toISOString(), operation, action, count })}\n`, { mode: 0o600 });
  await request(2, action, count, run);
}

test('E2 live interview, brand doc, two picks and the chosen shot pictures', {
  tags: ['@brand', '@home', '@consent', '@reel', '@words', '@shots', '@d2', '@phone-only'],
}, async ({ app, screen, device }) => {
  test.skip(!fitsPictureBudget(1), pictureLimitReason);
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true, launchArguments: [...launchArguments, '-MCO_QA_INSTAGRAM_RESULTS', 'not-now'],
  });
  await waitForNavigation(screen);
  await root(screen, 'My Brand');
  const start = screen.getByTestId('mira.brand.start');
  await expect(start).toBeVisible();
  await start.tap();
  await expect(screen.getByTestId('mira.instagramResults.question')).not.toBeAttached();
  await answerBrandInterview(app, screen, next =>
    reserveE2('brandDoc', 'Submit the brand interview', 1, () => tapVisibleControl(screen, next)));
  await expect(screen.getByTestId('mira.brand.pillars.1')).toBeVisible({ timeout });
  await app.screenshot('e2-live-brand-doc-review');
  await tapVisibleControl(screen, screen.getByTestId('mira.brand.confirm'));
  await expect(button(screen, 'Edit my brand doc')).toBeAttached();
  await app.screenshot('e2-live-brand-doc-confirmed');

  await root(screen, 'Home');
  const prompt = screen.getByTestId('mira.ask.home', { visible: true });
  const value = 'At the gym after warm-up, 10 minutes to film HYROX sled push practice';
  await prompt.fill(value);
  await closeKeyboard(screen, prompt);
  await expectFieldValue(prompt, value);
  const send = screen.getByRole('button', 'Send to Mira', { exact: true, visible: true });
  await reserveE2('pickIdea', 'Ask Home for one idea', 1, () => tapVisibleControl(screen, send));
  const title = screen.getByTestId('mira.pick.title');
  const reason = screen.getByTestId('mira.pick.reason');
  const make = screen.getByTestId('mira.pick.make');
  await expect(make).toBeAttached({ timeout });
  await expect(reason).toHaveText(/\S/);
  const first = await title.textContent();
  await app.screenshot('e2-live-first-pick');

  await prompt.fill('Show another idea');
  await closeKeyboard(screen, prompt);
  await expectFieldValue(prompt, 'Show another idea');
  await expect(send).toHaveCount(1);
  await reserveE2('pickIdea', 'Show another idea once', 1, () => tapVisibleControl(screen, send));
  await expect(make).toBeAttached({ timeout });
  await expect(title).not.toHaveText(first ?? '');
  await expect(reason).toHaveText(/\S/);
  await app.screenshot('e2-live-another-idea');

  reservePictures(2, 'Make the second pick', 1);
  await tapVisibleControl(screen, screen.getByTestId('mira.pick.make'));
  await openPickedShotList(app, screen);
  await scrollToControl(screen, screen.getByTestId('mira.shot.picture.1'));
  const firstPicture = screen.getByRole('image', 'AI picture for shot 1', { exact: true, visible: true });
  await expect(firstPicture).toBeVisible({ timeout });
  const visiblePictures: number[] = [1];
  await app.screenshot('e2-live-picked-shot-list-pictures');
  for (let shot = 2; shot <= 5; shot += 1) {
    const row = screen.getByTestId(`mira.shot.picture.${shot}`);
    if (!await row.count()) break;
    await scrollToControl(screen, row);
    const preview = screen.getByRole('image', `AI picture for shot ${shot}`, { exact: true, visible: true });
    if (await preview.isVisible()) {
      visiblePictures.push(shot);
      await app.screenshot(`e2-live-pick-shot-${shot}`);
    }
  }
  appendFileSync(resolve(evidence, 'e2-observations.jsonl'), `${JSON.stringify({
    at: new Date().toISOString(), brandDocRequests: 1, pickIdeaRequests: 2, otherTextRequests: 0, visiblePictures,
  })}\n`, { mode: 0o600 });
});

const e3DealLink = (screen: Screen) => button(screen, 'Open deal for Peak Sip');

async function e3Request(operation: 'dealBrief' | 'pickIdea', tap: () => Promise<void>) {
  const cap = operation === 'dealBrief' ? 3 : 2;
  const spent = recorded().filter(entry => entry.action === operation)
    .reduce((total, entry) => total + (entry.calls ?? 0), 0);
  expect(spent + 1).toBeLessThanOrEqual(cap);
  await request(operation === 'dealBrief' ? 31 : 32, operation, 1, tap);
}

test('E3 live brief reads, confirms and opens the deal from Home', {
  tags: ['@deals', '@home', '@phone-only'],
}, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_E3_LIVE !== '1', 'Enable only after the Keep checks and signed install.');
  await launch(app, screen, device);
  const draft = screen.getByRole('textbox', 'Brand brief', { exact: true });
  if (!await draft.count()) await root(screen, 'My Brand');

  const review = button(screen, 'Looks right');
  if (!await e3DealLink(screen).count()) {
    if (!await draft.count()) {
      const editor = screen.getByTestId('mira.deals.compose');
      await tapVisibleControl(screen, editor);
    }
    if (!await review.count()) {
      const reconnect = button(screen, 'Reconnect');
      if (await reconnect.count()) {
        expect(recorded().some(entry => entry.action === 'dealBrief')).toBe(true);
        await tapVisibleControl(screen, reconnect);
      } else {
        const current = (await draft.inputValue()) ?? '';
        expect(current === '' || current === e3Brief).toBe(true);
        if (current !== e3Brief) {
          await device.setClipboard(e3Brief);
          await tapVisibleControl(screen, screen.getByTestId('mira.deals.paste'));
        }
        await expectFieldValue(draft, e3Brief);
        await app.screenshot('e3-live-pasted');
        const read = screen.getByRole('button', 'Read this brief', { exact: true, visible: true });
        await e3Request('dealBrief', () => tapVisibleControl(screen, read));
      }
      await expect(review).toBeAttached({ timeout });
    }
  }
  if (await review.count()) {
    await expect(screen.getByText('₹25,000 + GST', { exact: true })).toBeAttached();
    await expect(screen.getByText('Due 8 December 2026.', { exact: true })).toBeAttached();
    for (const excerpt of e3Deliverables) {
      await expect(screen.getByText(excerpt, { exact: true })).toBeAttached();
    }
    await app.screenshot('e3-live-deal-review');
    await fit(screen, screen.getByText('Check with the brand', { exact: true }));
    await app.screenshot('e3-live-unresolved');
    await tapVisibleControl(screen, review);
    await expect(screen.getByText('Peak Sip', { exact: true })).toBeVisible();
    await app.screenshot('e3-live-confirmed');
    await button(screen, 'Close').tap();
  }
  await root(screen, 'Home');
  await fit(screen, e3DealLink(screen));
  await expect(text(screen, '₹25,000 + GST')).toHaveCount(1);
  await expect(text(screen, 'Due 8 December 2026.')).toHaveCount(1);
  await app.screenshot('e3-live-home-deal');
  await tapVisibleControl(screen, e3DealLink(screen));
  await expect(button(screen, 'Mark as posted')).toBeAttached();
});

test('E3 live pick uses the active reviewed deal after E2 integration', {
  tags: ['@deals', '@home', '@reel', '@words', '@shots', '@d2', '@phone-only'],
}, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_E3_LIVE !== '1' || process.env.MIRA_E2E_E3_PICK_READY !== '1',
    'Enable only after E2 sends the active deal checklist in pickIdea.');
  test.skip(!fitsPictureBudget(1), pictureLimitReason);
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true, launchArguments: [...launchArguments, '-MCO_QA_INSTAGRAM_RESULTS', 'not-now'],
  });
  await waitForNavigation(screen);
  await root(screen, 'Home');
  await expect(e3DealLink(screen)).toBeAttached();
  const bar = screen.getByTestId('mira.ask.home', { visible: true });
  const value = 'Make an idea I can film at home for my latest deal.';
  await bar.fill(value);
  await closeKeyboard(screen, bar);
  await expectFieldValue(bar, value);
  const send = screen.getByRole('button', 'Send to Mira', { exact: true, visible: true });
  await reserveE2('pickIdea', 'Ask Home for a pick with the active deal', 1, () =>
    tapVisibleControl(screen, send));
  await expect(text(screen, 'My pick for you')).toBeVisible({ timeout });
  await expect(e3DealLink(screen)).toBeAttached();
  await app.screenshot('e3-live-pick');
  reservePictures(32, 'Make the active deal pick', 1);
  await tapVisibleControl(screen, screen.getByTestId('mira.pick.make'));
  await openPickedShotList(app, screen);
  await expect(screen.getByText('Brand requirements included in the plan', { exact: true })).toBeAttached();
  const code = screen.getByText('SIP20', { exact: true });
  await expect(code).toBeAttached({ timeout: 45_000 });
  await fit(screen, code);
  await app.screenshot('e3-live-pick-deal-code');
});

const e4TestID = (screen: Screen, control: string) => screen.getByTestId(`mira.delivery.${control}`);
const e4OperationCaps = { briefCheck: 2, brandNote: 2, pickIdea: 2 } as const;

async function e4Request(operation: keyof typeof e4OperationCaps, scenario: number, tap: () => Promise<void>) {
  const prior = recorded();
  expect(prior.filter(entry => entry.action === operation && entry.calls)
    .reduce((sum, entry) => sum + (entry.calls ?? 0), 0)).toBeLessThan(e4OperationCaps[operation]);
  await request(scenario, operation, 1, tap);
}

test('E4 live checks the reviewed brief against an existing joined Reel', { tags: ['@deals', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = process.env.MIRA_E2E_E4_REVIEW_REEL;
  test.skip(process.env.MIRA_E2E_E4_LIVE !== '1' || !title,
    'Set the title of a real linked Reel with an export and no brief check yet.');
  await launch(app, screen, device);
  await openProject(screen, title!);
  const check = e4TestID(screen, 'brief');
  await expect(check).toHaveText('Check the brief');
  await e4Request('briefCheck', 41, () => tapVisibleControl(screen, check));
  const statuses = screen.getByTestId(/^mira\.delivery\.check\./);
  await expect(statuses.first()).toBeAttached({ timeout });
  expect((await statuses.allTextContents()).every(status => ['Met', 'Missing', 'Can fix'].includes(status))).toBe(true);
  await fit(screen, statuses.first());
  await app.screenshot('e4-live-brief-checked');
});

test('E4 live drafts a WhatsApp note for an already posted deal Reel', { tags: ['@deals', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  const title = process.env.MIRA_E2E_E4_POSTED_REEL;
  test.skip(process.env.MIRA_E2E_E4_LIVE !== '1' || !title,
    'Set the title of a real Reel that Bobby already posted and confirmed in Mira.');
  await launch(app, screen, device);
  await openProject(screen, title!);
  const note = e4TestID(screen, 'note');
  await expect(note).toHaveText('Write the WhatsApp note');
  await e4Request('brandNote', 42, () => tapVisibleControl(screen, note));
  const draft = e4TestID(screen, 'whatsapp.note');
  await expect(draft).toBeAttached({ timeout });
  expect((await draft.textContent())?.trim().length).toBeGreaterThan(0);
  await fit(screen, draft);
  await app.screenshot('e4-live-whatsapp-draft');
  await expect(e4TestID(screen, 'sent')).toHaveCount(0);
});

test('E4 live picks an idea for an open deal within the request cap', { tags: ['@home', '@deals', '@reel', '@phone-only'] }, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_E4_LIVE !== '1' || process.env.MIRA_E2E_E4_PICK_READY !== '1',
    'Enable after the Keep checks, with a confirmed open deal and the Instagram data choice already reviewed.');
  await launch(app, screen, device);
  await root(screen, 'Home');
  await expect(screen.getByRole('button', /^Open deal for /).first()).toBeAttached();
  const bar = screen.getByTestId('mira.ask.home', { visible: true });
  const requestText = 'Suggest a Reel I can film at home for my latest deal.';
  await bar.fill(requestText);
  await expectFieldValue(bar, requestText);
  await e4Request('pickIdea', 43, () => tapVisibleControl(screen, button(screen, 'Send to Mira')));
  await expect(text(screen, 'My pick for you')).toBeVisible({ timeout });
  const reason = screen.getByTestId('mira.pick.reason');
  await expect(reason).toBeAttached();
  await app.screenshot('e4-live-deal-pick');
});

const e5LedgerPath = resolve(evidence, 'e5-live-requests.jsonl');

function recordE5(action: string) {
  mkdirSync(evidence, { recursive: true });
  appendFileSync(e5LedgerPath, `${JSON.stringify({ scenario: 5, action, at: new Date().toISOString() })}\n`, { mode: 0o600 });
}

function reserveE5(action: 'dailyNote open' | 'dailyNote reentry' | 'possible pickIdea') {
  const prior = recorded(e5LedgerPath);
  const noteOpens = prior.filter(entry => entry.action.startsWith('dailyNote '));
  if (action.startsWith('dailyNote ')) {
    expect(noteOpens.length).toBeLessThan(2);
    expect(noteOpens.every(entry => entry.at?.slice(0, 10) === new Date().toISOString().slice(0, 10))).toBe(true);
  } else {
    expect(prior.filter(entry => entry.action === action).length).toBeLessThan(2);
  }
  recordE5(action);
}

test('E5 live Home reads Instagram, reuses the daily note and follows its one action', { tags: ['@home', '@insights', '@phone-only'] }, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_E5_LIVE !== '1', 'Enable only for the E5 phone journey after the Keep checks.');
  reserveE5('dailyNote open');
  await device.openApp('com.prateekranka.creatorcontenthelper', { relaunch: true, launchArguments: e5LaunchArguments });
  await waitForNavigation(screen);
  await root(screen, 'Home');
  const insights = text(screen, "How you're doing");
  await fit(screen, insights);
  await expect(screen.getByText(/^Followers(?:,|$)/).first()).toBeAttached({ timeout: 45_000 });
  await expect(screen.getByText(/^[\d,]+$/).first()).toBeAttached();
  await expect(text(screen, 'Sample data')).not.toBeAttached();
  await app.screenshot('e5-live-how-youre-doing');

  const note = screen.getByTestId('mira.home.dailyNote.text');
  const action = screen.getByTestId('mira.home.dailyNote.action');
  await expect(note).toBeAttached({ timeout: 120_000 });
  await fit(screen, note, 'up');
  const sentence = await note.textContent();
  expect(sentence?.trim()).toBeTruthy();
  expect(await action.count()).toBeLessThanOrEqual(1);
  await app.screenshot('e5-live-mira-noticed');

  reserveE5('dailyNote reentry');
  await root(screen, 'My Brand');
  await root(screen, 'Home');
  await expect(note).toHaveText(sentence!);
  await fit(screen, note, 'up');
  await app.screenshot('e5-live-mira-noticed-reused');
  recordE5('same note observed after Home reentry');
  if (!await action.count()) {
    recordE5('note has no current action; zero picks');
    return;
  }

  reserveE5('possible pickIdea');
  await scrollToControl(screen, action, 'up');
  await action.tap();
  const make = screen.getByTestId('mira.pick.make');
  const deal = button(screen, 'Close');
  await expect.poll(async () => {
    if (await make.count()) return 'pick';
    if (await deal.isVisible()) return 'deal';
    if (await back(screen).isVisible()) return 'reel';
    return 'waiting';
  }, { timeout, interval: 2_000 }).not.toBe('waiting');
  const result = await make.count() ? 'pickIdea result observed' : await deal.isVisible() ? 'deal opened; zero picks' : 'Reel opened; zero picks';
  recordE5(result);
  await app.screenshot('e5-live-mira-noticed-action');
});

test('Smoke Keep preserves AI permission and the connected Instagram account', {
  tags: ['@consent', '@insights', '@phone-smoke', '@phone-only'],
}, async ({ app, screen, device }) => {
  await device.openApp('com.prateekranka.creatorcontenthelper', { relaunch: true, launchArguments });
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.count()) await verification.getByRole('button', 'Not Now', { exact: true }).tap();
  await waitForNavigation(screen);
  await root(screen, 'Home');
  await tab(screen, 'Profile');
  const status = screen.getByText(/^(Allowed|Not decided yet|Not allowed yet|Review needed|Connect account)$/);
  await scrollToControl(screen, status);
  await expect(screen.getByText('Allowed', { exact: true, visible: true })).toHaveCount(1);
  await app.screenshot('profile-ai-permission');
  const insights = screen.getByTestId('mira.profile.insights');
  await scrollToControl(screen, insights, 'up');
  await insights.tap();
  const handle = screen.getByText(/^@prateekranka\b/);
  await expect(handle).toBeVisible({ timeout: 30_000 });
  const followers = screen.getByText(/^Followers(?:,|$)/).first();
  await scrollToControl(screen, followers, 'up');
  await expect(followers).toBeVisible();
  if (!/\d/.test((await followers.textContent()) ?? '')) {
    await expect(screen.getByText(/^\d[\d,.]*[KMB]?$/).first()).toBeVisible();
  }
  await app.screenshot('instagram-live-numbers');
  await scrollToControl(screen, handle, 'either');
  await app.screenshot('instagram-connected-prateekranka');
  await expect(screen.getByText('Sample data', { exact: true })).not.toBeVisible();
});

test('Smoke opens and cancels the share sheet for a saved Reel', {
  tags: ['@brand', '@reel', '@phone-smoke', '@phone-only'],
}, async ({ app, screen, device }) => {
  await launch(app, screen, device);
  await root(screen, 'My Brand');
  await openMiraReelsList(screen);
  const title = process.env.MIRA_E2E_PHONE_REEL?.trim();
  const rows = miraReelRows(screen);
  const plans = rows.filter({ hasText: /Planning shots · Make your shot list|Ready to film · Review your filming plan/ });
  const reel = title ? rows.filter({ hasText: title }) : plans.first();
  await scrollToControl(screen, reel);
  await expect(reel).toHaveCount(1);
  await expect(reel).toBeVisible();
  await reel.tap();
  const share = button(screen, 'Share current plan');
  const options = screen.getByRole('pop-up-button', 'Plan options', { exact: true });
  if (await options.count() || await button(screen, 'Plan options').count()) {
    await menu(screen, 'Plan options');
    await tapMenuItem(screen, 'Share current plan');
  } else {
    await scrollToControl(screen, share, 'either');
    await expect(share).toHaveCount(1);
    await share.tap();
  }
  const sheet = screen.getByTestId('ShareSheet.RemoteContainerView');
  await expect(sheet).toHaveCount(1);
  await expect(sheet.getByRole('listitem', 'Copy', { exact: true })).toHaveCount(1);
  await app.screenshot('share-sheet-open');
  await dismissPopover(screen, sheet);
  await expect(text(screen, 'Your Reel')).toBeVisible();
  await app.screenshot('share-sheet-cancelled');
});

test('Smoke opens and cancels Photos and joins sample clips in the E4 fixture', {
  tags: ['@reel', '@shots', '@phone-smoke', '@phone-only'],
}, async ({ app, screen, device }) => {
  test.skip(process.env.MIRA_E2E_PHONE_E4 !== '1', 'This branch has no E4 clip screen.');
  const session = process.env.MIRA_E2E_FIXTURE_SESSION;
  expect(session).toMatch(/^mira-t2-phone-/);
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true,
    launchArguments: ['-AppleLanguages', '(en)', '-AppleLocale', 'en_US', '-MCO_APPEARANCE', 'light',
      '-MCO_FORCE_FIXTURE_UI', '1', '-MCO_QA_SESSION', session!, '-MCO_QA_E4', '1'],
  });
  await expect(await miraTabControl(screen, 'Profile')).toBeVisible({ timeout: 45_000 });
  await tapVisibleControl(screen, screen.getByTestId('mira.today.continue'));
  const add = screen.getByTestId('mira.delivery.add');
  await tapVisibleControl(screen, add);
  const cancel = button(screen, 'Cancel');
  await expect(cancel).toBeVisible();
  await cancel.tap();
  await expect(add).toBeVisible();
  await tapVisibleControl(screen, screen.getByTestId('mira.delivery.fixtures'));
  const join = screen.getByTestId('mira.delivery.join');
  await expect(join).toBeEnabled({ timeout: 45_000 });
  await tapVisibleControl(screen, join);
  await expect(screen.getByTestId('mira.delivery.player')).toBeVisible({ timeout: 120_000 });
  await app.screenshot('joined-sample-reel');
  await button(screen, 'Close').tap();
});

test('Ghost Reel plays a live Home pick before making a Reel', {
  tags: ['@ghost', '@phone-only'],
}, async ({ app, screen, device }) => {
  const requestText = process.env.MIRA_E2E_GHOST_LIVE_PROMPT?.trim();
  test.skip(!requestText, 'Set the approved live phone prompt for this scenario.');
  const textLimit = Number(process.env.MIRA_E2E_LIVE_REQUEST_LIMIT);
  const pictureLimit = Number(process.env.MIRA_E2E_LIVE_PICTURE_LIMIT);
  if (process.env.MIRA_E2E_GHOST_LIVE_BOUND !== '3:0' || !process.env.MIRA_E2E_LIVE_LEDGER_DIR
      || !Number.isInteger(textLimit) || textLimit > 18 || !Number.isInteger(pictureLimit) || pictureLimit > 30) {
    throw new Error('Verify the deployed Home pick bound and set the round ledger before dispatch.');
  }
  await device.openApp('com.prateekranka.creatorcontenthelper', {
    relaunch: true, launchArguments: [...launchArguments, '-MCO_QA_INSTAGRAM_RESULTS', 'not-now'],
  });
  await waitForMobileApp(screen);
  const verification = await dialogByText(screen, /Apple.Account Verification/);
  if (await verification.count()) await verification.getByRole('button', 'Not Now', { exact: true }).tap();
  await root(screen, 'Home');
  const ready = screen.getByTestId('mira.pick.make');
  await expect(ready).toHaveCount(0);
  const ask = screen.getByTestId('mira.ask.home', { visible: true });
  const usingAsk = await ask.count() === 1;
  const field = usingAsk ? ask : screen.getByTestId('mira.today.request', { visible: true });
  const send = usingAsk ? button(screen, 'Send to Mira') : screen.getByTestId('mira.today.make');
  await expect(field).toHaveCount(1);
  await field.fill(requestText!);
  await expectFieldValue(field, requestText!);
  await closeKeyboard(screen, field);
  await expect(send).toHaveCount(1);
  await expect(send).toBeVisible();
  await expect(send).toBeEnabled();

  const entries = recorded();
  expect(entries.reduce((sum, entry) => sum + (entry.calls ?? 0), 0) + 3).toBeLessThanOrEqual(textLimit);
  expect(entries.reduce((sum, entry) => sum + (entry.pictureSlots ?? 0), 0)).toBeLessThanOrEqual(pictureLimit);
  const log = (event: object) => appendFileSync(ledgerPath,
    `${JSON.stringify({ at: new Date().toISOString(), ...event })}\n`, { mode: 0o600 });
  log({ action: 'reserve', request: requestText, operation: 'pickIdea', calls: 3, pictureSlots: 0 });
  await send.tap();
  log({ action: 'tap returned' });
  await waitForOutput(screen, ready, 'The live Home pick must reach its ready card.');
  log({ action: 'ready' });

  const play = button(screen, 'Play Reel preview');
  await expect(play).toHaveCount(1);
  if (!await play.isVisible()) await scrollToControl(screen, play, 'either');
  await expect(play).toBeVisible();
  await app.screenshot('ghost-live-home-drawing');
  await play.tap();
  const player = screen.getByTestId('mira.ghost.player.title');
  await expect(player).toBeVisible();
  const frame = screen.getByTestId(/^mira\.ghost\.player\.frame\.\d+$/, { visible: true });
  await expect(frame).toHaveAccessibleName(/^Drawn frame for shot \d+$/);
  await app.screenshot('ghost-live-player-drawing');
  const close = screen.getByTestId('mira.ghost.player.close');
  await expect(close).toHaveCount(1);
  await close.tap();
  await expect(player).not.toBeVisible();
  await expect(ready).toHaveCount(1);
});
