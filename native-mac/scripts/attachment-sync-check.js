// Exercise real process boundaries, file events and automatic saves.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawnSync } = require('node:child_process');
const storage = require('../../bundle-storage');

const binary = process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname, '../.build/debug/KangarooNative');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-sync-'));
const root = path.join(temp, 'Test.kangaroo');
const file = name => path.join(root, 'attachments', name);
const move = (a, b) => fs.renameSync(file(a), file(b));
const card = (id, name) => ({
  type: 'kangarooAttachment',
  attrs: { id, href: 'attachments/' + encodeURI(name), label: path.basename(name) }
});

function check(stage, name, folder = 'Folder', child = folder + '/child.txt') {
  const paths = [name, name, folder, child];
  const run = spawnSync(binary, ['--ui-smoke', '--attachment-sync-only', root], {
    encoding: 'utf8', timeout: 30000,
    env: { ...process.env, KANGAROO_SYNC_STAGE: stage, KANGAROO_SYNC_PATHS: paths.join('|') }
  });
  assert.equal(run.status, 0, [stage, run.signal, run.error, run.stdout, run.stderr].join('\n'));
  const result = storage.inspectBundleFilesSync(root);
  assert.ok(result.ok);
  const doc = JSON.parse(result.documentText);
  const cards = doc.content.filter(n => n.type === 'kangarooAttachment');
  assert.deepEqual(cards.map(n => n.attrs.id), ['one', 'two', 'folder', 'child']);
  assert.deepEqual(cards.map(n => decodeURIComponent(n.attrs.href)), paths.map(p => 'attachments/' + p));
  assert.deepEqual(cards.map(n => n.attrs.label), paths.map(p => path.basename(p)));
  assert.equal(decodeURIComponent(doc.content[0].content[0].marks[0].attrs.href), 'attachments/' + name);
  if (stage !== 'ambiguous') assert.equal(fs.readFileSync(file(name), 'utf8'), 'original');
  assert.equal(fs.readFileSync(file(child), 'utf8'), 'nested');
  console.log(run.stdout.trim());
  return result.manifest.revision;
}


// Documents written before the local index existed can have a saved file ID.
function legacyCase(late) {
  const folder = fs.mkdtempSync(path.join(temp, 'legacy-')) + '/Legacy.kangaroo';
  const attachments = path.join(folder, 'attachments');
  fs.mkdirSync(attachments, { recursive: true });
  const first = path.join(attachments, '候选一.txt');
  fs.writeFileSync(first, 'original');
  fs.writeFileSync(path.join(attachments, '候选二.txt'), 'original');
  const stat = fs.statSync(first);
  const names = ['one', 'two'].map(id => {
    const node = card(id, 'old.txt');
    node.attrs.identity = stat.dev + ':' + stat.ino;
    return node;
  });
  storage.commitBundleFilesSync({folderPath:folder, documentJson:{type:'doc',content:[
    {type:'paragraph'}, ...names, {type:'paragraph'}
  ]}, markdown:'\n', manifest:{documentId:'attachment-sync-check'}});
  if (late) {
    const earlier = new Date(stat.birthtimeMs - 60000);
    fs.utimesSync(path.join(folder,'document.json'), earlier, earlier);
  }
  const run = spawnSync(binary, ['--ui-smoke', '--attachment-sync-only', folder], {
    encoding:'utf8', timeout:30000,
    env:{...process.env,KANGAROO_SYNC_STAGE:late ? 'ambiguous' : 'legacy',
      KANGAROO_SYNC_PATHS:'候选一.txt|候选一.txt'}
  });
  assert.equal(run.status, 0, run.stderr + run.stdout);
  const result = storage.inspectBundleFilesSync(folder);
  const nodes = JSON.parse(result.documentText).content.filter(n => n.type === 'kangarooAttachment');
  assert.deepEqual(nodes.map(n => decodeURIComponent(n.attrs.href)),
    Array(2).fill('attachments/' + (late ? 'old.txt' : '候选一.txt')));
  console.log('PASS legacy attachment ID', late ? 'reject newer file' : 'recover original');
}


try {
  legacyCase(false);
  legacyCase(true);
  fs.mkdirSync(file('Folder'), { recursive: true });
  fs.writeFileSync(file('A.txt'), 'original');
  fs.writeFileSync(file('Folder/child.txt'), 'nested');
  const link = { type: 'link', attrs: { href: 'attachments/A.txt' } };
  const documentJson = { type: 'doc', content: [
    { type: 'paragraph', content: [{ type: 'text', text: 'link', marks: [link] }] },
    card('one', 'A.txt'), card('two', 'A.txt'), card('folder', 'Folder'),
    card('child', 'Folder/child.txt'), { type: 'paragraph' }
  ] };
  const before = storage.commitBundleFilesSync({
    folderPath: root, documentJson, markdown: 'link\n', manifest: { documentId: 'attachment-sync-check' }
  });
  assert.equal(check('baseline', 'A.txt'), before.manifest.revision);
  check('editor', '编辑 #%.txt');
  move('编辑 #%.txt', '重启.txt');
  move('Folder', '目录');
  const revision = check('offline', '重启.txt', '目录');
  assert.equal(check('reopen', '重启.txt', '目录'), revision);
  check('watch', '实时.txt', '目录');
  assert.equal(fs.readFileSync(file('重启.txt'), 'utf8'), 'replacement');
  check('tab', '切回.txt', '目录');
  move('切回.txt', '候选一.txt');
  fs.linkSync(file('候选一.txt'), file('候选二.txt'));
  check('ambiguous', '切回.txt', '目录');
  fs.unlinkSync(file('候选二.txt'));
  check('resolved', '候选一.txt', '目录');
  move('候选一.txt', '临时.txt');
  move('目录/child.txt', '候选一.txt');
  move('临时.txt', '目录/child.txt');
  check('swap', '目录/child.txt', '目录', '候选一.txt');
  assert.equal(fs.readFileSync(file('重启.txt'), 'utf8'), 'replacement');
  check('stale-cleanup', '目录/child.txt', '目录', '候选一.txt');
} finally {
  fs.rmSync(temp, { recursive: true, force: true });
}
