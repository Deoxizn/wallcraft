import assert from 'node:assert/strict';
import { readFileSync } from 'node:fs';
import vm from 'node:vm';
import { test } from 'node:test';

function qmlFunction(file, name) {
  const source = readFileSync(new URL('../' + file, import.meta.url), 'utf8');
  const declaration = source.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
  assert.ok(declaration, file + ' defines ' + name);
  return vm.runInNewContext(declaration[0] + '\n' + name);
}

const lookupSettings = qmlFunction('ShellSettings.qml', 'lookupSettings');
const fromUrl = qmlFunction('LocalPath.qml', 'fromUrl');
const versionFor = qmlFunction('ServiceVersion.qml', 'versionFor');
const expandHome = qmlFunction('BarWidget.qml', 'expandHome');
const id = 'pizza.dirty.wallcraft';
const entry = { id, folder: '/wallpapers', autoTheme: true };

for (const section of ['left', 'center', 'centerBegin', 'centerEnd', 'right', 'tray']) {
  test('reads wallpaper settings from the ' + section + ' bar section', () => {
    const settings = lookupSettings({ bar: { layout: { [section]: [entry] } } }, id);
    assert.equal(settings.folder, '/wallpapers');
    assert.equal(settings.autoTheme, true);
  });
}

test('reads settings when the widget sits in the tray (real shell.json shape)', () => {
  // Regression: the service only checked left/center/right, so a widget in
  // tray saw no settings at all and reported "No images found" for a folder
  // full of images, while the panel showed the folder fine.
  const config = {
    bar: {
      layout: {
        center: [],
        centerBegin: [{ id: 'hexciri.indicators' }],
        centerEnd: [{ id: 'hexciri.clock' }],
        left: [{ id: 'hexciri.menu' }],
        right: [{ id: 'hexciri.audio' }],
        tray: [entry],
      },
    },
    plugins: [],
  };
  assert.equal(lookupSettings(config, id).folder, '/wallpapers');
});

test('reads service-only settings and preserves bar precedence', () => {
  const service = { id, folder: '/service-only' };
  assert.equal(lookupSettings({ plugins: [service] }, id).folder, '/service-only');
  assert.equal(lookupSettings({
    bar: { layout: { center: [entry] } }, plugins: [service],
  }, id).folder, '/wallpapers');
});

test('resolves settings again after a configuration replacement', () => {
  assert.equal(lookupSettings({ plugins: [entry] }, id).folder, '/wallpapers');
  assert.equal(lookupSettings({ plugins: [{ id, folder: '/new-folder' }] }, id).folder, '/new-folder');
  assert.equal(lookupSettings({ plugins: [] }, id), null);
});

test('handles missing configuration and ignores other plugins', () => {
  assert.equal(lookupSettings(null, id), null);
  assert.equal(lookupSettings({ plugins: [{ id: 'another.plugin' }] }, id), null);
});

test('decodes bundled local paths without private manifest fields', () => {
  assert.equal(fromUrl('file:///plugins/my%20wallpapers/bin/tool%25%23'), '/plugins/my wallpapers/bin/tool%#');
  assert.equal(fromUrl('https://example.test/a%20b'), 'https://example.test/a%20b');
});

test('expands home in widget folder paths before scanning', () => {
  // Regression: the widget passed a literal "~" to find(1), so a typed
  // ~/Pictures folder shuffled (the service expands it) but showed no
  // thumbnails in Single mode.
  assert.equal(expandHome('~/Pictures/wallpapers', '/home/devi'), '/home/devi/Pictures/wallpapers');
  assert.equal(expandHome('~', '/home/devi'), '/home/devi');
  assert.equal(expandHome('Pictures/wallpapers', '/home/devi'), '/home/devi/Pictures/wallpapers');
  assert.equal(expandHome('/wallpapers', '/home/devi'), '/wallpapers');
  assert.equal(expandHome('', '/home/devi'), '');
});

test('detects video paths for HWE delegation', () => {
  const service = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  const m = service.match(/  function isVideoPath\([^]*?\n  \}/);
  assert.ok(m, 'Background.qml defines isVideoPath');
  const isVideoPath = vm.runInNewContext(m[0] + '\nisVideoPath');
  for (const ext of ['mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi']) {
    assert.equal(isVideoPath('/w/clip.' + ext), true);
    assert.equal(isVideoPath('/w/CLIP.' + ext.toUpperCase()), true);
  }
  for (const ext of ['jpg', 'png', 'gif', 'webp']) {
    assert.equal(isVideoPath('/w/pic.' + ext), false);
  }
  assert.equal(isVideoPath(''), false);
});

