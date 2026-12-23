// Compare the native card move with ProseMirror's internal drop handler.
require('./original-editor-runtime').install(process.env.NODE_PATH);
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {execFileSync} = require('node:child_process');
const {Schema} = require('@tiptap/pm/model');
const {EditorState, NodeSelection} = require('@tiptap/pm/state');
const {dropPoint} = require('@tiptap/pm/transform');
const schema = new Schema(require('./editor-schema')());
const n = (type, ...children) => schema.node(type, null, children);
const paragraph = () => n('paragraph', schema.text('正文 abc'));
const card = type => schema.node(type, {id: type, width: 417, label: '附件', src: 'assets/a.png', href: 'attachments/a.pdf'});
const cases = [], expected = [];
for (const type of ['image', 'kangarooPdf', 'kangarooVideo', 'kangarooAttachment']) {
  const media = card(type);
  const list = (...more) => n('bulletList', n('listItem', paragraph(), ...more));
  const table = (...content) => n('table', n('tableRow', n('tableCell', ...content), n('tableCell', paragraph())));
  for (const blocks of [
    [media, paragraph(), n('heading', schema.text('标题')), n('codeBlock', schema.text('let x = 1'))],
    [paragraph(), media, card(type === 'image' ? 'kangarooVideo' : 'image'), paragraph()],
    [n('blockquote', media), paragraph()],
    [n('blockquote', paragraph(), media), list(), paragraph()],
    [list(media), n('blockquote', paragraph()), paragraph()],
    [table(media), paragraph()],
    [paragraph(), table(paragraph(), media), list()],
    [media, table(paragraph()), list(), paragraph()],
  ]) {
    const doc = n('doc', ...blocks);
    let from;
    doc.descendants((node, pos) => { if (node === media) from = pos; });
    const selection = NodeSelection.create(doc, from);
    const state = EditorState.create({doc, selection});
    const source = doc.resolve(from);
    const indices = Array.from({length: source.depth + 1}, (_, i) => source.index(i));
    for (let to = 0; to <= doc.content.size; ++to) {
      const target = dropPoint(doc, to, selection.content());
      assert.notEqual(target, null);
      const tr = state.tr;
      if (target !== from && target !== from + media.nodeSize) {
        tr.deleteSelection();
        const mapped = tr.mapping.map(target);
        tr.replaceRangeWith(mapped, mapped, media);
      }
      tr.doc.check();
      let position;
      tr.doc.descendants((node, pos) => { if (node === media) position = pos; });
      assert.notEqual(position, undefined);
      cases.push({operation: 'moveMedia', document: doc, path: indices, to});
      expected.push({document: tr.doc, position});
    }
  }
}
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-card-move-'));
try {
  const input = path.join(root, 'input.json'), output = path.join(root, 'output.json');
  fs.writeFileSync(input, JSON.stringify(cases));
  execFileSync(path.resolve(__dirname, '../.build/debug/KangarooCoreChecks'), ['--document-cases', input, output]);
  const results = JSON.parse(fs.readFileSync(output));
  assert.equal(results.length, cases.length);
  results.forEach((result, index) => {
    const label = 'Move ' + index + ' ' + JSON.stringify(cases[index]);
    assert.ok(!result.error, label + ' ' + result.error);
    assert.deepEqual(schema.nodeFromJSON(result.document).toJSON(), expected[index].document.toJSON(), label);
    assert.equal(result.position, expected[index].position, label);
  });
  console.log('PASS ' + cases.length + ' media moves match editor drop points, document content and card positions.');
} finally {
  fs.rmSync(root, {recursive: true, force: true});
}
