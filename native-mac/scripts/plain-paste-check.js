const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const vm = require('node:vm');
const {execFileSync} = require('node:child_process');

const source = fs.readFileSync(path.join(process.env.KANGAROO_ORIGINAL_EDITOR_ROOT ||
  path.resolve(__dirname, '../..'), 'wysiwyg-editor.js'), 'utf8');
function functions(start, end) {
  const a = source.indexOf('function ' + start + '(');
  const b = source.indexOf('function ' + end + '(', a);
  assert(a >= 0 && b > a);
  return source.slice(a, b);
}
const create = vm.runInNewContext(functions('isEscapedCharacter', 'readBlockMathTokenAtStart')
  + functions('createInlineMathPasteContent', 'insertPlainTextIntoEditor') + '\ncreatePlainTextPasteBlocks');
const math = type => ({create: attrs => ({type, attrs})});
const schema = {
  text: text => ({type: 'text', text}),
  nodes: {paragraph: {create: (_, content) => ({type: 'paragraph', content: content || []})},
    kangarooInlineMath: math('kangarooInlineMath'), kangarooBlockMath: math('kangarooBlockMath')}
};
const pieces = ['', '中文🙂', '# literal', '*_**', '$x$', ' $ a $', '$$', '$$f$$', '$$ $ $',
  '\\[a\\]', '\\(', '\\)', '\\(y\\)', '\\$1', '\\\\$ab$', '$ $', '\\[', '\\]', '$a\\$b$', 'x\ry', '\r\n', '\n\n'];
const samples = ['$$\r\nx+y\r\nz\r\n$$', '字\n\\[\n a\n b\n\\]\n尾', '$x\\(y$ \\(z\\)'];
for (const a of pieces) for (const b of pieces) for (const sep of ['', '\n', ' \r\n ']) samples.push(a + sep + b);
const tmp = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-paste-'));
try {
  const input = path.join(tmp, 'input.json'), output = path.join(tmp, 'output.json');
  fs.writeFileSync(input, JSON.stringify(samples));
  execFileSync(path.resolve(__dirname, '../.build/debug/KangarooCoreChecks'), ['--plain-paste-cases', input, output]);
  const results = JSON.parse(fs.readFileSync(output));
  assert.equal(samples.length, results.length);
  samples.forEach((text, i) => {
    const content = create(schema, text.replace(/\r\n?/g, '\n'));
    const expected = {content, openStart: +(content[0].type === 'paragraph'), openEnd: +(content.at(-1).type === 'paragraph')};
    assert.deepEqual(results[i], JSON.parse(JSON.stringify(expected)), JSON.stringify(text));
  });
  console.log('PASS', samples.length, 'plain and Markdown clipboard samples match editor formula parsing.');
} finally {
  fs.rmSync(tmp, {recursive: true, force: true});
}
