import { expect, type Screen, type Locator } from 'e2e';

type ScrollOptions = Pick<NonNullable<Parameters<Screen['scrollUntilVisible']>[1]>, 'momentum' | 'timeout'>;

export async function appIsRunning(screen: Screen) {
  try {
    await screen.getByTestId('BackButton').count();
    return true;
  } catch (error) {
    if (error instanceof Error && /is not running/.test(error.message)) return false;
    throw error;
  }
}

export async function waitForMobileApp(screen: Screen) {
  await expect.poll(() => appIsRunning(screen), { timeout: 20_000, interval: 1_000 }).toBe(true);
}

export async function backOut(screen: Screen) {
  const back = screen.getByTestId('BackButton', { visible: true });
  for (let step = 0; step < 5 && await back.isVisible(); step += 1) {
    try {
      await back.tap({ timeout: 3_000 });
    } catch (error) {
      const lostBackButton = error instanceof Error && 'code' in error && (
        error.code === 'LOCATOR_NOT_FOUND'
        || (error.code === 'ENGINE_FAILURE' && /no usable bounds/i.test(error.message))
      );
      if (lostBackButton && !await back.isVisible()) return;
      throw error;
    }
  }
}

export async function tapVisibleControl(screen: Screen, locator: Locator, scrollOptions?: ScrollOptions) {
  await scrollToControl(screen, locator, 'down', undefined, scrollOptions);
  await expect(locator).toBeVisible();
  await expect(locator).toBeEnabled();
  await locator.tap();
}

export async function swipeMobileControl(locator: Locator, direction: 'up' | 'down' | 'left' | 'right') {
  await expect(locator).toHaveCount(1);
  await locator.swipe({ direction, momentum: 'fast' });
}

export async function fieldValue(field: Locator) {
  const value = await field.inputValue();
  return value || (await field.getAttribute('value')) || (await field.textContent()) || '';
}

export async function expectFieldValue(field: Locator, value: string) {
  await expect.poll(() => fieldValue(field)).toBe(value);
}

export async function dialogByText(screen: Screen, name: string | RegExp) {
  const alert = screen.getByRole('alert', name, { exact: true });
  const dialog = screen.getByRole('dialog', name, { exact: true });
  const title = screen.getByText(name, { exact: true });
  const alertWithTitle = screen.getByRole('alert').filter({ has: title });
  if (await alert.count()) return alert;
  if (await dialog.count()) return dialog;
  if (await alertWithTitle.count()) return alertWithTitle;
  const dialogWithTitle = screen.getByRole('dialog').filter({ has: title });
  if (await dialogWithTitle.count()) return dialogWithTitle;
  return screen.getByRole('group', name, { exact: true }).filter({ has: title });
}

export async function tapMenuItem(screen: Screen, name: string | RegExp) {
  const item = screen.getByRole('menuitem', name, { exact: true, visible: true });
  const button = screen.getByRole('button', name, { exact: true, visible: true });
  await expect.poll(async () => await item.count() || await button.count()).toBe(1);
  await (await item.count() ? item : button).tap();
}

export async function dismissPopover(screen: Screen, sheet: Locator) {
  const dimmed = screen.getByTestId('PopoverDismissRegion', { visible: true });
  await expect(dimmed).toHaveCount(1);
  const [region, content] = await Promise.all([dimmed.boundingBox(), sheet.boundingBox()]);
  if (!region || !content) throw new Error('The share sheet or its dimmed area has no bounds.');
  const top = Math.max(region.y, content.y + content.height);
  const bottom = region.y + region.height;
  expect(bottom).toBeGreaterThan(top);
  await screen.tapAt({
    x: region.x + region.width / 2,
    y: (top + bottom) / 2,
  });
  await expect.poll(() => sheet.count(), { timeout: 30_000, interval: 1_000 }).toBe(0);
}

export async function mobileKeyboard(screen: Screen) {
  const preview = screen.getByTestId('UIKeyboardLayoutStar Preview', { visible: true });
  return await preview.isVisible() ? preview
    : screen.getByRole('window', 'Next keyboard', { exact: true, visible: true });
}

