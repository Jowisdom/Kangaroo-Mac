require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only real mouse comparison with the existing editor. No browser
// or JavaScript is shipped inside the native application.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const cases=JSON.parse(fs.readFileSync(process.argv[2]||'/private/tmp/kangaroo-native-pointer-cases.json','utf8'));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-pointer-selection-'));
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
 document.body.style='margin:0;padding:30px';
 const host=document.createElement('div');host.style='width:900px';document.body.append(host);
 const css=document.createElement('style');css.textContent='.ProseMirror{font:16px -apple-system;outline:none} p{margin:10px 0;line-height:30px} pre{line-height:25px}';document.head.append(css);
 const app=require(editorPath).createWysiwygEditor(host,'');oracleRuntime.verify();
 window.prepare=row=>{
  const view=app.editor.view,doc=app.editor.schema.nodeFromJSON(row.doc);
  view.input.mouseDown?.done();view.input.lastClick={time:0,x:0,y:0,type:''};
  view.updateState(EditorState.create({doc,plugins:view.state.plugins}));
  if(row.shift&&row.selection)view.updateState(view.state.apply(view.state.tr.setSelection(Selection.fromJSON(view.state.doc,row.selection))));
  view.focus();
 };
 window.coords=(position,length,fraction)=>{
  const view=app.editor.view,a=view.coordsAtPos(position),b=view.coordsAtPos(position+length);
  const result={x:a.left+Math.max(2,b.left-a.left)*fraction,y:(a.top+a.bottom)/2};
  const hit=view.posAtCoords({left:result.x,top:result.y});
  if(!hit||hit.pos<position||hit.pos>position+length)throw Error('Mouse fixture missed character: '+JSON.stringify({position,length,result,hit}));
  return result;
 };
 window.result=()=>app.editor.state.selection.toJSON();
}
const js=`(${setup.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});
app.whenReady().then(async()=>{try{
 const w=new BrowserWindow({show:false,width:1000,height:1000,useContentSize:true,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false,backgroundThrottling:false}});
 w.webContents.on('console-message',(...args)=>console.error(args[1]?.message||args[2]));
 await w.loadURL('about:blank');await w.webContents.executeJavaScript(${JSON.stringify(js)});w.webContents.debugger.attach('1.3');w.webContents.focus();
 const cases=${JSON.stringify(cases)},out=[];
 const wait=ms=>new Promise(r=>setTimeout(r,ms));
 await wait(200);
 for(const row of cases){
  await w.webContents.executeJavaScript('prepare('+JSON.stringify(row)+')');await wait(20);
  if(row.shift&&row.selection){
   const before=await w.webContents.executeJavaScript('result()');
   if(!Object.keys(before).every(key=>before[key]===row.selection[key])||Object.keys(before).length!==Object.keys(row.selection).length)throw Error('Oracle input selection changed: '+JSON.stringify({before,want:row.selection}));
  }
  const start=await w.webContents.executeJavaScript('coords('+[row.start,row.length,row.fraction].join(',')+')');
  const mouse=(type,point,count)=>w.webContents.debugger.sendCommand('Input.dispatchMouseEvent',{type,...point,button:'left',buttons:type==='mouseReleased'?0:1,clickCount:count,modifiers:row.shift?8:0});
  await w.webContents.debugger.sendCommand('Input.dispatchMouseEvent',{type:'mouseMoved',...start,button:'none',buttons:0});await wait(15);
  for(let count=1;count<=row.clicks;count++){
   await mouse('mousePressed',start,count);await wait(15);
   if(count<row.clicks){await mouse('mouseReleased',start,count);await wait(15);}
  }
  let end=start;
  for(const move of row.moves){end=await w.webContents.executeJavaScript('coords('+[move.position,move.length,row.fraction].join(',')+')');await mouse('mouseMoved',end,row.clicks);await wait(20);}
  await mouse('mouseReleased',end,row.clicks);await wait(30);out.push(await w.webContents.executeJavaScript('result()'));
 }
 require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(out));app.exit(0);
}catch(error){console.error(error);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:120000});
fs.writeFileSync(path.join(root,'browser.log'),run.stderr+run.stdout);assert.equal(run.status,0,run.stderr+run.stdout);assert.ok(fs.existsSync(output),'Missing browser results');
const results=JSON.parse(fs.readFileSync(output,'utf8'));assert.equal(results.length,cases.length);
let failures=0;
for(let i=0;i<cases.length;i++)try{assert.deepEqual(cases[i].native,results[i]);}catch{failures++;console.error(JSON.stringify({case:i,input:cases[i],browser:results[i]}));}
assert.equal(failures,0,`${failures} pointer selection mismatches; ${output}`);
console.log(`PASS ${cases.length} native mouse selections match actual original editor: Unicode words, double/triple click, forward/backward/reversed cross-block drags, code, Shift-click and ordinary/merged/nested table rectangles.`);
