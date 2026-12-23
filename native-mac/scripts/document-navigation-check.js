require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only comparison with the actual editor and Chromium's macOS
// editing commands. The native app never loads this script or a browser.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const cases=JSON.parse(fs.readFileSync(process.argv[2]||'/private/tmp/kangaroo-native-document-navigation.json','utf8'));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-document-navigation-'));
const output=path.join(root,'browser.json'),main=path.join(root,'main.cjs');
function setup(editorPath,modulePath){
 const oracleRuntime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));oracleRuntime.install(modulePath);
 const renderer=require('fs').readFileSync(require('path').join(require('path').dirname(editorPath),'renderer.js'),'utf8');
 globalThis.path=require('path');globalThis.url=require('url');globalThis.os=require('os');
 globalThis.ALLOWED_EXTERNAL_PROTOCOLS=new Set(['http:','https:','mailto:','zotero:']);
 globalThis.isMarkdownFilePath=p=>['.md','.markdown'].includes(path.extname(p).toLowerCase());
 for(const name of ['safeDecodeUri','getHrefProtocol','isAllowedExternalHref','resolvePreviewLinkTarget']){
  const start=renderer.indexOf('function '+name+'(');globalThis[name]=(0,eval)('('+renderer.slice(start,renderer.indexOf('\n}',start)+2)+')');
 }
 const {Selection,EditorState}=require('@tiptap/pm/state');
 const host=document.createElement('div');host.style='height:100vh;overflow:auto;width:700px';document.body.style.margin='0';document.body.append(host);
 const css=document.createElement('style');document.head.append(css);
 const app=require(editorPath).createWysiwygEditor(host,'');oracleRuntime.verify();
 window.prepare=row=>{
  css.textContent=`.ProseMirror{font:16px -apple-system;outline:none} p{margin:0;line-height:${row.lineStep||30}px}`;
  const view=app.editor.view,doc=app.editor.schema.nodeFromJSON(row.doc);
  view.updateState(EditorState.create({doc,plugins:view.state.plugins}));
  view.focus();
 };
 window.select=row=>{
  const view=app.editor.view;
  view.updateState(view.state.apply(view.state.tr.setSelection(Selection.fromJSON(view.state.doc,row.selection))));
 };
 window.result=()=>app.editor.state.selection.toJSON();
}
const js=`(${setup.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});
app.whenReady().then(async()=>{try{
 const w=new BrowserWindow({show:false,width:800,height:800,useContentSize:true,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false,backgroundThrottling:false}});
 w.webContents.on('console-message',(...args)=>console.error(args[1]?.message||args[2]));
 await w.loadURL('about:blank');await w.webContents.executeJavaScript(${JSON.stringify(js)});w.webContents.debugger.attach('1.3');w.webContents.focus();
 const cases=${JSON.stringify(cases)},out=[];
 // The editor schedules initial focus work; settle it before recording cases.
 await w.webContents.executeJavaScript('prepare('+JSON.stringify(cases[0])+')');
 await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{type:'keyDown',key:'Unidentified',commands:['moveToBeginningOfDocument']});
 await new Promise(r=>setTimeout(r,200));
 for(const row of cases){
  w.setContentSize(800,Math.round(row.viewportHeight||800));
  try { await w.webContents.executeJavaScript('prepare('+JSON.stringify(row)+')'); } catch(error) { console.error('prepare',JSON.stringify(row));throw error; }
  await new Promise(r=>setTimeout(r,40));
  try { await w.webContents.executeJavaScript('select('+JSON.stringify(row)+')'); } catch(error) { console.error('select',JSON.stringify(row));throw error; }
  await new Promise(r=>setTimeout(r,20));
  const before=await w.webContents.executeJavaScript('result()');
  if(!Object.keys(before).every(key=>before[key]===row.selection[key])||Object.keys(before).length!==Object.keys(row.selection).length)throw Error('Oracle selection changed before key: '+JSON.stringify({before,want:row.selection}));
  const forward=/End|Down/.test(row.command),shift=row.command.includes('ModifySelection'),page=row.command.includes('Page');
  await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{type:'keyDown',key:page?(forward?'PageDown':'PageUp'):(forward?'ArrowDown':'ArrowUp'),windowsVirtualKeyCode:page?(forward?34:33):(forward?40:38),modifiers:(page?0:4)+(shift?8:0),commands:[row.command]});
  await new Promise(r=>setTimeout(r,30));out.push(await w.webContents.executeJavaScript('result()'));
 }
 require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(out));app.exit(0);
}catch(error){console.error(error);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:60000});
assert.equal(run.status,0,run.stderr+run.stdout);assert.ok(fs.existsSync(output),'Missing browser results');
const results=JSON.parse(fs.readFileSync(output,'utf8'));assert.equal(results.length,cases.length);
let failures=0,matches=0,tableStartRepairs=0;
for(let i=0;i<cases.length;i++){
 const row=cases[i],browser=results[i];
 try{
  if(row.command==='moveToBeginningOfDocument' && row.doc.content[0]?.type==='table' &&
     row.selection.anchor===row.selection.head && row.doc.content.at(-1)?.type==='paragraph' &&
     !row.doc.content.at(-1)?.content?.length && browser.type==='text' &&
     browser.anchor===row.selection.anchor && browser.head===row.selection.head &&
     row.native.anchor!==browser.anchor){
   // Reproduced three times: the old browser can leave the caret after a table
   // instead of moving to the document start. Native commands reach its first cell.
   let first=0,node=row.doc;while(node.content?.length){node=node.content[0];first++;if(node.type==='paragraph')break;}
   assert.deepEqual(row.native,{type:'text',anchor:first,head:first});tableStartRepairs++;
  }else{assert.deepEqual(row.native,browser);matches++;}
 }catch{failures++;console.error(JSON.stringify({case:i,input:row,browser}));}
}
assert.equal(failures,0,`${failures} document navigation mismatches; ${output}`);
console.log(`PASS ${matches} native document boundary/page commands match the actual original editor; ${tableStartRepairs} case repairs its verified empty-table start-navigation failure. Direction, nesting, tables, media boundaries and page geometry checked.`);
