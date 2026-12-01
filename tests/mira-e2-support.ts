import { expect, type App, type Locator, type Screen } from 'e2e';
import { backOut, closeKeyboard, scrollToControl, tapMenuItem, tapVisibleControl } from './mobile-support';

const questionLabels = [
  'What do you post about?',
  'Who watches your Reels?',
  'What do you want people to get from your Reels?',
  'What words or phrases sound like you?',
  'What do you never do in your Reels?',
  'What are your goals?',
];

export const interviewAnswers = [
  'I am 62. I post strength training and HYROX practice, including sled pushes and running.',
  'People over 50 who want to train for their first fitness event.',
  'I want them to see how to practise one movement at a time.',
  'I say start where you are and show your own pace.',
  'I do not make health promises or shame someone for needing a break.',
  'Share one simple HYROX practice Reel each week and show my progress.',
];

export async function denySpeechPermission(screen: Screen, mic: Locator) {
  const prompt = screen.getByTestId('kTCCServiceSpeechRecognition-alert', { visible: true });
  const microphone = screen.getByTestId('kTCCServiceMicrophone-alert', { visible: true });
  const denied = screen.getByText(
    'To use voice input, allow Speech Recognition and Microphone in Settings. You can still type.', { exact: true },
  );
  await mic.tap();
  await expect.poll(async () => await denied.isVisible() || await prompt.isVisible() || await microphone.isVisible()).toBe(true);
  if (await microphone.isVisible()) {
    const deny = microphone.getByTestId('kTCCServiceMicrophone-deny-button', { visible: true });
    await expect(deny).toHaveCount(1);
    await deny.tap();
    await expect(microphone).not.toBeVisible();
  }
  await expect.poll(async () => await denied.isVisible() || await prompt.isVisible()).toBe(true);
  if (await prompt.isVisible()) {
    const deny = prompt.getByTestId('kTCCServiceSpeechRecognition-deny-button', { visible: true });
    await expect(deny).toHaveCount(1);
    await deny.tap();
    await expect(prompt).not.toBeVisible();
  }
  await expect(denied).toBeVisible();
}

async function fillInterviewAnswer(answer: Locator, value: string) {
  try {
    await answer.fill(value);
  } catch (error) {
    if (!(error instanceof Error) || !/text entry verification failed|could not confirm the typed text/i.test(error.message)) {
      throw error;
    }
    if (await answer.inputValue() !== value) await answer.fill(value);
  }
}

export async function answerBrandInterview(
  app: App, screen: Screen, submit: (next: Locator) => Promise<void>,
  { checkDeniedSpeech = false, enterAnswer = fillInterviewAnswer } = {},
) {
  const next = screen.getByTestId('mira.brand.next');
  const question = screen.getByTestId('mira.brand.question');
  const answer = screen.getByTestId('mira.brand.answer');
  await expect(question).toHaveText(questionLabels[0]);
  await expect(next).toBeDisabled();
  if (checkDeniedSpeech) {
    await denySpeechPermission(screen, screen.getByTestId('mira.brand.mic'));
    await expect(screen.getByTestId('mira.brand.mic')).toHaveAccessibleName('Open Settings');
    await app.screenshot('e2-interview-speech-denied');
  }

  for (const [index, value] of interviewAnswers.entries()) {
    await expect(question).toHaveText(questionLabels[index]);
    await expect(screen.getByTestId('mira.brand.questionNumber')).toHaveText(`Question ${index + 1} of 6`);
    if (checkDeniedSpeech && index === 1) {
      await tapVisibleControl(screen, screen.getByTestId('mira.brand.back'));
      await expect(question).toHaveText(questionLabels[0]);
      await expect(answer).toHaveValue(interviewAnswers[0]);
      await tapVisibleControl(screen, next);
      await expect(question).toHaveText(questionLabels[index]);
    }
    await expect(next).toBeDisabled();
    await expect.poll(async () => (await answer.inputValue()) ?? '').toMatch(/^(?:Your answer)?$/);
    await enterAnswer(answer, value);
    await closeKeyboard(screen, answer);
    await expect(answer).toHaveValue(value);
    if (index === 0) await app.screenshot('e2-interview');
    if (index === interviewAnswers.length - 1) await submit(next);
    else await tapVisibleControl(screen, next);
  }
}

