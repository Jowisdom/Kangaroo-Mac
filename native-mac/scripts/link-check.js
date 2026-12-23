// Development-only comparison against the original editor; no JavaScript ships in the app.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const fixtures=[];
for(const label of ['中文 👩🏽‍💻','a[b]c','back\\slash','(label)','**bold**']) for(const href of ['https://example.com/a(b)','attachments/中文 文件.pdf','#heading','C:\\data\\file.txt','folder/a%20b.txt','https://example.com/a b>c']) for(const title of ['', ' Title ', 'a"b\\c']) fixtures.push({op:'compose',label,href,title});
const sources=['[\u0301label](x)','[a\r\nb](x)','before [é e\u0301](x) after','[label](https://example.org)','[中 👩🏽‍💻](<assets/a b.pdf> "title")','[a\\]b](https://a/\\(b\\))','[a](foo "bad\\\"quote")','[a](foo \'single\')','[a](a(b(c)))','[]()','[a](foo','![image](a.png)','\\[escaped](foo)','[a](foo) [b](bar)','prefix 👨‍👩‍👧‍👦 [a](#x) suffix','[a\nb](x)','[a](x\ny)','[a\\(b\\)](x)','[a](<x)y>)','[a](x)tail','[a](x "")'];
for(const text of sources) fixtures.push({op:'scan',text});
const t=(text,marks)=>({type:'text',text,...(marks?{marks}: {})});
const link=href=>({type:'link',attrs:{href,title:null}});
const p=content=>({type:'paragraph',content});
for(const text of sources) fixtures.push({op:'normalize',block:p([t(text)])});
for(const source of ['[label](https://new)','broken','[label](old "title")','[a](x) [b](y)','[a](x']) fixtures.push({op:'normalize',block:p([t(source,[link('old')])])});
fixtures.push({op:'normalize',block:p([t('[a',[link('old'),{type:'bold'}]),t('b](new)',[link('old')])])});
fixtures.push({op:'normalize',block:p([t('前 👩🏽‍💻 '),{type:'kangarooInlineMath',attrs:{latex:'x',delimiter:'dollar'}},t('[a](x)'),{type:'hardBreak'},t('[b](y)')])});
fixtures.push({op:'normalize',block:{type:'codeBlock',content:[t('[a](x)')]}});
for(const block of [p([t('[a](x)[b](x)',[link('x')])]),p([t('[a',[link('new'),{type:'bold'}]),t('b](new)',[link('new')])]),p([t('[',[link('x')]),t('label',[link('x'),{type:'bold'}]),t('](x)',[link('x')])])])fixtures.push({op:'render',block});
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-link-oracle-')),input=path.join(root,'input.json'),out=path.join(root,'native.json'),result=path.join(root,'browser.json');
fs.writeFileSync(input,JSON.stringify(fixtures));
const native=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--link-cases',input,out],{encoding:'utf8'});assert.equal(native.status,0,native.stdout+native.stderr);
const values=JSON.parse(fs.readFileSync(out));
function check(fixtures,values,editorPath,modulePath){
 const oracleRuntime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));oracleRuntime.install(modulePath);
 const mod=require(editorPath);
 const host=document.createElement('div');document.body.append(host);const app=mod.createWysiwygEditor(host,'');oracleRuntime.verify();
 const clean=node=>{if(node.content){let result=[];for(const c of node.content.map(clean)){const last=result.at(-1);if(c.type==='text'&&last?.type==='text'&&JSON.stringify(c.marks)===JSON.stringify(last.marks))last.text+=c.text;else result.push(c);}node.content=result;}return node;};
 try{return fixtures.map((row,i)=>{
  let old,next=values[i];
  if(row.op==='compose')old=mod.composeEditableMarkdownLinkSource(row.label,row.href,row.title);
  else if(row.op==='scan')old=mod.findEditableMarkdownLinksInText(row.text).map(({source,label,href,title,index})=>({source,label,href,title,index}));
  else {app.editor.commands.setContent({type:'doc',content:[row.block]},{emitUpdate:false});app.editor.commands.setTextSelection(1);if(row.op==='render')old=mod.restoreEditableMarkdownLinkSerialization(app.editor.getMarkdown());else {app.convertMarkdownLinksInCurrentTextblock();old=clean(app.editor.getJSON().content[0]);next=clean(app.editor.schema.nodeFromJSON(next).toJSON());}}
  return {row,old,next};
 });}finally{app.destroy();host.remove();}
}
const js=`(${check.toString()})(${JSON.stringify(fixtures)},${JSON.stringify(values)},${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
const main=path.join(root,'oracle.cjs');fs.writeFileSync(main,`const {app,BrowserWindow}=require('electron');app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('data:text/html,<html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(result)},JSON.stringify(result,null,2));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});assert.equal(run.status,0,run.stderr+run.stdout);
let failed=0;for(const row of JSON.parse(fs.readFileSync(result))){try{assert.deepEqual(row.next,row.old)}catch(e){failed++;console.error(JSON.stringify(row));}}
console.log(`${fixtures.length-failed}/${fixtures.length} link composition, scanning and normalization cases match original editor. ${result}`);assert.equal(failed,0);