export async function closeKeyboard(screen: Screen, field: Locator) {
  const keyboard = await mobileKeyboard(screen);
  if (await keyboard.isVisible()) await field.press('Enter');
  const keyboardWindow = screen.getByRole('window', 'Next keyboard', { exact: true, visible: true });
  await expect(keyboardWindow).not.toBeVisible();
  await expect(keyboard).not.toBeVisible();
}

async function floatingBoxes(screen: Screen, scrollView: Locator, role: 'button' | 'link') {
  const everyLocator = screen.getByRole(role, { visible: true });
  const contentLocator = scrollView.getByRole(role, { visible: true });
  const every = await everyLocator.allTextContents();
  const content = await contentLocator.allTextContents();
  const starts: number[] = [];
  for (let start = 0; start + content.length <= every.length; start += 1) {
    if (content.every((text, index) => every[start + index] === text)) starts.push(start);
  }
  const controls = await everyLocator.all();
  if (controls.length === every.length && content.length === 0) return readBoxes(controls);
  if (controls.length === every.length && starts.length === 1) {
    const outside = controls.filter((_, index) => index < starts[0] || index >= starts[0] + content.length);
    return readBoxes(outside);
  }
  const contentBoxes = await readBoxes(await contentLocator.all());
  const boxes = await readBoxes(controls);
  return boxes.filter(box => !contentBoxes.some(other => sameBox(other, box)));
}

async function readBoxes(controls: Locator[]) {
  const boxes: Box[] = [];
  for (const control of controls) {
    try {
      boxes.push(await control.boundingBox());
    } catch (error) {
      if (!(error instanceof Error && 'code' in error && error.code === 'LOCATOR_NOT_FOUND')) throw error;
    }
  }
  return boxes;
}

type Box = Awaited<ReturnType<Locator['boundingBox']>>;

function sameBox(first: Box, second: Box) {
  return first !== null && second !== null && first.x === second.x && first.y === second.y
    && first.width === second.width && first.height === second.height;
}

export async function mobileScrollViews(screen: Screen) {
  const collections = screen.getByRole('collection-view', { visible: true });
  if (await collections.count()) return collections;
  const tables = screen.getByRole('table', { visible: true });
  if (await tables.count()) return tables;
  return screen.getByRole('scroll-view', { visible: true });
}

