#!/usr/bin/env node
'use strict';
// Which files does the client open before a player is in? The list decides what
// goes into data.zip and what into rest.zip (package_data.py).
//   node first_files.js <page address> <list>
// The page must be served from a package made without a list. Needs Playwright.
// Visits the login screen as a computer and as a phone, and opens the windows a
// player can reach from there.
const fs = require('fs');
const { chromium } = require('playwright');

const [address, out] = process.argv.slice(2);
const screens = [
  { viewport: { width: 1280, height: 760 } },
  { viewport: { width: 874, height: 402 }, hasTouch: true, isMobile: true },
  { viewport: { width: 402, height: 700 }, hasTouch: true, isMobile: true },
];

(async () => {
  const opened = new Set();
  const browser = await chromium.launch({ args: ['--use-gl=angle', '--use-angle=swiftshader', '--enable-unsafe-swiftshader'] });
  for (const screen of screens) {
    const context = await browser.newContext(screen);
    const page = await context.newPage();
    await page.exposeFunction('fileOpened', (path) => opened.add(path.replace(/^\//, '')));
    await page.addInitScript(() => {
      const wait = setInterval(() => {
        if (!window.Module) return;
        clearInterval(wait);
        Module.onFileOpened = (path) => window.fileOpened(path);
      }, 0);
    });
    await page.goto(address);
    await page.waitForFunction(() => document.getElementById('loading').className === 'done', null, { timeout: 60000 });
    await page.waitForTimeout(3000);
    await context.close();
  }
  await browser.close();
  fs.writeFileSync(out, [...opened].filter((path) => /^(data|modules|mods|layouts|init)/.test(path)).sort().join('\n') + '\n');
  console.log(opened.size + ' files');
})();
