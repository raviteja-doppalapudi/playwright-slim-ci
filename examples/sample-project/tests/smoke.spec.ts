import { test, expect } from '@playwright/test';

// No network access needed: every page is built in the test.
test('renders a form and fills it in', async ({ page }) => {
  await page.setContent(`
    <form onsubmit="event.preventDefault(); out.textContent = 'Hello, ' + name.value">
      <label>Name <input id="name"></label>
      <button>Greet</button>
    </form>
    <p id="out"></p>`);
  await page.getByLabel('Name').fill('CI');
  await page.getByRole('button', { name: 'Greet' }).click();
  await expect(page.locator('#out')).toHaveText('Hello, CI');
});

test('renders CJK, emoji and Arabic text', async ({ page }) => {
  await page.setContent('<p style="font-size:32px">日本語 中文 한국어 😀 العربية</p>');
  const box = await page.locator('p').boundingBox();
  expect(box?.width).toBeGreaterThan(200);
  await page.screenshot({ path: 'test-results/scripts.png' });
});

test('saves a download as the image user', async ({ page }, testInfo) => {
  await page.setContent('<a download="report.txt" href="data:text/plain,ok">get</a>');
  const [download] = await Promise.all([page.waitForEvent('download'), page.click('a')]);
  const file = testInfo.outputPath('report.txt');
  await download.saveAs(file);
  expect(download.suggestedFilename()).toBe('report.txt');
});
