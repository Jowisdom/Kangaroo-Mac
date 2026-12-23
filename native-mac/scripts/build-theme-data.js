// Development-only CSS oracle. Generated RGBA data is consumed by native AppKit.
const fs = require('node:fs');
const path = require('node:path');
const {app, BrowserWindow} = require('electron');

// Executed inside an isolated renderer. A canvas resolves color-mix and alpha to sRGB bytes.
function measure(options) {
  const keys = [
    'bg-start', 'bg-end', 'chrome', 'chrome-border', 'panel', 'panel-strong', 'panel-soft', 'panel-hover',
    'text', 'text-soft', 'text-muted', 'accent', 'accent-strong', 'accent-contrast', 'button-bg',
    'button-hover', 'button-border', 'danger', 'menu-bg', 'modal-overlay', 'menu-hover',
    'sidebar-bg-start', 'sidebar-bg-end', 'sidebar-tab-active-start', 'sidebar-tab-active-end',
    'editor-bg-start', 'editor-bg-end', 'editor-text', 'tab-strip-bg-start', 'tab-strip-bg-end',
    'preview-link', 'preview-blockquote-border', 'preview-inline-code-bg', 'preview-pre-bg',
    'preview-pre-text', 'active-line-bg', 'top-bg', 'top-header-bg', 'top-tabs-bg', 'top-active-bg',
    'active-tab-fill', 'top-text', 'top-secondary', 'top-accent', 'top-hover', 'top-border',
    'syntax-code', 'syntax-link', 'accent-warm', 'muted'
  ];
  const expressions = {
    'native-tab-outline': 'color-mix(in srgb, var(--top-accent) 38%, var(--top-border))',
    'native-row-active': 'var(--light-accent-soft, var(--active-tab-fill))',
    'native-row-active-hover': 'var(--light-accent-hover, var(--active-tab-fill))',
    'native-dialog-input-focus': 'color-mix(in srgb, var(--accent) 42%, var(--button-border) 58%)',
    'native-table-header-bg': 'color-mix(in srgb, var(--accent) 9%, var(--panel-soft))',
    'native-table-border': 'var(--preview-divider, var(--button-border))',
    'native-media-bg': 'color-mix(in srgb, var(--panel-soft) 94%, white 6%)',
    'native-media-border': 'color-mix(in srgb, var(--button-border) 72%, transparent 28%)',
    'native-toolbar-bg': 'color-mix(in srgb, var(--editor-bg-start) 94%, var(--sidebar-bg-start))',
    'native-code-bg': 'color-mix(in srgb, var(--panel-strong) 92%, transparent 8%)',
    'native-inline-code-bg': 'color-mix(in srgb, var(--panel-soft) 84%, transparent 16%)'
  };
  const probe = document.getElementById('probe');
  const ctx = document.getElementById('color').getContext('2d', {willReadFrequently: true});
  function rgba(expression) {
    probe.style.color = expression;
    ctx.clearRect(0, 0, 1, 1);
    ctx.fillStyle = getComputedStyle(probe).color;
    ctx.fillRect(0, 0, 1, 1);
    return Array.from(ctx.getImageData(0, 0, 1, 1).data, byte => byte / 255);
  }
  return options.map(theme => {
    document.documentElement.dataset.theme = theme.id;
    const colors = {};
    for (const key of keys) colors[key] = rgba('var(--' + key + ')');
    for (const side of ['left', 'right']) {
      document.getElementById(side === 'left' ? 'sidebar' : 'right-sidebar').appendChild(probe);
      for (const key of ['text', 'text-soft', 'text-muted', 'sidebar-bg-start', 'sidebar-bg-end']) {
        colors[side + '-' + key] = rgba('var(--' + key + ')');
      }
    }
    document.body.appendChild(probe);
    for (const [key, expression] of Object.entries(expressions)) colors[key] = rgba(expression);
    return {...theme, colors};
  });
}

app.whenReady().then(async () => {
  const root = process.env.KANGAROO_ORIGINAL_EDITOR_ROOT;
  const read = name => root ? fs.readFileSync(path.join(root, name), 'utf8')
    : require('node:child_process').execFileSync('git', ['show', 'v3.0:' + name],
        {cwd: __dirname, encoding: 'utf8', maxBuffer: 10 * 1024 * 1024});
  const html = read('index.html');
  const css=[...html.matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m=>m[1]).join('\n')+'\n'+['editor-toolbar.css','top-chrome.css'].map(read).join('\n');
  const options=[...html.match(/<select id="settings-theme">([\s\S]*?)<\/select>/)[1].matchAll(/value="([^"]+)">([^<]+)</g)].map(m=>({id:m[1],name:m[2]}));
  const window = new BrowserWindow({show: false, webPreferences: {sandbox: true, contextIsolation: true}});
  const markup = '<style>' + css + '</style><body class="is-macos"><div id="sidebar"></div>' +
    '<div id="right-sidebar"></div><span id="probe"></span><canvas id="color" width="1" height="1"></canvas></body>';
  await window.loadURL('data:text/html;charset=utf-8,' + encodeURIComponent(markup));
  const output = await window.webContents.executeJavaScript('(' + measure + ')(' + JSON.stringify(options) + ')');
  const target = path.resolve(__dirname, '../Sources/KangarooCore/Resources/Themes.json');
  fs.writeFileSync(target, JSON.stringify(output, null, 2) + '\n');
  console.log('Exported', output.length, 'macOS theme palettes with', Object.keys(output[0].colors).length, 'computed CSS colors each.');
  app.quit();
}).catch(error => { console.error(error); app.exit(1); });
