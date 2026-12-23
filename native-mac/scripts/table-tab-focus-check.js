// Real Chromium Tab default action, in addition to the full table keymap oracle.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path'),{spawnSync}=require('node:child_process');
const all=JSON.parse(fs.readFileSync(process.argv[2]||'/private/tmp/kangaroo-native-table-tab-cases.json','utf8'));
const cases=[...all.filter(row=>row.limit==='plain'),
 ...[false,true].map(backward=>all.find(row=>row.fixtureIndex===0&&row.input.backward===backward&&row.expected.accepted&&row.input.selection.type==='text')),
 all.find(row=>row.fixtureIndex===0&&row.input.selection.type==='cell'&&row.input.selection.anchor>row.input.selection.head&&row.expected.accepted)];
assert.ok(cases.every(Boolean));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-tab-focus-')),output=path.join(root,'out.json'),main=path.join(root,'main.cjs');
function setup(editorPath,modulePath){
 const runtime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));runtime.install(modulePath);
 const {EditorState,Selection}=require('@tiptap/pm/state');
 document.body.innerHTML='<input id="before" aria-label="before"><div id="editor"></div><input id="after" aria-label="after">';
 const app=require(editorPath).createWysiwygEditor(document.getElementById('editor'),'');runtime.verify();
 window.trace=[];document.addEventListener('keydown',event=>window.trace.push({key:event.key,code:event.code,prevented:event.defaultPrevented}));
 window.prepare=row=>{window.trace=[];const editor=app.editor,doc=editor.schema.nodeFromJSON(row.input.document);editor.view.updateState(EditorState.create({doc,plugins:editor.state.plugins}));editor.view.focus();editor.view.dispatch(editor.state.tr.setSelection(Selection.fromJSON(editor.state.doc,row.input.selection)));};
 window.result=()=>({document:app.editor.state.doc.toJSON(),selection:app.editor.state.selection.toJSON(),trace:window.trace,focus:document.activeElement?.dataset?.tableResize||document.activeElement?.id||(app.editor.view.dom.contains(document.activeElement)?'editor':document.activeElement?.tagName)});
}
const js=`(${setup.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{
 const w=new BrowserWindow({show:false,width:800,height:800,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false,backgroundThrottling:false}});
 await w.loadURL('data:text/html,<!DOCTYPE html><html><body></body></html>');await w.webContents.executeJavaScript(${JSON.stringify(js)});w.webContents.debugger.attach('1.3');w.webContents.focus();
 await new Promise(r=>setTimeout(r,200));const out=[];
 for(const row of ${JSON.stringify(cases)}){
  await w.webContents.executeJavaScript('prepare('+JSON.stringify(row)+')');await new Promise(r=>setTimeout(r,30));
  const before=await w.webContents.executeJavaScript('result()');if(JSON.stringify(before.selection)!==JSON.stringify(row.input.selection))throw Error('Invalid pre-key selection');
  const event={key:'Tab',code:'Tab',windowsVirtualKeyCode:9,nativeVirtualKeyCode:48,modifiers:row.input.backward?8:0};
  await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...event,type:'keyDown'});await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...event,type:'keyUp'});
  await new Promise(r=>setTimeout(r,30));const result=await w.webContents.executeJavaScript('result()');
  if(result.focus==='table'){
   for(const [key,code,virtual,modifiers] of [['ArrowRight','ArrowRight',39,0],['ArrowLeft','ArrowLeft',37,8]]){
    await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{type:'keyDown',key,code,windowsVirtualKeyCode:virtual,modifiers});
    await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{type:'keyUp',key,code,windowsVirtualKeyCode:virtual,modifiers});
   }
   result.resized=await w.webContents.executeJavaScript('result()');
   for(const modifiers of [0,8,8]){
    await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...event,type:'keyDown',modifiers});
    await w.webContents.debugger.sendCommand('Input.dispatchKeyEvent',{...event,type:'keyUp',modifiers});
   }
   result.returned=await w.webContents.executeJavaScript('result()');
  }
  out.push(result);
 }
 require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(out));app.exit(0);
 }catch(error){console.error(error);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});assert.equal(run.status,0,run.stderr+run.stdout);
const results=JSON.parse(fs.readFileSync(output,'utf8'));
results.forEach((result,index)=>{const row=cases[index];assert.equal(result.trace[0].prevented,row.expected.accepted);assert.deepEqual(result.document,row.expected.document);assert.deepEqual(result.selection,row.expected.selection);assert.equal(result.focus,row.expected.accepted?'editor':row.input.backward?'before':'table',JSON.stringify({index,result:{selection:result.selection,focus:result.focus}}));});
const capped=results[0];assert.equal(capped.resized.focus,'table');assert.equal(capped.resized.document.content[0].content[0].content[0].attrs.colwidth[0],capped.document.content[0].content[0].content[0].attrs.colwidth[0]+9);assert.deepEqual(capped.resized.selection,capped.selection);assert.equal(capped.returned.focus,'editor');assert.deepEqual(capped.returned.selection,capped.selection);
console.log(`PASS ${cases.length} actual Chromium Tab key events: next-cell content selection, reverse cell selection, first-cell Shift-Tab exits and capped final-row Tab focuses the resize handle without inserting text; actual resize arrows and Tab return preserve selection.`);
