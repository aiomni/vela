// Run only on the isolated mock server, at each viewport under review.
window.runResponsiveLayoutChecks = async () => {
  if (!window.__sessionFixture) throw Error('Responsive checks require the mock session');
  const $ = id => document.getElementById(id), results = [];
  const assert = (value, label) => { if (!value) throw Error(`${innerWidth}x${innerHeight}: ${label}`); results.push(label); };
  const frame = element => element.getBoundingClientRect();
  const overlaps = (a, b) => a.left < b.right - 1 && b.left < a.right - 1 && a.top < b.bottom - 1 && b.top < a.bottom - 1;
  const inside = (a, b) => a.left >= b.left - 1 && a.right <= b.right + 1 && a.top >= b.top - 1 && a.bottom <= b.bottom + 1;
  await VelaI18n.ready;
  if ($('desktop').hidden) {
    $('password').value = 'fixture'; $('login-form').requestSubmit();
    for (let i = 0; i < 50 && ($('desktop').hidden || __peer.connectionState !== 'connected'); i++) {
      await new Promise(resolve => setTimeout(resolve, 20));
    }
  }
  const peer = __peer, offers = __requests.filter(path => path === 'offer').length;
  const tools = document.querySelector('.tools'), actions = document.querySelector('.session-actions');
  const shortLandscape = matchMedia('(max-height: 500px) and (orientation: landscape)').matches;
  for (const language of ['en', 'zh-Hans']) {
    await VelaI18n.setLanguage(language);
    await new Promise(requestAnimationFrame);
    assert(document.documentElement.scrollWidth <= innerWidth, `${language}: no page overflow`);
    assert(!overlaps(frame(tools), frame(actions)), `${language}: toolbar tools and actions do not overlap`);
    assert(inside(frame(actions), frame($('toolbar'))), `${language}: language and session actions fit the toolbar`);
    if (shortLandscape) {
      const toolbar = frame($('toolbar')), workspace = frame($('workspace'));
      const style = getComputedStyle($('toolbar'));
      const safeTop = parseFloat(style.paddingTop), safeBottom = parseFloat(getComputedStyle($('statusbar')).paddingBottom);
      assert(toolbar.height <= 49 + safeTop, `${language}: landscape toolbar stays one compact row`);
      assert(Math.abs(frame(tools).top - frame(actions).top) <= 1, `${language}: landscape tools and session actions share a row`);
      assert(workspace.height >= innerHeight - 90 - safeTop - safeBottom, `${language}: landscape reserves height for the desktop`);
      for (const button of [...tools.querySelectorAll('button'), ...actions.querySelectorAll('button')]) {
        assert(button.clientHeight >= 42, `${language}: compact toolbar keeps touch targets usable`);
      }
    }
    const languageSwitch = actions.querySelector('.language-switch');
    assert(inside(frame(languageSwitch), frame(actions)), `${language}: language switch fits session actions`);
    for (const button of languageSwitch.querySelectorAll('button')) {
      assert(button.clientWidth >= 36 && button.clientHeight >= 28, `${language}: language button retains a usable target`);
      assert(inside(frame(button), frame(languageSwitch)), `${language}: language button fits the switch`);
    }
    for (const button of tools.querySelectorAll('button')) {
      button.scrollIntoView({block: 'nearest', inline: 'nearest'});
      assert(inside(frame(button), frame(tools)), `${language}: ${button.id || button.dataset.panel} is reachable`);
      const range = document.createRange(); range.selectNodeContents(button.querySelector('span'));
      assert([...range.getClientRects()].every(rect => inside(rect, frame(button))), `${language}: toolbar label fits its button`);
    }
    tools.scrollLeft = 0;
    const state = frame($('control-state')), stats = frame($('stats'));
    assert(!overlaps(state, stats), `${language}: status text and video metrics do not overlap`);
    assert(inside(stats, frame($('statusbar'))), `${language}: video metrics remain visible`);
    const zoom = frame($('quick-zoom'));
    assert(inside(zoom, frame($('statusbar'))) && !overlaps(zoom, state) && !overlaps(zoom, stats),
      `${language}: quick zoom fits beside status and metrics`);
    for (const id of ['display-panel', 'quality-panel', 'mouse-panel', 'privacy-panel', 'keyboard-panel']) {
      const button = tools.querySelector(`[data-panel="${id}"]`);
      button.click();
      await new Promise(requestAnimationFrame);
      const panel = $(id), rect = frame(panel), workspace = frame($('workspace'));
      assert(!panel.hidden && inside(rect, workspace), `${language}: ${id} fits the workspace`);
      assert(panel.scrollWidth <= panel.clientWidth + 1, `${language}: ${id} has no horizontal content overflow`);
      if (id === 'keyboard-panel') {
        const side = innerWidth > innerHeight && workspace.height >= 180 && workspace.width >= 772;
        assert($('keyboard-layout-switch').hidden === !side, `${language}: side keyboard offered only when both columns fit`);
      }
      if (id === 'keyboard-panel' && $('desktop').classList.contains('keyboard-docked')) {
        await new Promise(resolve => setTimeout(resolve, 300));
        assert(frame($('screen')).right <= rect.left + 1, `${language}: side keyboard leaves the remote screen beside it`);
        assert(Math.abs(frame($('screen')).height - workspace.height) <= 1, `${language}: side keyboard preserves full screen height`);
      } else if (id === 'keyboard-panel' && innerWidth <= 1100) {
        assert(frame($('screen')).bottom <= rect.top + 1, `${language}: keyboard leaves the remote screen accessible`);
      }
      panel.querySelector('[data-close-panel]').click();
    }
    $('collapse-toolbar').click();
    assert(getComputedStyle($('toolbar')).display === 'none' && !$('show-toolbar').hidden, `${language}: collapse keeps an expand control`);
    $('show-toolbar').click();
    assert(getComputedStyle($('toolbar')).display !== 'none', `${language}: toolbar expands again`);
  }
  await VelaI18n.setLanguage('en');
  assert(__peer === peer && __requests.filter(path => path === 'offer').length === offers, 'layout and language checks preserve the session');
  assert(__peer.connectionState === 'connected', 'fixture remains connected');
  return {width: innerWidth, height: innerHeight, passed: results.length};
};

