// Development oracle: check the Swift projection with the existing Markdown parser.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const MarkdownIt = require('markdown-it');
const storage = require('../../bundle-storage');
const parser = new MarkdownIt({html: true});
const text = (value, marks) => ({type: 'text', text: value, ...(marks ? {marks} : {})});
const paragraph = node => ({type: 'paragraph', content: [node]});
const literals = [
  '1. literal numbered line', '- literal bullet', '> not a quote', '---', '***',
  '`literal code` &copy; &amp; <u>tag</u>', '$5 and $$ literal math markers',
  '[literal](attachments/file.pdf)', '![literal](image.png)', '# literal heading',
  'a_b_c **literal bold** ~~literal strike~~', 'C:\\notes\\path 中文 👩🏽‍💻',
];
const blocks = literals.map(value => paragraph(text(value)));
blocks.push(paragraph(text(' leading and trailing ', [{type: 'bold'}])));
blocks.push(paragraph(text('`code`', [{type: 'bold'}, {type: 'code'}])));
blocks.push(paragraph(text(' code spaces ', [{type: 'code'}])));
blocks.push({type: 'codeBlock', attrs: {language: 'swift'}, content: [text('let value = 1\nprint(value)\n')]});
blocks.push({type: 'codeBlock', attrs: {language: 'custom`language'}, content: [text('``` literal fence\n~~~ other fence\n')]});
blocks.push({type: 'table', content: [{type: 'tableRow', content: [{type: 'tableHeader', attrs: {colspan: 1, rowspan: 1}, content: [paragraph(text('a|b\\|c'))]}]}]});
const images = [
  {src: 'attachments/a%20b.png', alt: '图片说明', title: '中文 "title" C:\\images'},
  {src: 'attachments/a%20b.png', alt: '图片 [说明]', title: '中文 "title" C:\\images'},
  {src: 'attachments/a%20b.png', alt: '**bold** _text_ `code` &copy; 👩🏽‍💻 [unbalanced', title: '&copy; <title>'},
  {src: 'attachments/a&b.png', alt: '" onerror="alert(1) < > &', title: '" < & >'},
];
blocks.push(...images.map(attrs => ({type: 'image', attrs: {...attrs, width:320, height:null, id:'stable-image'}})));
const document = {type: 'doc', content: blocks};
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-markdown-'));
const bundle = path.join(root, 'Projection.kangaroo');
storage.commitBundleFilesSync({folderPath: bundle, documentJson: document, markdown: '', manifest: {}});
const binary = process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname, '../.build/debug/KangarooNative');
const result = spawnSync(binary, ['--roundtrip', bundle], {encoding: 'utf8'});
assert.equal(result.status, 0, result.stderr);
const state = storage.inspectBundleFilesSync(bundle);
assert.equal(state.ok, true);
const tokens = parser.parse(state.markdownText, {});
const inline = tokens.filter(token => token.type === 'inline');
const content = token => token.children.filter(child => ['text', 'code_inline'].includes(child.type)).map(child => child.content).join('');
for (let index = 0; index < literals.length; index++) {
  assert.equal(content(inline[index]), literals[index], `literal text ${index}: ${state.markdownText}`);
  assert.ok(inline[index].children.every(token => token.type === 'text'), 'literal text gained formatting');
}
// CommonMark strips paragraph-edge spaces; the marked inner text must stay bold.
const bold = inline[literals.length];
assert.equal(content(bold), 'leading and trailing');
assert.ok(bold.children.some(token => token.type === 'strong_open'));
const combined = inline[literals.length + 1];
assert.equal(content(combined), '`code`');
assert.ok(combined.children.some(token => token.type === 'strong_open'));
assert.ok(combined.children.some(token => token.type === 'code_inline'));
assert.equal(content(inline[literals.length + 2]), ' code spaces ');
const fences = tokens.filter(token => token.type === 'fence');
assert.equal(fences[0].content, 'let value = 1\nprint(value)\n');
assert.equal(fences[1].content, '``` literal fence\n~~~ other fence\n');
assert.equal(fences[1].info, 'custom`language');
assert.equal(content(inline[literals.length + 3]), 'a|b\\|c');
// Check rendered attributes, not token.content: escaped image punctuation can
// survive tokenization but disappear from the actual HTML alt attribute.
const rendered = parser.render(state.markdownText);
const extracted = spawnSync('python3', ['-c', `
import json,sys
from html.parser import HTMLParser
class Images(HTMLParser):
    def __init__(self): super().__init__(); self.images=[]
    def handle_starttag(self,tag,attrs):
        if tag=='img': self.images.append(dict(attrs))
p=Images();p.feed(sys.stdin.read());print(json.dumps(p.images))
`], {input: rendered, encoding: 'utf8'});
assert.equal(extracted.status, 0, extracted.stderr);
assert.deepEqual(JSON.parse(extracted.stdout), images);
assert.deepEqual(JSON.parse(state.documentText).content.slice(0, -1), document.content);
console.log('PASS Markdown projection: literal syntax, entities, Unicode, mixed marks, inline code, code fences, table pipes, image alt/title attributes; JSON unchanged.');
