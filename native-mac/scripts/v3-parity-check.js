// Run the same native binary against the v3.0 editor without switching branches.
// The existing oracles resolve editor modules relative to their own directory.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const root = path.resolve(__dirname, '../..');
const binary = path.resolve(__dirname, '../.build/debug/KangarooCoreChecks');
fs.accessSync(binary, fs.constants.X_OK);
const git = (...args) => execFileSync('git', args, {cwd: root, maxBuffer: 10 * 1024 * 1024});
const commit = git('rev-parse', '--verify', 'v3.0^{commit}').toString().trim();
const source = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-v3-'));
const env = {...process.env, NODE_PATH: process.env.NODE_PATH || path.join(root, 'node_modules'),
  KANGAROO_ELECTRON: process.env.KANGAROO_ELECTRON || require('electron'),
  KANGAROO_ORIGINAL_EDITOR_ROOT: source};
const native = path.join(source, 'native-mac');
const scripts = path.join(native, 'scripts');
const resources = 'Sources/KangarooCore/Resources';
const run = (program, ...args) => execFileSync(program, args, {env, cwd: root, stdio: 'inherit'});
try {
  console.log('Checking v3.0 at', commit);
  for (const name of git('ls-tree', '--name-only', commit).toString().split('\n')) {
    if (/^[\w.-]+\.(js|css|html|json)$/.test(name)) {
      fs.writeFileSync(path.join(source, name), git('show', commit + ':' + name));
    }
  }
  fs.mkdirSync(scripts, {recursive: true});
  fs.mkdirSync(path.join(native, resources), {recursive: true});
  fs.mkdirSync(path.join(native, '.build/debug'), {recursive: true});
  fs.symlinkSync(binary, path.join(native, '.build/debug/KangarooCoreChecks'));
  fs.symlinkSync(path.join(path.dirname(binary), 'KangarooNative'), path.join(native, '.build/debug/KangarooNative'));
  const checks = ['html', 'link', 'link-target', 'save-title', 'attachment-name', 'attachment-rename',
    'trash', 'trash-removal', 'markdown', 'plain-paste', 'media-move', 'markdown-import', 'search',
    'block', 'document', 'table', 'table-clipboard', 'table-tab', 'table-structure'];
  for (const file of ['original-editor-runtime', 'editor-schema', 'build-language-data', 'build-theme-data',
    ...checks.map(name => name + '-check')]) {
    fs.copyFileSync(path.join(__dirname, file + '.js'), path.join(scripts, file + '.js'));
  }
  run(process.execPath, path.join(scripts, 'build-language-data.js'));
  run(env.KANGAROO_ELECTRON, path.join(scripts, 'build-theme-data.js'));
  const generated = name => JSON.parse(fs.readFileSync(path.join(native, resources, name), 'utf8'));
  const bundled = name => JSON.parse(fs.readFileSync(path.resolve(__dirname, '..', resources, name), 'utf8'));
  assert.deepEqual(bundled('English.json'), generated('English.json'));
  assert.deepEqual(bundled('Themes.json'), generated('Themes.json'));
  console.log('PASS English strings and all v3.0 macOS theme colors.');
  for (const name of checks) {
    const options = name === 'document' ? ['--range', '--actual'] : [];
    run(process.execPath, path.join(scripts, name + '-check.js'), ...options);
  }
} finally {
  fs.rmSync(source, {recursive: true, force: true});
}
