// A real workspace launch, restart and offline rename. No fixture note is
// opened in an editor before the very last process.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const storage = require('../../bundle-storage');
const binary = process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname, '../.build/debug/KangarooNative');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-backfill-'));
const root = path.join(temp, 'Workspace');
const index = path.join(temp, 'KangarooAttachmentTests');
const count = () => fs.existsSync(index) ? fs.readdirSync(index).filter(n => n.endsWith('.plist')).length : 0;
function note(name, control = false) {
  const folderPath = path.join(root, name + '.kangaroo');
  const content = [{type:'paragraph'}];
  if (!control) {
    fs.mkdirSync(path.join(folderPath, 'attachments'), {recursive:true});
    fs.writeFileSync(path.join(folderPath, 'attachments', 'A.txt'), 'original');
    content.unshift({type:'kangarooAttachment',attrs:{id:'one',href:'attachments/A.txt',label:'A.txt'}});
  }
  storage.commitBundleFilesSync({folderPath, documentJson:{type:'doc', content}, markdown:'\n',
    manifest:{documentId: control ? 'backfill-control' : 'attachment-sync-check'}});
  return folderPath;
}
function run(file, stage, sync = false) {
  const flag = sync ? '--attachment-sync-only' : '--attachment-backfill-only';
  const result = spawnSync(binary, ['--ui-smoke', flag, file], {timeout:45000, encoding:'utf8',
    env:{...process.env, KANGAROO_ATTACHMENT_TEST_INDEX:index, KANGAROO_BACKFILL_STAGE:stage,
      KANGAROO_SYNC_STAGE:'workspace', KANGAROO_SYNC_PATHS:'退出后.txt'}});
  assert.equal(result.status, 0, [result.error, result.signal, result.stderr, result.stdout].join('\n'));
  console.log(result.stdout.trim());
}
function snapshot() {
  return fs.readdirSync(root, {recursive:true}).flatMap(n => {
    const st = fs.lstatSync(path.join(root, n));
    return st.isFile() ? [[n,st.ino,st.size,st.mtimeMs]] : [];
  }).sort();
}
try {
  const active = note('Active', true);
  const notes = Array.from({length:40}, (_, i) => note('Nested/Note-' + i));
  const target = notes[0];
  note('回收站/Trashed');
  note('.hidden/Hidden');
  const bad = note('Broken');
  fs.writeFileSync(path.join(bad, 'document.json'), '{');
  const unsafe = note('Unsafe');
  fs.unlinkSync(path.join(unsafe, 'attachments/A.txt'));
  fs.symlinkSync(path.join(target, 'attachments/A.txt'), path.join(unsafe, 'attachments/A.txt'));
  const outside = note('../Outside');
  fs.symlinkSync(outside, path.join(root, 'Alias.kangaroo'));
  const before = snapshot();
  run(active, 'cancel');
  assert(count() > 0 && count() <= 8);
  run(active, 'resume');
  assert.equal(count(), notes.length);
  assert.deepEqual(snapshot(), before);
  const old = path.join(target, 'attachments/A.txt');
  const renamed = path.join(target, 'attachments/退出后.txt');
  fs.renameSync(old, renamed);
  fs.writeFileSync(old, 'different file');
  const changed = snapshot();
  run(active, 'repeat');
  assert.deepEqual(snapshot(), changed);
  assert.equal(count(), notes.length);
  run(target, 'open', true);
  const doc = JSON.parse(storage.inspectBundleFilesSync(target).documentText);
  assert.equal(decodeURIComponent(doc.content[0].attrs.href), 'attachments/退出后.txt');
  assert.equal(fs.readFileSync(renamed, 'utf8'), 'original');
  assert.equal(fs.readFileSync(old, 'utf8'), 'different file');
  console.log('PASS old workspace notes, skipped unsafe paths, immutable documents, restart and name reuse');
} finally {
  fs.rmSync(temp, {recursive:true, force:true});
}