window.runResponsiveLayoutMatrix = async () => {
  if (!window.__sessionFixture) throw Error('Responsive checks require the mock session');
  const frame = document.createElement('iframe');
  frame.title = 'Mock browser layout test';
  frame.style.cssText = 'position:fixed;left:0;top:0;border:0;opacity:0;pointer-events:none';
  const sizes = [[320, 568], [360, 800], [568, 320], [844, 390], [1440, 900]];
  for (const width of [771, 772, 773]) sizes.push([width, 390]);
  for (const breakpoint of [420, 800, 1100]) {
    for (const width of [breakpoint - 1, breakpoint, breakpoint + 1]) {
      sizes.push([width, 720], [width, 390]);
    }
  }
  for (const height of [499, 500, 501]) sizes.push([844, height], [1280, height]);
  sizes.push([500, 501], [500, 500], [501, 500]);
  try {
    await new Promise((resolve, reject) => {
      frame.addEventListener('load', resolve, {once: true});
      frame.addEventListener('error', reject, {once: true});
      frame.src = '/';
      document.body.append(frame);
    });
    const child = frame.contentWindow;
    const script = child.document.createElement('script');
    await new Promise((resolve, reject) => {
      script.onload = resolve;
      script.onerror = reject;
      script.src = '/layout-tests.js';
      child.document.head.append(script);
    });
    const results = [];
    for (const [width, height] of sizes) {
      Object.assign(frame.style, {width: `${width}px`, height: `${height}px`});
      await new Promise(resolve => child.requestAnimationFrame(() => child.requestAnimationFrame(resolve)));
      if (child.innerWidth !== width || child.innerHeight !== height) throw Error(`Fixture size mismatch for ${width}x${height}`);
      results.push(await child.runResponsiveLayoutChecks());
    }
    if (child.__requests.filter(path => path === 'offer').length !== 1) throw Error('Resizing renegotiated the peer');
    return results;
  } finally {
    frame.remove();
  }
};
