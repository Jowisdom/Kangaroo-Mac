// Development only. The installed app generates both formats using native code.
const assert = require('node:assert/strict');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const {spawnSync} = require('node:child_process');
const storage = require('../../bundle-storage');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'native-export-check-'));
const bundle = path.join(root, 'Fixture.kangaroo');
storage.commitBundleFilesSync({folderPath: bundle, documentJson: {type: 'doc', content: [{type: 'paragraph'}]}, markdown: '', manifest: {documentId: 'export-fixture'}});
const binary = process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname, '../.build/debug/KangarooNative');
const result = spawnSync(binary, ['--ui-smoke', '--export-only', bundle], {
  encoding: 'utf8', timeout: 45000, env: {...process.env, KANGAROO_NATIVE_EXPORT_DIR: root},
});
fs.writeFileSync(path.join(root, 'ui.log'), result.stdout + '\n' + result.stderr);
assert.equal(result.status, 0, result.error?.message || result.stdout + result.stderr);
console.log(result.stdout.trim());
const html = fs.readFileSync(path.join(root, 'native-export.html'), 'utf8');
assert.ok(!/<script\b|file:\/\/|<iframe\b/i.test(html));
assert.ok(fs.readFileSync(path.join(root, 'native-export.pdf')).subarray(0, 5).equals(Buffer.from('%PDF-')));

if (process.argv.includes('--browser')) {
  const tables = require('../../table-layout');
  const source = JSON.parse(fs.readFileSync(path.join(root, 'source.json')));
  const expected = tables.collectTableLayouts(source).map(layout => tables.tableLayoutPresentation(layout, layout.widths.length));
  function inspect() {
    const content = document.querySelector('.export-content');
    const darkCell = Array.from(content.querySelectorAll('td')).find(cell => cell.textContent.includes('左列'));
    const explicit = darkCell.querySelector('span[style*="color"]');
    return {
      cellColors: [getComputedStyle(darkCell).backgroundColor, getComputedStyle(darkCell.querySelector('p')).color,
        getComputedStyle(explicit).color],
      text: content.textContent,
      images: Array.from(content.querySelectorAll('img')).map(image => ({width: image.width, naturalWidth: image.naturalWidth, loaded: image.complete && image.naturalWidth > 0})),
      tables: Array.from(content.querySelectorAll('table')).map(table => ({width: table.style.width, minimum: table.style.minWidth, layout: table.style.tableLayout, columns: Array.from(table.querySelectorAll(':scope > colgroup > col')).map(col => col.style.width)})),
      checked: content.querySelectorAll('input[type=checkbox]:checked').length,
      links: Array.from(content.querySelectorAll('a')).map(a => ({href: a.href, text: a.textContent})),
      color: getComputedStyle(document.body).color,
    };
  }
  const electron = process.env.KANGAROO_ELECTRON || '/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron';
  const main = path.join(root, 'browser.cjs'), output = path.join(root, 'browser.json');
  fs.writeFileSync(main, `const {app,BrowserWindow}=require('electron');app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,width:1000,height:1450,webPreferences:{sandbox:true}});await w.loadFile(${JSON.stringify(path.join(root, 'native-export.html'))});await w.webContents.executeJavaScript('Promise.all(Array.from(document.images).map(i=>i.decode().catch(()=>{})))');const r=await w.webContents.executeJavaScript(${JSON.stringify('(' + inspect.toString() + ')()')});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(r));require('fs').writeFileSync(${JSON.stringify(path.join(root, 'native-export-html.png'))},(await w.webContents.capturePage()).toPNG());app.exit(0);}catch(e){console.error(e);app.exit(1);}});`);
  const env = {...process.env}; delete env.ELECTRON_RUN_AS_NODE;
  const browser = spawnSync(electron, [main], {encoding: 'utf8', timeout: 30000, env});
  assert.equal(browser.status, 0, browser.error?.message || browser.stderr);
  const actual = JSON.parse(fs.readFileSync(output));
  assert.equal(actual.color, 'rgb(47, 38, 29)');
  assert.deepEqual(actual.cellColors, ['rgb(18, 52, 86)', 'rgb(255, 255, 255)', 'rgb(255, 206, 135)']);
  assert.equal(actual.checked, 1);
  assert.ok(actual.images.length >= 3 && actual.images.every(image => image.loaded));
  assert.ok(actual.images.slice(1).every(image => image.width < image.naturalWidth));
  assert.ok(actual.links.some(link => link.href === 'https://example.com/export' && link.text === '中文链接'));
  assert.ok(actual.text.includes('分页内容 99'));
  assert.equal(actual.tables.length, expected.length);
  expected.forEach((value, i) => {
    assert.equal(actual.tables[i].layout, 'fixed');
    assert.equal(actual.tables[i].minimum, value.widths.length * 60 + 'px');
    assert.equal(actual.tables[i].width, value.mode === 'fixed' ? value.widths.reduce((a, b) => a + b, 0) + 'px' : '100%');
    actual.tables[i].columns.forEach((width, j) => assert.ok(Math.abs(parseFloat(width) - parseFloat(value.columnStyles[j].split(':')[1])) < .001));
  });
  console.log('PASS browser export rendering and original table-layout oracle: images, formula scale, task status, links, colors and column widths.');
}
console.log('Artifacts:', root);
