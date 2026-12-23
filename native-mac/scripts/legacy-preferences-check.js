// Exercise both the write-ahead log and the compressed SSTable produced by
// the project's Electron version. Never open an installed Kangaroo profile.
const fs = require('node:fs')
const path = require('node:path')
const os = require('node:os')
const assert = require('node:assert/strict')
const {execFileSync} = require('node:child_process')
if (process.versions.electron) {
  const {app, BrowserWindow} = require('electron')
  const profile = process.argv[2]
  app.setPath('userData', profile)
  app.whenReady().then(async () => {
    const win = new BrowserWindow({show: false})
    const page = path.join(profile, 'index.html')
    fs.writeFileSync(page, '<!doctype html><html></html>')
    await win.loadFile(page)
    if (process.argv[3] === 'write') {
      await win.webContents.executeJavaScript('(' + function () {
        const set = (key, value) => localStorage.setItem(key, value)
        set('codex.app.language.v1', 'zh')
        set('codex.workspace.root.v1', '/tmp/测试📁')
        set('codex.editor.tabs.pinned.v1', JSON.stringify(['/tmp/中文.md','/tmp/中文.md']))
        set('codex.theme.settings.v1', 'dark-ocean')
        for (let i = 0; i < 180; i++) set('noise' + i, 'abc'.repeat(12000))
        set('codex.app.language.v1', 'en')
        localStorage.removeItem('codex.theme.settings.v1')
        set('codex.todo.panel.v1', JSON.stringify({view:'date', sort:'status', hideCompleted:true, dateFilter:'overdue'}))
      }.toString() + ')()')
    } else {
      await win.webContents.executeJavaScript('localStorage.length')
    }
    await new Promise(resolve => setTimeout(resolve, 2300))
    app.quit()
  }).catch(error => { console.error(error); app.exit(1) })
} else {
  const electron = process.env.KANGAROO_ELECTRON || require('electron')
  const app = process.argv[2] || path.resolve(__dirname, '../.build/debug/KangarooNative')
  const profile = fs.mkdtempSync(path.join(os.tmpdir(), 'native-migration-'))
  const storage = path.join(profile, 'Local Storage', 'leveldb')
  const snapshot = () => fs.readdirSync(storage).sort().map(name => fs.readFileSync(path.join(storage, name)))
  const check = () => execFileSync(app, ['--check-legacy-profile', profile], {encoding: 'utf8'})
  try {
    for (const mode of ['write', 'compact']) {
      execFileSync(electron, [__filename, profile, mode], {timeout: 30000})
      const before = snapshot()
      console.log(check().trim())
      assert.deepEqual(snapshot(), before)
    }
    const table = fs.readdirSync(storage).find(name => name.endsWith('.ldb'))
    assert.ok(table, 'expected a compacted table')
    const file = path.join(storage, table)
    const bytes = fs.readFileSync(file)
    bytes[7] ^= 1
    fs.writeFileSync(file, bytes)
    assert.throws(check)
    console.log('PASS corrupted table rejected and legacy storage unchanged by import')
  } finally {
    fs.rmSync(profile, {recursive:true, force:true})
  }
}
