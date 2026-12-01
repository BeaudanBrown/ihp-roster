// Run with locally available playwright and Chromium; BROWSER optionally selects executable.
const { chromium } = require('playwright');
const { pathToFileURL } = require('node:url');
(async () => {
  const browser = await chromium.launch({executablePath: process.env.BROWSER});
  try {
    for (const kind of ['baseline', 'prototype']) for (const [width,height] of [[1024,768],[768,640],[390,844]]) {
      const page = await browser.newPage({viewport:{width,height},hasTouch:width===390});
      await page.goto(pathToFileURL(__dirname+'/'+kind+'.html').href);
      await page.evaluate(()=>document.fonts.ready);
      await page.screenshot({path:__dirname+'/'+kind+'-'+width+'x'+height+'.png'});
      console.log(kind,width,await page.evaluate(()=>({viewport:document.documentElement.scrollWidth, strip:document.querySelector('.roster-grid-frame').clientWidth,day:document.querySelector('.roster-day-column').clientWidth, cards:document.querySelectorAll('article').length})));
      if(kind==='prototype'){await page.locator('.days button').last().click();if(!await page.locator('#day6').isVisible())throw Error('Sunday missing')}
      await page.close();
    }
  } finally { await browser.close(); }
})().catch(e=>{console.error(e);process.exitCode=1});