// Scroll through the actual app scroll view. A screen-wide synthesized scroll
// can land on the fixed command bar when Dynamic Type makes that bar tall.
export async function scrollToControl(
  screen: Screen,
  locator: Locator,
  direction: 'up' | 'down' | 'either' = 'down',
  bottom?: number,
  scrollOptions?: ScrollOptions,
) {
  const scrollViews = await mobileScrollViews(screen);
  const containingScrollView = scrollViews.filter({ has: locator }).first();
  const scrollView = await containingScrollView.count() === 1 ? containingScrollView : scrollViews.first();
  let lastDirection: 'up' | 'down' = direction === 'up' ? 'up' : 'down';
  const initialBox = await controlBox(locator);
  if (!await scrollView.count()) {
    if (!initialBox) await expect(locator).toBeVisible();
    return stableBox(locator, initialBox);
  }
  const scrollBox = await scrollView.boundingBox();
  const tabs = screen.getByRole('tablist', 'Tab Bar', { exact: true, visible: true });
  const tabBar = await controlBox(tabs)
    ?? { x: scrollBox.x, y: scrollBox.y + scrollBox.height, width: scrollBox.width, height: 0 };
  const navigation = screen.getByRole('navigation', { visible: true }).first();
  const navigationBox = await controlBox(navigation);
  const navigationBottom = navigationBox ? navigationBox.y + navigationBox.height : 0;
  const visibleTop = Math.max(8, scrollBox.y + 2, navigationBottom + 2);
  const targetTop = Math.max(8, scrollBox.y - 0.5);
  const contentTop = Math.max(targetTop, navigationBottom);
  const keyboard = await mobileKeyboard(screen);
  const keyboardBox = await controlBox(keyboard);
  const keyboardTop = keyboardBox && keyboardBox.y > 0 ? keyboardBox.y : tabBar.y;
  const viewportBottom = Math.min(tabBar.y - 8, keyboardTop - 8, bottom ?? tabBar.y);
  let visibleBottom = Math.min(viewportBottom, scrollBox.y + scrollBox.height - 2);
  const safeBottom = Math.min(visibleBottom, (visibleTop + viewportBottom) / 2 - 8);
  const inSafeArea = (box: Box) => box !== null && box.width > 0 && box.height > 0
    && box.y >= targetTop && box.y >= navigationBottom && box.y + box.height <= safeBottom;
  if (inSafeArea(initialBox)) {
    const box = await stableBox(locator, initialBox);
    if (inSafeArea(box)) return box;
  }
  const floating = [
    ...await floatingBoxes(screen, scrollView, 'button'),
    ...await floatingBoxes(screen, scrollView, 'link'),
  ];
  const middle = (visibleTop + viewportBottom) / 2;
  let swipeTop = visibleTop;
  for (const box of floating) {
    if (!box || box.width <= 0 || box.height <= 0
      || box.x >= scrollBox.x + scrollBox.width || box.x + box.width <= scrollBox.x) continue;
    if (box.y >= middle && box.y < viewportBottom) {
      visibleBottom = Math.min(visibleBottom, box.y - 8);
    } else if (box.y >= 0 && box.y + box.height < middle) {
      swipeTop = Math.max(swipeTop, box.y + box.height);
    }
  }
  swipeTop += Math.min(24, (visibleBottom - swipeTop) / 4);
  const swipeBottom = visibleBottom - 8;
  const deadline = Date.now() + (scrollOptions?.timeout ?? Number.POSITIVE_INFINITY);
  const swipeHeight = swipeBottom - swipeTop;
  const searchShare = scrollOptions?.momentum === 'fast' ? 0.8 : 0.25;
  for (let attempt = 0; attempt < 24 && Date.now() < deadline; attempt += 1) {
    const candidate = attempt === 0 ? initialBox : await controlBox(locator);
    let distance = swipeHeight * searchShare;
    if (candidate) {
      const box = await stableBox(locator, candidate);
      let targetBottom = visibleBottom;
      if (box.y + box.height > visibleBottom) {
        const inScrollView = await scrollView.filter({ has: locator }).count() > 0;
        targetBottom = inScrollView ? visibleBottom : viewportBottom;
      }
      if (box.width > 0 && box.height > 0 && box.y >= targetTop && box.y >= navigationBottom && box.y + box.height <= targetBottom) return box;
      lastDirection = box.y < contentTop ? 'up' : 'down';
      const offset = lastDirection === 'up' ? contentTop - box.y : box.y + box.height - targetBottom;
      distance = Math.min(distance, Math.max(48, offset + 8));
    } else if (direction === 'either' && attempt === 12) {
      lastDirection = 'up';
    }
    expect(swipeBottom).toBeGreaterThan(swipeTop);
    const x = scrollBox.x + scrollBox.width / 2;
    const from = { x, y: lastDirection === 'down' ? swipeBottom : swipeTop };
    const to = { x, y: from.y + (lastDirection === 'down' ? -distance : distance) };
    await screen.swipe({ from, to });
  }
  await expect(locator).toBeVisible();
  const box = await stableBox(locator);
  expect(box.width).toBeGreaterThan(0);
  expect(box.height).toBeGreaterThan(0);
  expect(box.y).toBeGreaterThanOrEqual(targetTop);
  expect(box.y).toBeGreaterThanOrEqual(navigationBottom);
  const inScrollView = await scrollView.filter({ has: locator }).count() > 0;
  expect(box.y + box.height).toBeLessThanOrEqual(inScrollView ? visibleBottom : viewportBottom);
  return box;
}

async function controlBox(locator: Locator) {
  if (!await locator.count()) return null;
  try {
    const box = await locator.boundingBox();
    expect(box).not.toBeNull();
    return box;
  } catch (error) {
    if (error instanceof Error && 'code' in error && error.code === 'LOCATOR_NOT_FOUND') return null;
    throw error;
  }
}

async function stableBox(locator: Locator, initialBox?: Box) {
  let box = initialBox ?? await locator.boundingBox();
  let stableSamples = 0;
  await expect.poll(async () => {
    const next = await controlBox(locator);
    const stable = box !== null && next !== null && next.width > 0 && next.height > 0
      && next.x === box.x && next.y === box.y
      && next.width === box.width && next.height === box.height;
    box = next;
    stableSamples = stable ? stableSamples + 1 : 0;
    return stableSamples >= 3;
  }).toBe(true);
  return box!;
}
