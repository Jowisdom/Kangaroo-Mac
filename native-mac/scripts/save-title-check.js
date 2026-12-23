// Development-only comparison. The native application contains no JS runtime.
const assert = require('node:assert/strict');
const fs = require('node:fs'), os = require('node:os'), path = require('node:path'), vm = require('node:vm');
const {spawnSync} = require('node:child_process');
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-save-title-'));
const document = content => ({type:'doc',content});
const heading = (text, marks) => ({type:'heading',attrs:{level:2},content:[{type:'text',text,...(marks ? {marks}: {})}]});
const paragraph = text => ({type:'paragraph',content:text ? [{type:'text',text}] : []});
const cases = [document([paragraph('')]), document([paragraph('只有正文')])];
for (const text of ['中文 😀 标题','  leading and trailing  ','标题 / 中文...','a:b?c*d|e<f>g"h','a\\b_c[d]~e`f','a & b < c > d','...','标题 ###','multiple\nlines']) {
  cases.push(document([heading(text),paragraph('正文')]));
}
for (const mark of [{type:'bold'},{type:'italic'},{type:'strike'},{type:'underline'},{type:'code'}]) {
  cases.push(document([heading('格式.中文', [mark]),paragraph('正文')]));
}
for(const type of ['textColor','textHighlight'])for(const color of ['#aBCd12','invalid'])cases.push(document([heading('颜色标题',[{type,attrs:{color}}])]));
cases.push(document([{type:'blockquote',content:[heading('引用标题')]},heading('真正标题')]));
cases.push(document([{type:'codeBlock',attrs:{language:'text'},content:[{type:'text',text:'# 代码内的标题'}]},heading('后面的标题')]));
cases.push(document([heading(''),heading('第二个标题')]));
function oracle(documents, editorPath, modulePath) {
  const oracleRuntime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));oracleRuntime.install(modulePath);
  const mod=require(editorPath), host=document.createElement('div'); document.body.append(host);
  const editor=mod.createWysiwygEditor(host,'');oracleRuntime.verify();
  try {
    return documents.map(doc=>{
      editor.editor.commands.setContent(doc,{emitUpdate:false});
      return {document:editor.getDocumentJson(),markdown:editor.getValue()};
    });
  } finally { editor.destroy(); host.remove(); }
}
const output=path.join(root,'oracle.json');
const js=`(${oracle.toString()})(${JSON.stringify(cases)},${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
const main=path.join(root,'oracle.cjs');
fs.writeFileSync(main,`const {app,BrowserWindow}=require('electron');app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('data:text/html,<html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(result));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const old=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});
assert.equal(old.status,0,old.stdout+old.stderr);
const rows=JSON.parse(fs.readFileSync(output));
const source=fs.readFileSync(path.resolve(__dirname,'../../renderer.js'),'utf8');
function definition(name) {
  const start=source.indexOf(`function ${name}(`);assert.ok(start>=0);
  const end=source.indexOf('\n}',start);assert.ok(end>=0);
  return source.slice(start,end+2);
}
const context=vm.createContext({t:value=>value});
vm.runInContext(['normalizeDocumentTitleCandidate','getDocumentTitleFromMarkdown','sanitizeFileNameSegment'].map(definition).join('\n'),context);
const expected=rows.map(row=>context.sanitizeFileNameSegment(context.getDocumentTitleFromMarkdown(row.markdown)||'未命名文档'));
const input=path.join(root,'documents.json'), nativeOutput=path.join(root,'native.json');
fs.writeFileSync(input,JSON.stringify(rows.map(row=>row.document)));
const native=spawnSync(process.env.KANGAROO_NATIVE_BINARY||path.resolve(__dirname,'../.build/debug/KangarooNative'),['--save-title-cases',input,nativeOutput],{encoding:'utf8'});
assert.equal(native.status,0,native.stdout+native.stderr);
const actual=JSON.parse(fs.readFileSync(nativeOutput));
for(let i=0;i<rows.length;i++)assert.equal(actual[i],expected[i],JSON.stringify(rows[i]));
console.log(`PASS ${rows.length}/${rows.length} first-save filename suggestions match original editor and renderer functions.`);