test('the picker widget detects video paths the same way as the service', () => {
  // The widget cannot call the service's isVideoPath, so it carries its
  // own copy. The two must agree, or video cells would show the wrong
  // thumbnail source (or stills would go through the video path).
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  const m = widget.match(/  function isVideoPath\([^]*?\n  \}/);
  assert.ok(m, 'BarWidget.qml defines isVideoPath');
  const isVideoPath = vm.runInNewContext(m[0] + '\nisVideoPath');
  for (const ext of ['mp4', 'm4v', 'mov', 'webm', 'mkv', 'avi']) {
    assert.equal(isVideoPath('/w/clip.' + ext), true);
    assert.equal(isVideoPath('/w/CLIP.' + ext.toUpperCase()), true);
  }
  for (const ext of ['jpg', 'png', 'gif', 'webp', 'bmp']) {
    assert.equal(isVideoPath('/w/pic.' + ext), false);
  }
  assert.equal(isVideoPath(''), false);
});

test('picker video cells use a cached first-frame thumbnail, not a text fallback', () => {
  // Regression guard for bb03cc5e (2026-12-07): a delegate Text block
  // ("▶ basename") broke the whole wallpaper list. Video thumbnails come
  // from bin/wallcraft-video-thumb via a per-cell Process instead, and the
  // cell stays blank on failure exactly as before.
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  assert.doesNotMatch(widget, /▶/);
  assert.match(widget, /readonly property string videoThumbScript: localPath\.fromUrl\(Qt\.resolvedUrl\("bin\/wallcraft-video-thumb"\)\)/);
  assert.match(widget, /function requestThumb\(\)/);
  assert.match(widget, /thumbProc\.command = \["bash", root\.videoThumbScript, String\(modelData\)\]/);
  // The thumbnail is only applied when the script's output still belongs
  // to the cell that asked: GridView recycles delegates while scrolling,
  // and a late result for the old file must not land on the new cell.
  assert.match(widget, /if \(parts\.length === 2 && parts\[1\] === String\(modelData\)\) thumbSource = parts\[0\]/);
  // Video cells show the thumbnail when ready, blank while generating;
  // stills decode directly as before.
  assert.match(widget, /source: thumbSource !== "" \? Util\.fileUrl\(thumbSource\) : \(isVideo \? "" : Util\.fileUrl\(modelData\)\)/);
  // Recycled delegates reset instead of carrying the old thumbnail over.
  assert.match(widget, /onModelDataChanged: \{[^}]*thumbSource = ""[^}]*requestThumb\(\)[^}]*\}/);
});

test('preview "Next Images" video entries use a cached first-frame thumbnail', () => {
  // Regression (2026-12-08): the hover preview showed video entries blank
  // because its card used a plain Image, which cannot decode video. Video
  // rows now go through bin/wallcraft-video-thumb like the picker grid,
  // and the row stays blank on failure exactly as before.
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  const start = widget.indexOf('model: root.nextEntries');
  const end = widget.indexOf('middle click to change to next image', start);
  assert.ok(start !== -1 && end !== -1, 'preview card Repeater exists');
  const preview = widget.slice(start, end);
  assert.match(preview, /readonly property bool isVideo: root\.isVideoPath\(modelData\.path\)/);
  assert.match(preview, /function requestPreviewThumb\(\)/);
  assert.match(preview, /previewThumbProc\.command = \["bash", root\.videoThumbScript, String\(modelData\.path\)\]/);
  // The thumbnail is only applied when the script's output still belongs
  // to the row that asked: the Repeater rebinds delegates when nextEntries
  // changes, and a late result for the old file must not land on the new row.
  assert.match(preview, /if \(parts\.length === 2 && parts\[1\] === String\(modelData\.path\)\) previewThumbSource = parts\[0\]/);
  // Video rows show the thumbnail when ready, blank while generating;
  // stills decode directly as before.
  assert.match(preview, /source: previewThumbSource !== "" \? Util\.fileUrl\(previewThumbSource\) : \(isVideo \? "" : Util\.fileUrl\(entry\.modelData\.path\)\)/);
  // Rebound rows reset instead of carrying the old thumbnail over.
  assert.match(preview, /onModelDataChanged: \{[^}]*previewThumbSource = ""[^}]*requestPreviewThumb\(\)[^}]*\}/);
  // No text fallback: a Text block in the preview broke the wallpaper
  // list before (bb03cc5e), and the thumbnail path stays blank on failure.
  assert.doesNotMatch(preview, /▶/);
});

