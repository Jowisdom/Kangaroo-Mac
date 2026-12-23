const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const { spawn, spawnSync } = require('node:child_process');
const { once } = require('node:events');
const { setTimeout: delay } = require('node:timers/promises');
const storage = require('../../bundle-storage');

async function checkRecovery(binary) {
  const parent = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-recovery-'));
  const bundle = path.join(parent, 'test.kangaroo');
  storage.commitBundleFilesSync({ folderPath: bundle, documentJson: {
    type: 'doc', content: [{ type: 'paragraph', content: [{ type: 'text', text: 'Fixture' }] }]
  }, markdown: 'Fixture\n', manifest: { documentId: 'draft-test' } });
  const child = spawn(binary, ['--ui-smoke', '--draft-recovery-seed', bundle], { stdio: 'inherit' });
  const finished = once(child, 'exit');
  try {
    const deadline = Date.now() + 25000;
    while (!fs.existsSync(path.join(parent, 'ready'))) {
      assert.equal(child.exitCode, null, 'Draft preparation failed');
      assert.equal(child.signalCode, null);
      assert(Date.now() < deadline, 'Draft checkpoint timeout');
      await delay(50);
    }
    child.kill('SIGKILL');
    assert.equal((await finished)[1], 'SIGKILL');
    const backups = path.join(parent, 'Drafts');
    const origins = [];
    for (const folder of fs.readdirSync(backups)) {
      const checkpoint = path.join(backups, folder, 'draft.json');
      if (!fs.existsSync(checkpoint)) continue;
      const state = JSON.parse(fs.readFileSync(checkpoint, 'utf8'));
      if (!state.origin) continue;
      assert.equal(state.version, 2);
      assert.equal(fs.statSync(path.dirname(checkpoint)).mode & 0o077, 0);
      assert.ok(!JSON.stringify(state.origin).includes(parent), 'No original path in a recovery record');
      origins.push(state.origin.name);
    }
    assert.deepEqual(origins.sort(), ['test.kangaroo', '草稿.md', '已发布.kangaroo'].sort());
    const result = spawnSync(binary, ['--ui-smoke', '--draft-recovery-only', bundle],
      { encoding: 'utf8', timeout: 30000 });
    assert.equal(result.status, 0, result.stdout + result.stderr);
    const recovered = storage.inspectBundleFilesSync(path.join(parent, '恢复.kangaroo'));
    assert.equal(recovered.ok, true);
    assert.equal(JSON.parse(recovered.documentText).future, true);
    const local = storage.inspectBundleFilesSync(path.join(parent, '抢救副本.kangaroo'));
    const external = storage.inspectBundleFilesSync(path.join(parent, '已发布.kangaroo'));
    assert.ok(local.ok && external.ok);
    assert.equal(JSON.parse(local.documentText).content[0].content[0].text, '保存失败仍可找回');
    assert.equal(JSON.parse(external.documentText).content[0].content[0].text, '外部新文档');
    process.stdout.write(result.stdout);
  } finally {
    if (child.exitCode === null && child.signalCode === null) {
      child.kill('SIGKILL');
      await finished;
    }
    fs.rmSync(parent, { recursive: true, force: true });
  }
}
checkRecovery(process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname, '../.build/debug/KangarooNative'))
  .catch(error => { console.error(error); process.exitCode = 1; });