export async function openLegacyIdeas(screen: Screen) {
  await switchMiraTab(screen, 'Profile');
  await tapVisibleControl(screen, screen.getByTestId('mira.profile.stepByStep'));
  await screen.getByTestId('mira.project.compareIdeas').tap();
  await expect(screen.getByTestId('mira.today.make')).toBeVisible();
}

export async function openPickedShotList(app: App, screen: Screen) {
  const approve = screen.getByTestId('mira.words.approve');
  await expect(approve).toBeVisible();
  const film = screen.getByTestId('mira.shots.film');
  await expect(film).not.toBeAttached();
  await app.screenshot('e2-picked-words');
  await tapVisibleControl(screen, approve);
  const plan = screen.getByText('Your filming plan', { exact: true });
  await expect(plan).toBeVisible({ timeout: 45_000 });
  await scrollToControl(screen, film, 'down', undefined, { momentum: 'fast' });
  await expect(film).toBeVisible();
  await scrollToControl(screen, plan, 'up', undefined, { momentum: 'fast' });
}

export async function miraTabControl(screen: Screen, name: string) {
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  const tab = tabs.getByRole('tab', name, { exact: true });
  const button = tabs.getByRole('button', name, { exact: true });
  await expect.poll(async () => await tab.count() + await button.count()).toBe(1);
  return await tab.count() === 1 ? tab : button;
}

export const miraAIPermission = (screen: Screen) => screen.getByTestId('mira.profile.aiPermission');

export async function openMiraAboutYou(screen: Screen) {
  await switchMiraTab(screen, 'My Brand');
  await backOut(screen);
  await tapVisibleControl(screen, screen.getByTestId('mira.brand.aboutYou'));
}

export async function selectMiraLook(screen: Screen, appearance: 'Phone' | 'Light' | 'Dark') {
  const look = screen.getByTestId('mira.profile.look');
  await tapVisibleControl(screen, look);
  await tapMenuItem(screen, appearance);
  await expect(look).toHaveValue(appearance);
}

export const miraReelRows = (screen: Screen) => screen.getByTestId(/^mira\.reels\.row\./);

export async function openMiraReelsList(screen: Screen) {
  const archived = screen.getByTestId('mira.reels.archived');
  if (!await archived.count()) {
    await tapVisibleControl(screen, screen.getByRole('button', 'All Reels', { exact: true }));
  }
  await expect(archived).toHaveCount(1);
}

async function closeMiraReelsList(screen: Screen) {
  const archived = screen.getByTestId('mira.reels.archived');
  if (!await archived.count()) return;
  await screen.getByRole('button', 'Close', { exact: true, visible: true }).tap();
  await expect(archived).not.toBeAttached();
}

export async function switchMiraTab(screen: Screen, name: string) {
  await closeMiraReelsList(screen);
  const dealSheet = screen.getByTestId('Deal', { visible: true });
  const closeDeal = dealSheet.getByRole('button', 'Close', { exact: true, visible: true });
  if (await closeDeal.count()) {
    await expect(closeDeal).toHaveCount(1);
    await closeDeal.tap();
    await expect(dealSheet).not.toBeVisible();
  }
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  const back = screen.getByTestId('BackButton', { visible: true });
  await expect.poll(async () => await tabs.isVisible() || await back.isVisible()).toBe(true);
  if (!await tabs.isVisible()) await backOut(screen);
  const tab = await miraTabControl(screen, name);
  await expect(tab).toHaveCount(1);
  await tab.tap();
}