test('syncCurrentLink never writes a video path to the background symlink', () => {
  // Regression (live test, 2026-12-08): Wallcraft pointing the state
  // symlink at a video made HWE's daemon watch fire a global load that
  // wiped all per-output entries. The link must stay on the last still.
  // The still write must also be atomic (temp symlink + rename over):
  // `ln -nsf` unlinks first, and the daemon logs "background symlink
  // unreadable" in the window where the link does not exist.
  const service = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  const grab = (name) => {
    const m = service.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
    assert.ok(m, 'Background.qml defines ' + name);
    return m[0];
  };
  const ctx = {
    currentBackgroundLink: '/tmp/wallcraft-test/background',
    linkProc: { command: null, running: false },
    primaryScreenName: () => 'DP-4',
    Util: { shellQuote: (s) => "'" + String(s).replace(/'/g, "'\\''") + "'" },
    console: { log: () => {} },
  };
  vm.createContext(ctx);
  vm.runInContext(grab('isVideoPath') + '\n' + grab('primaryPick') + '\n' + grab('syncCurrentLink'), ctx);

  // Video primary: link untouched, no Process started.
  ctx.syncCurrentLink({ 'DP-4': '/w/clip.mp4', 'HDMI-A-2': '/w/other.jpg' });
  assert.equal(ctx.linkProc.running, false);
  assert.equal(ctx.linkProc.command, null);
  ctx.syncCurrentLink({ 'DP-4': '/w/CLIP.MOV' });
  assert.equal(ctx.linkProc.running, false);
  assert.equal(ctx.linkProc.command, null);

  // Empty primary: same no-op as before.
  ctx.syncCurrentLink({});
  assert.equal(ctx.linkProc.running, false);

  // Still primary: written, via atomic temp-symlink + rename, not ln -nsf.
  ctx.syncCurrentLink({ 'DP-4': '/w/pic.jpg', 'HDMI-A-2': '/w/other.png' });
  assert.equal(ctx.linkProc.running, true);
  assert.equal(ctx.linkProc.command[0], 'bash');
  assert.equal(ctx.linkProc.command[1], '-c');
  const shell = ctx.linkProc.command[2];
  assert.match(shell, /ln -sfn /);
  assert.match(shell, /mv -T /);
  assert.match(shell, /\/w\/pic\.jpg/);
  assert.match(shell, /background\.tmp/);
  assert.doesNotMatch(shell, /ln -nsf/);
  assert.doesNotMatch(shell, /\.mp4/);
});

test('reads the version through the public service API', () => {
  assert.equal(versionFor(null, id), '');
  assert.equal(versionFor({ serviceFor: () => null }, id), '');
  assert.equal(versionFor({ serviceFor(requested) {
    assert.equal(requested, id);
    return { manifest: { version: '1.4.0' } };
  } }, id), '1.4.0');
});

test('the wallpaper picker shows a scrollbar when the grid overflows', () => {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  assert.match(widget, /id: pickerScrollBar/);
  assert.match(widget, /visible: picker\.contentHeight > picker\.height/);
  assert.match(widget, /onPressed: function\(mouse\) \{ pickerScrollBar\.scrollTo\(mouse\.y\) \}/);
});

test("the manifest id is pizza.dirty.wallcraft", () => {
  const manifest = JSON.parse(readFileSync(new URL("../manifest.json", import.meta.url), "utf8"))
  assert.equal(manifest.id, "pizza.dirty.wallcraft")
})

// --- per-monitor Single vs Shuffle (2026-11-24, Devi, dokoz) ---
// Regression: switching a display to Single saved mode=single, then
// pinCurrent() saved pinned=... from the stale pre-click snapshot
// (mode=shuffle), and the pin save overwrote the mode save. Once any
// display had a shown image to pin, every Single click was undone by its
// own follow-up save, on both monitors. The fix is an atomic
// persistDisplayChanges + a pending shadow, and currentShown() no longer
// falls back to another display's image.
function wallcraftContext(displayConfig, editingKey, screenPicks) {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  const grab = (name) => {
    const m = widget.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
    assert.ok(m, 'BarWidget.qml defines ' + name);
    return m[0];
  };
  const shellJson = { displayConfig: JSON.parse(JSON.stringify(displayConfig)) };
  const ctx = {
    displayConfig: JSON.parse(JSON.stringify(displayConfig)),
    editingKey,
    screenPicks: JSON.parse(JSON.stringify(screenPicks || {})),
    _pendingDisplayConfig: null,
    _saveQueue: [],
    configFor: (key) => {
      const c = ctx.displayConfig[key] || ctx.displayConfig.all;
      return c ? JSON.parse(JSON.stringify(c))
        : { folder: '/home/devi/Pictures/wallpapers', recursive: true, mode: 'shuffle', pinned: '', scaling: 'zoom' };
    },
    persist: (key, value) => { ctx._saveQueue.push([key, JSON.parse(JSON.stringify(value))]); },
    // Apply one queued save the way setBarWidget + settings propagation
    // would: write shell.json, then hand the new displayConfig to the panel
    // and clear the pending shadow when it matches (onDisplayConfigChanged).
    applyNextSave: () => {
      const job = ctx._saveQueue.shift();
      assert.ok(job, 'a save should be queued');
      shellJson[job[0]] = job[1];
      ctx.displayConfig = JSON.parse(JSON.stringify(shellJson.displayConfig));
      if (ctx._pendingDisplayConfig && JSON.stringify(ctx.displayConfig) === JSON.stringify(ctx._pendingDisplayConfig)) ctx._pendingDisplayConfig = null;
    },
    drainSaves: () => { while (ctx._saveQueue.length) ctx.applyNextSave(); },
    shellJson,
  };
  const code = grab('persistDisplay') + '\n' + grab('persistDisplayChanges') + '\n' + grab('currentShown');
  vm.createContext(ctx);
  vm.runInContext(code, ctx);
  return ctx;
}

test('Single survives its own pin save on HDMI while DP is Single', () => {
  const ctx = wallcraftContext({
    'DP-4': { folder: '/home/devi/Pictures/wallpapers', recursive: true, mode: 'single', pinned: '/home/devi/Pictures/wallpapers/dp.jpg', scaling: 'zoom' },
  }, 'HDMI-A-2', { 'DP-4': '/home/devi/Pictures/wallpapers/dp.jpg', 'HDMI-A-2': '/home/devi/Pictures/wallpapers/hdmi.jpg' });
  // The old mode onChanged did exactly these two sequential saves.
  ctx.persistDisplay('mode', 'single');
  ctx.persistDisplay('pinned', '/home/devi/Pictures/wallpapers/hdmi.jpg');
  ctx.drainSaves();
  assert.equal(ctx.shellJson.displayConfig['HDMI-A-2'].mode, 'single');
  assert.equal(ctx.shellJson.displayConfig['HDMI-A-2'].pinned, '/home/devi/Pictures/wallpapers/hdmi.jpg');
  assert.equal(ctx.shellJson.displayConfig['DP-4'].mode, 'single');
});

test('DP Shuffle and HDMI Single are independent', () => {
  const ctx = wallcraftContext({
    'DP-4': { folder: '/home/devi/Pictures/wallpapers', recursive: true, mode: 'single', pinned: '/home/devi/Pictures/wallpapers/dp.jpg', scaling: 'zoom' },
    'HDMI-A-2': { folder: '/home/devi/Pictures/wallpapers', recursive: true, mode: 'single', pinned: '/home/devi/Pictures/wallpapers/hdmi.jpg', scaling: 'zoom' },
  }, 'DP-4', {});
  ctx.persistDisplay('mode', 'shuffle');
  ctx.drainSaves();
  assert.equal(ctx.shellJson.displayConfig['DP-4'].mode, 'shuffle');
  ctx.editingKey = 'HDMI-A-2';
  ctx.persistDisplayChanges({ mode: 'single', pinned: '/home/devi/Pictures/wallpapers/hdmi2.jpg' });
  ctx.drainSaves();
  assert.equal(ctx.shellJson.displayConfig['HDMI-A-2'].mode, 'single');
  assert.equal(ctx.shellJson.displayConfig['DP-4'].mode, 'shuffle');
});

test('currentShown does not fall back to another display', () => {
  const ctx = wallcraftContext({}, 'HDMI-A-2', { 'DP-4': '/home/devi/Pictures/wallpapers/dp.jpg' });
  assert.equal(ctx.currentShown(), '');
  ctx.editingKey = 'DP-4';
  assert.equal(ctx.currentShown(), '/home/devi/Pictures/wallpapers/dp.jpg');
});

test('mode switch to Single is one atomic save, not mode then pin', () => {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  assert.match(widget, /persistDisplayChanges\(changes\)/);
  const modeBlock = widget.match(/value: root\.current\.mode === "single" \? "Single" : "Shuffle"[^]*?onChanged: function\(v\) \{[^]*?\n            \}/);
  assert.ok(modeBlock, 'mode ButtonGroup onChanged exists');
  assert.doesNotMatch(modeBlock[0], /pinCurrent\(\)/);
});

// --- Fix 4 / Fix 5: mixed video/still sticky-black (2026-12-08) ---
// Switching to Single while a video was showing pinned the video, and the
// service's unchanged-video skip then left the output suspended with no
// live HWE call behind it; the global suspend stuck and the still monitor
// stayed black. The service now reconciles on mode change (no skip),
// never deals a video as a single-mode fallback, and clears the global
// suspend itself when its own state says nothing is video-suspended.
function backgroundContext(overrides) {
  const service = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  const grab = (name) => {
    const m = service.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
    assert.ok(m, 'Background.qml defines ' + name);
    return m[0];
  };
  const ctx = {
    suspended: false,
    suspendedOutputs: {},
    displayedMap: {},
    incomingMap: {},
    perDisplay: true,
    hweCalls: [],
    hweEnqueue: (cmd, output, path) => { ctx.hweCalls.push([cmd, output, path]); },
    screenNames: () => ['DP-4', 'HDMI-A-2'],
    ...overrides,
  };
  vm.createContext(ctx);
  vm.runInContext(
    grab('isVideoPath') + '\n' + grab('setSuspendedOutput') + '\n' +
    grab('maybeClearGlobalSuspend') + '\n' + grab('syncHweForPicks') + '\n' +
    grab('reconcileHweForPicks'),
    ctx,
  );
  return ctx;
}

function pickContext(configs, displayed, pool, dealt) {
  const service = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  const grab = (name) => {
    const m = service.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
    assert.ok(m, 'Background.qml defines ' + name);
    return m[0];
  };
  const dealScript = (dealt || []).slice();
  const ctx = {
    displayedMap: JSON.parse(JSON.stringify(displayed)),
    perDisplay: true,
    screenNames: () => Object.keys(configs),
    configFor: (name) => JSON.parse(JSON.stringify(configs[name])),
    poolKeyFor: () => 'k',
    usablePoolFor: () => pool.slice(),
    dealNext: () => (dealScript.length ? [dealScript.shift()] : []),
    dealScript,
  };
  vm.createContext(ctx);
  vm.runInContext(grab('isVideoPath') + '\n' + grab('pickForScreens'), ctx);
  return ctx;
}

const singleCfg = (pinned) => ({ folder: '/w', recursive: true, mode: 'single', pinned, scaling: 'zoom' });

test('single mode with no pin deals a still when a video is showing', () => {
  const ctx = pickContext(
    { 'DP-4': singleCfg(''), 'HDMI-A-2': singleCfg('/w/hdmi.jpg') },
    { 'DP-4': '/w/clip.mp4', 'HDMI-A-2': '/w/hdmi.jpg' },
    ['/w/a.jpg', '/w/b.jpg'], ['/w/a.jpg'],
  );
  const picks = ctx.pickForScreens();
  assert.equal(picks['DP-4'], '/w/a.jpg');
  assert.equal(picks['HDMI-A-2'], '/w/hdmi.jpg');
});

test('single-mode fallback skips videos dealt from the pool', () => {
  const ctx = pickContext(
    { 'DP-4': singleCfg(''), 'HDMI-A-2': singleCfg('/w/hdmi.jpg') },
    { 'DP-4': '/w/clip.mp4', 'HDMI-A-2': '/w/hdmi.jpg' },
    ['/w/clip.mp4', '/w/a.jpg'], ['/w/clip.mp4', '/w/a.jpg'],
  );
  assert.equal(ctx.pickForScreens()['DP-4'], '/w/a.jpg');
});

test('single mode keeps an explicit video pin (deliberate video wallpaper)', () => {
  const ctx = pickContext(
    { 'DP-4': singleCfg('/w/clip.mp4'), 'HDMI-A-2': singleCfg('/w/hdmi.jpg') },
    { 'DP-4': '/w/other.jpg', 'HDMI-A-2': '/w/hdmi.jpg' },
    ['/w/a.jpg'], ['/w/a.jpg'],
  );
  assert.equal(ctx.pickForScreens()['DP-4'], '/w/clip.mp4');
  // No deal consumed: an explicit pin never touches the queue.
  assert.equal(ctx.dealScript.length, 1);
});

test('single mode with no pin and no still to deal leaves the video playing', () => {
  const ctx = pickContext(
    { 'DP-4': singleCfg(''), 'HDMI-A-2': singleCfg('/w/hdmi.jpg') },
    { 'DP-4': '/w/clip.mp4', 'HDMI-A-2': '/w/hdmi.jpg' },
    ['/w/clip.mp4'], ['/w/clip.mp4'],
  );
  const picks = ctx.pickForScreens();
  assert.equal('DP-4' in picks, false);
  assert.equal(picks['HDMI-A-2'], '/w/hdmi.jpg');
});

test('reconcile re-sets an unchanged video pick; normal sync still skips it', () => {
  const ctx = backgroundContext({
    suspendedOutputs: { 'DP-4': true },
    displayedMap: { 'DP-4': '/w/clip.mp4' },
  });
  ctx.syncHweForPicks({ 'DP-4': '/w/clip.mp4' });
  assert.deepEqual(ctx.hweCalls, []);
  ctx.reconcileHweForPicks({ 'DP-4': '/w/clip.mp4' });
  assert.deepEqual(ctx.hweCalls, [['set', 'DP-4', '/w/clip.mp4']]);
  assert.equal(ctx.suspendedOutputs['DP-4'], true);
});

test('reconcile stops a suspended output whose new pick is a still', () => {
  const ctx = backgroundContext({
    suspended: true,
    suspendedOutputs: { 'DP-4': true },
    displayedMap: { 'DP-4': '/w/clip.mp4' },
  });
  ctx.reconcileHweForPicks({ 'DP-4': '/w/a.jpg', 'HDMI-A-2': '/w/b.jpg' });
  assert.deepEqual(ctx.hweCalls, [['stop', 'DP-4', '']]);
  // The stop is still in flight (async): the global suspend must NOT
  // clear until the stop lands and the still is actually showing.
  assert.equal(ctx.suspended, true);
  // Stop lands, transition committed: clearing the last suspended output
  // clears the global suspend too.
  ctx.displayedMap = { 'DP-4': '/w/a.jpg', 'HDMI-A-2': '/w/b.jpg' };
  ctx.setSuspendedOutput('DP-4', false);
  // deepEqual against a fresh {} fails across the vm context boundary
  // (different prototype), so compare keys instead.
  assert.equal(Object.keys(ctx.suspendedOutputs).length, 0);
  assert.equal(ctx.suspended, false);
});

test('global suspended clears only when nothing is video-suspended', () => {
  const ctx = backgroundContext({
    suspended: true,
    suspendedOutputs: {},
    displayedMap: { 'DP-4': '/w/a.jpg', 'HDMI-A-2': '/w/b.jpg' },
    incomingMap: {},
  });
  ctx.maybeClearGlobalSuspend();
  assert.equal(ctx.suspended, false);

  // A video still showing anywhere blocks the clear.
  ctx.suspended = true;
  ctx.displayedMap = { 'DP-4': '/w/clip.mp4', 'HDMI-A-2': '/w/b.jpg' };
  ctx.maybeClearGlobalSuspend();
  assert.equal(ctx.suspended, true);
  ctx.displayedMap = { 'DP-4': '/w/a.jpg', 'HDMI-A-2': '/w/b.jpg' };
  ctx.incomingMap = { 'HDMI-A-2': '/w/clip.mp4' };
  ctx.maybeClearGlobalSuspend();
  assert.equal(ctx.suspended, true);

  // A suspended output blocks the clear even with no video showing.
  ctx.incomingMap = {};
  ctx.suspendedOutputs = { 'DP-4': true };
  ctx.maybeClearGlobalSuspend();
  assert.equal(ctx.suspended, true);
});

test('modesChanged reports a mode change exactly once', () => {
  const service = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  const m = service.match(/  function modesChanged\([^]*?\n  \}/);
  assert.ok(m, 'Background.qml defines modesChanged');
  let modes = { 'DP-4': 'shuffle', 'HDMI-A-2': 'shuffle' };
  const ctx = {
    lastModes: {},
    screenNames: () => Object.keys(modes),
    configFor: (name) => ({ mode: modes[name] }),
  };
  vm.createContext(ctx);
  vm.runInContext(m[0], ctx);
  assert.equal(ctx.modesChanged(), true);
  assert.equal(ctx.modesChanged(), false);
  modes = { 'DP-4': 'single', 'HDMI-A-2': 'shuffle' };
  assert.equal(ctx.modesChanged(), true);
  assert.equal(ctx.modesChanged(), false);
});

function pinCurrentContext(shown, folder) {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  const grab = (name) => {
    const m = widget.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
    assert.ok(m, 'BarWidget.qml defines ' + name);
    return m[0];
  };
  const ctx = {
    editingKey: 'DP-4',
    screenPicks: { 'DP-4': shown },
    current: { folder },
    persistCalls: [],
    root: { persistDisplay: (k, v) => { ctx.persistCalls.push([k, v]); } },
  };
  vm.createContext(ctx);
  vm.runInContext(grab('currentShown') + '\n' + grab('isVideoPath') + '\n' + grab('pinCurrent'), ctx);
  // pinCurrent calls root.isVideoPath and root.persistDisplay; the extracted
  // isVideoPath lives on the context, so wire it onto root.
  ctx.root.isVideoPath = ctx.isVideoPath;
  return ctx;
}

test('pinCurrent refuses to pin a video', () => {
  const video = pinCurrentContext('/w/clip.mp4', '/w');
  assert.equal(video.pinCurrent(), '');
  assert.deepEqual(video.persistCalls, []);
  const still = pinCurrentContext('/w/a.jpg', '/w');
  assert.equal(still.pinCurrent(), '/w/a.jpg');
  assert.deepEqual(still.persistCalls, [['pinned', '/w/a.jpg']]);
});

test('mode switch to Single never pins a video', () => {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  assert.match(widget, /if \(shown !== "" && !root\.isVideoPath\(shown\)\) changes\.pinned = shown/);
  assert.match(widget, /visible: root\.current\.mode === "single" && root\.current\.pinned === "" && root\.currentShown\(\) !== "" && !root\.isVideoPath\(root\.currentShown\(\)\)/);
});

// --- Stretch fit mode -------------------------------------------------------

function qmlDeclaration(file, name) {
  const source = readFileSync(new URL('../' + file, import.meta.url), 'utf8');
  const m = source.match(new RegExp('  function ' + name + '\\([^]*?\\n  \\}'));
  assert.ok(m, file + ' defines ' + name);
  return m[0];
}

function backgroundConfigContext(displayConfig, perDisplayConfig) {
  const ctx = {
    displayConfig,
    perDisplayConfig,
    setting: (_key, fallback) => fallback,
    expandHome: (p) => p,
  };
  vm.createContext(ctx);
  vm.runInContext(qmlDeclaration('Background.qml', 'rawConfigFor') + '\n'
    + qmlDeclaration('Background.qml', 'configFor'), ctx);
  return ctx;
}

test('a saved Stretch fit loads and an unknown fit falls back to Zoom', () => {
  assert.equal(backgroundConfigContext({ all: { folder: '/w', scaling: 'stretch' } }, false).configFor('DP-4').scaling, 'stretch');
  assert.equal(backgroundConfigContext({ all: { folder: '/w', scaling: 'fitWidth' } }, false).configFor('DP-4').scaling, 'fitWidth');
  assert.equal(backgroundConfigContext({ all: { folder: '/w', scaling: 'not-a-mode' } }, false).configFor('DP-4').scaling, 'zoom');
});

test('Stretch resolves to the whole box, discarding aspect', () => {
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext(qmlDeclaration('Background.qml', 'scaledW') + '\n'
    + qmlDeclaration('Background.qml', 'scaledH'), ctx);
  assert.equal(ctx.scaledW('stretch', 100, 50, 400, 300), 400);
  assert.equal(ctx.scaledH('stretch', 100, 50, 400, 300), 300);
  // The single-axis fits keep their aspect-correct math.
  assert.equal(ctx.scaledW('fitHeight', 100, 50, 400, 300), 600);
  assert.equal(ctx.scaledH('fitWidth', 100, 50, 400, 300), 200);
});

test('Stretch is offered beside the other fit modes', () => {
  const widget = readFileSync(new URL('../BarWidget.qml', import.meta.url), 'utf8');
  const block = widget.match(/readonly property var scalingOptions: (\[[^]*?\n  \])/);
  assert.ok(block, 'BarWidget.qml defines scalingOptions');
  const ctx = {};
  vm.createContext(ctx);
  vm.runInContext('var scalingOptions = ' + block[1] + ';\n'
    + qmlDeclaration('BarWidget.qml', 'scalingLabels') + '\n'
    + qmlDeclaration('BarWidget.qml', 'scalingLabelFor') + '\n'
    + qmlDeclaration('BarWidget.qml', 'scalingKeyFor'), ctx);
  assert.ok(ctx.scalingLabels().includes('Stretch'));
  assert.equal(ctx.scalingLabelFor('stretch'), 'Stretch');
  assert.equal(ctx.scalingKeyFor('Stretch'), 'stretch');
});

test('Stretch persists per display with the existing fit setting', () => {
  const ctx = wallcraftContext({
    'DP-4': { folder: '/w', recursive: true, mode: 'shuffle', pinned: '', scaling: 'zoom' },
  }, 'DP-4', {});
  ctx.persistDisplay('scaling', 'stretch');
  ctx.drainSaves();
  assert.equal(ctx.shellJson.displayConfig['DP-4'].scaling, 'stretch');
  assert.equal(ctx.configFor('DP-4').scaling, 'stretch');
});

test('fit modes map to the names HWE accepts', () => {
  const hweFitFor = qmlFunction('Background.qml', 'hweFitFor');
  assert.equal(hweFitFor('fitHeight'), 'fill-vertical');
  assert.equal(hweFitFor('fitWidth'), 'fill-horizontal');
  for (const key of ['zoom', 'stretch', 'actual']) assert.equal(hweFitFor(key), key);
  assert.equal(hweFitFor('not-a-mode'), 'zoom');
});

test('a locked display keeps its setting', () => {
  assert.equal(backgroundConfigContext({ all: { folder: '/w', locked: true } }, false).configFor('DP-4').locked, true);
  assert.equal(backgroundConfigContext({ all: { folder: '/w' } }, false).configFor('DP-4').locked, false);
});

test('rapid video sets for one output coalesce to the newest', () => {
  const ctx = { hweQueue: [], drainHwe() {} };
  vm.createContext(ctx);
  vm.runInContext(qmlDeclaration('Background.qml', 'hweEnqueue'), ctx);
  ctx.hweEnqueue('set', 'DP-4', '/a.mp4');
  ctx.hweEnqueue('set', 'DP-4', '/b.mp4');
  ctx.hweEnqueue('stop', 'DP-4', '');
  ctx.hweEnqueue('set', 'HDMI-A-2', '/c.mp4');
  // Objects made in the vm context have their own prototypes; compare data.
  assert.equal(JSON.stringify(ctx.hweQueue), JSON.stringify([
    { cmd: 'set', output: 'DP-4', path: '/b.mp4' },
    { cmd: 'stop', output: 'DP-4', path: '' },
    { cmd: 'set', output: 'HDMI-A-2', path: '/c.mp4' },
  ]));
});

test('the background still decodes at the drawn box, not at full size', () => {
  const bg = readFileSync(new URL('../Background.qml', import.meta.url), 'utf8');
  assert.match(bg, /readonly property bool bounded: panel\.scaling !== "actual" && naturalAspect > 0/);
  assert.match(bg, /sourceSize\.width: bounded \? Math\.round\(Math\.max\(parent\.width, parent\.height \* naturalAspect\) \* deviceScale\) : 0/);
  assert.match(bg, /sourceSize\.height: bounded \? Math\.round\(Math\.max\(parent\.height, parent\.width \/ naturalAspect\) \* deviceScale\) : 0/);
});
