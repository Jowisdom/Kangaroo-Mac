// Real original-editor commands versus the native document/layout implementation.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-toolbar-')),output=path.join(root,'browser.json'),main=path.join(root,'main.cjs');
function oracle(editorPath,modulePath){
 const runtime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));runtime.install(modulePath);
 const {EditorState,TextSelection}=require('@tiptap/pm/state'),{CellSelection,TableMap}=require('@tiptap/pm/tables');
 const host=document.createElement('div');document.body.append(host);host.style.width='600px';
 const app=require(editorPath).createWysiwygEditor(host,'');runtime.verify();
 const editor=app.editor,schema=editor.schema,rows=[];
 const p=text=>({type:'paragraph',content:text?[{type:'text',text}]:[]});
 const table=(fixed=false)=>({type:'table',attrs:{layoutMode:fixed?'fixed':'auto'},content:[0,1,2].map(row=>({type:'tableRow',content:[0,1,2].map(column=>({type:row===0?'tableHeader':'tableCell',attrs:{colwidth:[[120],[240],[96]][column],colspan:1,rowspan:1,align:null},content:[p(`cell ${row} ${column}`)]}))}))});
 function load(doc,selection){const node=schema.nodeFromJSON(doc);node.check();editor.view.updateState(EditorState.create({doc:node,plugins:editor.state.plugins}));editor.view.dispatch(editor.state.tr.setSelection(selection(node)));}
 for(const variant of [0,1,2])for(const fixed of [false,true])for(const anchor of [0,4,8])for(const head of [0,4,8]){
  const source=table(fixed);
  if(variant===1){source.content[0].content[0].attrs.colspan=2;source.content[0].content[0].attrs.colwidth=[120,240];source.content[0].content.splice(1,1);}
  if(variant===2){source.content[1].content[0].attrs.rowspan=2;source.content[2].content.shift();}
  const doc={type:'doc',content:[source,p('after')]};
  const select=node=>{const map=TableMap.get(node.child(0));return CellSelection.create(node,1+map.map[anchor],1+map.map[head]);};
  for(const action of ['fit','equal','reset','columnWidth'])for(const value of (action==='columnWidth'?[60,137,10000]:[null])){
   load(doc,select);const state=app.getTableState(),before=editor.state.doc.toJSON(),selection=editor.state.selection.toJSON();
   const widths=require(require('path').join(require('path').dirname(editorPath),'table-layout.js')).getRenderedColumnWidths(editor,editor.state.doc.child(0),0);
   const map=TableMap.get(editor.state.doc.child(0)),rect=map.rectBetween(editor.state.selection.$anchorCell.pos-1,editor.state.selection.$headCell.pos-1);
   const ok=app.runTableLayoutCommand(action,value);if(!ok)throw Error('Layout command rejected');
   rows.push({input:{operation:'tableToolbarLayout',document:before.content[0],action,column:rect.left,widths,value},expected:editor.state.doc.toJSON().content[0]});
   if(JSON.stringify(editor.state.selection.toJSON())!==JSON.stringify(selection))throw Error('Layout changed original selection');
  }
  for(const alignment of ['left','center','right']){
   load(doc,select);const before=editor.state.doc.toJSON();const map=TableMap.get(editor.state.doc.child(0)),rect=map.rectBetween(editor.state.selection.$anchorCell.pos-1,editor.state.selection.$headCell.pos-1);
   if(!app.runTableCommand('align'+alignment[0].toUpperCase()+alignment.slice(1)))throw Error('Alignment command rejected');
   rows.push({input:{operation:'tableToolbarAlign',document:before.content[0],from:rect.left,to:rect.right-1,alignment},expected:editor.state.doc.toJSON().content[0]});
  }
 }
 const documents=[
  {type:'doc',content:[p('')]},
  {type:'doc',content:[p('alpha beta'),p('next')]},
  {type:'doc',content:[{type:'heading',attrs:{level:2},content:[{type:'text',text:'中文 😀 title'}]}]},
  {type:'doc',content:[{type:'blockquote',content:[p('quote words'),p('tail')]}]},
  {type:'doc',content:[{type:'bulletList',content:[{type:'listItem',content:[p('list words'),p('last')]},{type:'listItem',content:[p('next')]}]}]},
  {type:'doc',content:[p('before'),table(),p('after')]},
 ];
 for(const document of documents){
  const doc=schema.nodeFromJSON(document),positions=[];
  doc.descendants((node,pos)=>{if(node.isTextblock && !doc.resolve(pos+1).path.some(value=>value?.type?.name==='table'))for(const offset of [...new Set([0,Math.floor(node.content.size/2),node.content.size])]){
   const position=pos+1+offset;if(offset>0&&node.textContent.charCodeAt(offset)>=0xDC00&&node.textContent.charCodeAt(offset)<=0xDFFF)continue;positions.push(position);
  }});
  for(const from of positions)for(const to of positions.filter(to=>to>=from))for(const [count,columns] of [[1,1],[2,3]]){
   load(document,node=>TextSelection.create(node,from,to));const before=editor.state.doc.toJSON();
   if(!app.insertTable(count,columns))continue;
   rows.push({input:{operation:'tableInsert',document:before,from,to,rows:count,columns},expected:{document:editor.state.doc.toJSON(),caret:editor.state.selection.head}});
  }
 }
 app.destroy();return rows;
}
const js=`(${oracle.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('data:text/html,<!DOCTYPE html><html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(result));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:60000});assert.equal(run.status,0,run.stderr+run.stdout);
const cases=JSON.parse(fs.readFileSync(output,'utf8')),input=path.join(root,'input.json'),native=path.join(root,'native.json');fs.writeFileSync(input,JSON.stringify(cases.map(row=>row.input)));
const result=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--document-cases',input,native],{encoding:'utf8',timeout:60000});assert.equal(result.status,0,result.stdout+result.stderr);
function canonical(value){if(Array.isArray(value))return value.map(canonical);if(value&&typeof value==='object'){const result={};for(const [key,child] of Object.entries(value)){if(key==='content'&&Array.isArray(child)&&!child.length)continue;result[key]=canonical(child);}return result;}return value;}
const actual=JSON.parse(fs.readFileSync(native,'utf8'));let failures=0;
for(let i=0;i<cases.length;i++)try{assert.deepEqual(canonical(actual[i]),canonical(cases[i].expected));}catch{failures++;if(failures<=8)console.error(JSON.stringify({case:i,input:cases[i].input,actual:actual[i],expected:cases[i].expected}));}
assert.equal(failures,0,`${failures} mismatches; ${root}`);
console.log(`PASS ${cases.length} native table toolbar operations match original layout/alignment commands and insertion without replacing selected text: document and caret.`);
