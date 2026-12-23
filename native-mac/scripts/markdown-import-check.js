// Development oracle only. Production parsing is Swift/cmark and libxml2.
const assert = require('node:assert/strict');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const {spawnSync} = require('node:child_process');
const commonFixtures = [
 '- [x] done @+2026-12-01 12:30', '- [ ] ## task @+2026-12-01',
 '- [x] @+2026-12-01', 'literal @+2026-12-01',

 '> one\n\n> two', '<u>$x$ and **literal**</u>', '[math $x$](https://example.com/$y$)',
 '[title](https://example.com \'single\')', '[空 格](<assets/a b.pdf> \"T\")',
 '10. first\n    continuation\n11. second', '> \\[\n> x\n> \\]',
 '- [ ] task\n\n  $$\n  x\n  $$', '<u>nested <b>HTML</b></u>',

 '', 'plain 中文 👩🏽‍💻 &amp; &lt;tag&gt;', '# H1\n\n## H2\n\n###### H6', 'Title\n=====\n\nSub\n---',
 '**bold** *italic* ~~strike~~ `code`', '***both*** and **bold *inside* bold**',
 'line one\nline two\n\nnew paragraph', 'hard  \nbreak\\\nend', '---\n\n***\n\n___',
 '> quote\n> continued\n>\n> another', '> outer\n>\n> > inner',
 '- a\n- b', '- a\n\n- b', '- a\n  - nested\n  - second\n- c', '3. third\n4. fourth',
 '2. first\n   continuation\n\n   paragraph\n3. next',
 '- [ ] task\n- [x] done', '- plain\n- [x] done\n- [ ] ## head\n- last',
 '- [ ] **bold** task\n  - [x] sub', '- [ ]\n- [X] ',
 '```swift\nlet a = 1\n  print(a)\n```', '```\n\n```', '```\na\n\n```',
 '    indented\n    code\n\ntext', '`$x$` and `$a\\(b\\)$`', '```math\n$$x$$\n\\(y\\)\n```',
 '[label](https://example.com "T")', '[中文](<https://example.com/a(b)> "title")',
 '[**bold**](https://example.com)', '[a\\]b](https://example.com/a\\(b\\))',
 '[ref][x]\n\n[x]: https://example.com', '[x][] [x]\n\n[x]: https://example.com',
 '<https://example.com> https://example.com', '<a@b.com> test@example.com',
 '[file](attachments/a.pdf)', '[zotero](zotero://select/items/123)',
 '![中文](assets/x.png "T")', 'before ![a](assets/x.png) after', '![**bold**](x.png)',
 '| A | B |\n| :-- | --: |\n| x | y |', '| A | B |\n| --- | --- |\n| **x** | [y](https://example.com) |',
 '| A | B |\n| --- | :---: |\n| a\\|b | `code` |',
 '$x+1$ and \\(y\\)', '$$\nz\n$$', '\\[\nx^2\n\\]', '$$ x $$',
 '**$x$** and *\\(y\\)*', 'escaped \\$x\\$ and \\\\(y\\\\)', '$ $ and $unterminated',
 'price $5 and $10', '$$x$$ after', 'before\n$$\nx\n$$\nafter',
 '> $x$\n>\n> $$\n> y\n> $$', '- [ ] $x$ and \\(y\\)',
 '<u>under</u> <span style="color:#123456">color</span>', '<u>**bold** under</u>',
 '<mark data-kangaroo-highlight="#ffcc00">highlight</mark>', '<s>strike</s> <br> end',
 '<p>HTML <strong>bold</strong></p>\n\nmarkdown', '<div><h2>HTML</h2><p>text</p></div>',
 '<!-- comment -->\n\ntext', 'before <!-- comment --> after',
 '<img src="assets/x.png" alt="image" width="200">',
 '<span data-kangaroo-math="inline" data-latex="x" data-delimiter="dollar"></span>',
 '<div data-kangaroo-math="block" data-latex="x" data-delimiter="bracket"></div>',
];
// These inputs go through v3's real file import tokenizer, including its first-marker
// rule, mixed case, nested items, and ordinary text which resembles a list.
const orderedFixtures = [
 "a. _italic_ and __bold__\nb. _across\nlines_",
 "a. Alpha\nb. Beta\nc. Charlie",
 "B. Banana\nC. Cherry\nD. Date",
 "Y. Yellow\nZ. Zebra\nAA. Apple\nAB. Apply",
 "y. yellow\nz. zebra\naa. apple\nab. apply",
 "Z. zebra\nZ. repeated\nAA. third",
 "ZY. before end\nZZ. end\nZY. after end",
 "i. Init\nii. Two\niii. Three\niv. Four\nv. Five",
 "IV) Fourth\nV) Fifth\nVI) Sixth\nVII) Seventh\nVIII) Eighth",
 "iv. four\nv. five\nvi. six",
 "iv. Four\nix. Not the next\niv. Again\n12. Numeric",
 "a) Alpha\nz) Zebra\naa) Apple\n2) Numeric",
 "7) Seven\na) Letter\niv) Roman\n99) Last",
 "7. Seven\n7. Repeat\n22. Last",
 "0. Zero\n0. Repeat\n5. Last",
 "0004. Four\n2. two",
 "A. TOP one\n   ii. INNER Roman\n   iv. INNER Roman two\n      7) THIRD decimal\n      20) THIRD decimal second\n   v. INNER Roman three\nB. TOP two",
 "Z. apple\n    iv. roman\n    v. roman\nAA. banana\n    d. next\n    e. later",
 "2. Outer numeric\n   A. inner A\n   C. inner C\n3. Outer again",
 "- Bullet root\n  a. alphabet nested\n  b. second nested\n- second bullet",
 "> iv) First\n> v) Second\n>\n> quoted English",
 "> A. Outer\n>    iv. Inner\n>    V. Next\n> B. Final",
 "A. One\n\tiv. Tab nested\n\tv. nested\nB. Two",
 "A. First\n\nAn ordinary paragraph before another list.\n\niv. New Roman\nx. New roman row",
 "A. First line\n   continued\n\n   Another paragraph\n\nB. Second text",
 "a. First\ncontinued plain\nb. Second\n\nTail text",
 "iv. **Bold** and [link](https://example.com)\nv. `value`",
 "I am ordinary English. This is not a list.\nMore prose follows with i.e. and e.g.\n\nSee you later.",
 "I. am in an English sentence\nI never thought this would be a list.\nNext line too.",
 "No. Not a deliberate list.",
 "See. This is ordinary English.",
 "Ab. Mixed-case abbreviation\nand next line.",
 "c. Chocolate\nd. Dog\ne. Egg",
 "IIII. malformed Roman\nIV. Valid Roman\nIX. Other",
 "IL. Cannot be subtractive but alpha\nIM. Alpha again",
 "Before i. appears in the sentence, then iii. and iv.",
 "IV)\tAlpha\n V.\tBeta\n VI)   Gamma",
 "i\\. not a list\nIV\\. not one either",
 "```text\niv. in code\nA. in code\n```\n\n~~A. struck out~~",
 "<ol type=\"I\" start=\"4\"><li>HTML first</li><li>HTML second</li></ol>",
 "Before\na. one\nb. two",
 "  a. indent\n  b. two",
 "    i. code",
 "- a. first\n- b. second",
 "  plain\n a. hi\n b. there",
 "a. # heading",
 "a. [ ] task",
 "a. parent\n- child\nb. second",
 "a. text\n  > quote\n  continued\nb. second",
 "a. one\n# title\nb. second",
 "x. text\n    more\n\n    next\ny. second",
 "Ⅰ. unicode\n全. 字",
 "a) `x`\n\nAfter",
 "a. ![alt](x.png)",
 "i.  first\n\tii. second",
 "a) one\n  1. nested\n    i. roman\nb. second",
 "<ol start=\"3\" style=\"list-style-type: upper-alpha\"><li>three</li></ol>",
 "<ol><li style=\"list-style-type: lower-roman\">one</li></ol>",
];
const fixtures = process.argv.includes('--ordered-only') ? orderedFixtures : [...commonFixtures, ...orderedFixtures];
const originalRoot = process.env.KANGAROO_ORIGINAL_EDITOR_ROOT || path.resolve(__dirname,'../..');
const root = fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-markdown-oracle-'));
const input=path.join(root,'input.json'), output=path.join(root,'native.json'), resultPath=path.join(root,'browser.json');
fs.writeFileSync(input,JSON.stringify(fixtures.map(markdown=>({markdown}))));
const runNative=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--markdown-cases',input,output],{encoding:'utf8'});
assert.equal(runNative.status,0,runNative.stdout+runNative.stderr);
const values=JSON.parse(fs.readFileSync(output));
function browserCheck(fixtures,values,editorPath,modulePath,runtimePath) {
 const oracleRuntime=require(runtimePath);oracleRuntime.install(modulePath);
 const {createWysiwygEditor}=require(editorPath);
 const clean=x=>Array.isArray(x)?x.map(clean):x&&typeof x==='object'?Object.fromEntries(Object.entries(x).filter(([k])=>k!=='id').map(([k,v])=>[k,clean(v)])):x;
 return fixtures.map((markdown,i)=>{
  const host=document.createElement('div');document.body.append(host);
  const editor=createWysiwygEditor(host,markdown);oracleRuntime.verify();
  try {
   editor.normalizeTaskHeadingNodesFromText();editor.runSafeNodeNormalizers();
   const original=require(require("path").join(require("path").dirname(editorPath),"textbundle-import.js")).removeEmptyNestedParagraphs(editor.getDocumentJson());
   const native=values[i].error?values[i]:editor.editor.schema.nodeFromJSON(values[i].document).toJSON();
   const merge=node=>{if(node.content){const result=[];for(const child of node.content.map(merge)){const prev=result.at(-1);if(prev?.type==='text'&&child.type==='text'&&JSON.stringify(prev.marks)===JSON.stringify(child.marks))prev.text+=child.text;else result.push(child);}node.content=result;}return node;};
   return {markdown,original:clean(merge(original)),native:clean(merge(native))};
  } finally {editor.destroy();host.remove();}
 });
}
const js=`(${browserCheck.toString()})(${JSON.stringify(fixtures)},${JSON.stringify(values)},${JSON.stringify(path.join(originalRoot,'wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH || '')},${JSON.stringify(path.resolve(__dirname,'original-editor-runtime.js'))})`;
const main=path.join(root,'oracle.cjs');
fs.writeFileSync(main,`const {app,BrowserWindow}=require('electron');app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});w.webContents.on('console-message',e=>{if(e.level==='error')console.error(e.message)});await w.loadURL('data:text/html,<!DOCTYPE html><html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(resultPath)},JSON.stringify(result,null,2));app.exit(0);}catch(e){console.error(e);app.exit(1);}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON || '/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000,maxBuffer:2*1024*1024});
assert.equal(run.status,0,run.stderr+run.stdout);
let failed=0;
for(const [i,result] of JSON.parse(fs.readFileSync(resultPath)).entries()) {
 try {assert.deepEqual(result.native,result.original);}catch(e){failed++;console.error(`FAIL ${i} ${JSON.stringify(result.markdown)}\nold ${JSON.stringify(result.original)}\nnew ${JSON.stringify(result.native)}`);}
}
console.log(`${fixtures.length-failed}/${fixtures.length} Markdown imports match the existing Kangaroo editor. Results: ${resultPath}`);
assert.equal(failed,0);
