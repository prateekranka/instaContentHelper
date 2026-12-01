import { test } from '@e2e-dev/mobile';
import { expect } from 'e2e';
import { miraAIPermission, switchMiraTab } from './mira-e2-support';
import { scrollToControl, tapVisibleControl } from './mobile-support';

test('One live Make today’s Reel request returns three cards', { tags: ['@home', '@d2', '@shots', '@phone-only'] }, async ({ app, screen, device }) => {
  if (process.env.MIRA_E2E_INSTALL === '1') await device.installApp();
  await app.open();

  const signIn = screen.getByTestId('sign-in.welcome');
  if (await signIn.isVisible()) {
    await app.screenshot('live-needs-sign-in');
    test.skip('live: needs Bobby to sign in');
  }

  await switchMiraTab(screen, 'Profile');

  const connected = miraAIPermission(screen);
  const connect = screen.getByText('Connect account', { exact: true });
  await expect.poll(async () => await connected.count() + await connect.count()).toBe(1);
  if (!await connected.count()) {
    await tapVisibleControl(screen, connect);
    await expect(signIn).toBeVisible();
    await app.screenshot('live-needs-sign-in');
    test.skip('live: needs Bobby to sign in');
  }

  await scrollToControl(screen, connected);
  await app.screenshot('live-account-connected');
  await switchMiraTab(screen, 'Home');
  const make = screen.getByTestId('mira.today.make');
  await scrollToControl(screen, make);
  await expect(make).toBeVisible();
  await app.screenshot('live-before-request');
  const deadline = Date.now() + 240_000;
  await make.tap();
  await app.screenshot('live-request-submitted');

  const permission = screen.getByText(
    /^(AI (data )?permission|Use AI to write your ideas\?)$|^Allow AI to write ideas first\b/,
    { visible: true },
  );
  const cardStates = screen.getByRole('button', /^Idea [1-3] of 3, /);
  const alert = screen.getByRole('alert', 'Mira', { exact: true });
  let previous = '';
  let stateNumber = 0;
  const result = async () => {
    if (await permission.count() > 0) {
      await app.screenshot('live-ai-permission-required');
      return 'AI data permission required';
    }
    const states = await cardStates.allTextContents();
    const readyCards = states.flatMap(state => {
      const card = /^Idea ([1-3]) of 3, ready$/.exec(state);
      return card ? [card[1]] : [];
    });
    if (states.join('|') !== previous) {
      previous = states.join('|');
      const ready = readyCards.length ? `-ready-${readyCards.join('-')}` : '';
      await app.screenshot(`live-card-state-${++stateNumber}${ready}`);
    }
    if (readyCards.length === 3) return 'ready';
    if (states.some(state => /, (did not load|needs an update)$/.test(state))) return 'card failure';
    if (await alert.isVisible()) return 'app error';
    return 'waiting';
  };
  let outcome = 'waiting';
  await expect.poll(async () => {
    outcome = await result();
    return outcome !== 'waiting';
  }, { timeout: Math.max(1, deadline - Date.now()), interval: 4_000 }).toBe(true);
  expect(outcome).toBe('ready');

  for (let card = 1; card <= 3; card += 1) {
    await screen.getByRole('button', `Idea ${card} of 3, ready`, { exact: true }).tap();
    await expect(screen.getByText(`${card} of 3`, { exact: true })).toBeVisible();
    await app.screenshot(`live-card-${card}-ready`);
  }
});
