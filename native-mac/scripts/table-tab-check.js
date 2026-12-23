// Real original-editor commands versus the native document/layout implementation.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-tab-')),output=path.join(root,'browser.json'),main=path.join(root,'main.cjs');
function oracle(editorPath,modulePath){
 const runtime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));runtime.install(modulePath);
 const {EditorState,TextSelection,NodeSelection}=require('@tiptap/pm/state'),{CellSelection,TableMap}=require('@tiptap/pm/tables');
 const host=document.createElement('div');document.body.append(host);
 const app=require(editorPath).createWysiwygEditor(host,'');runtime.verify();
 const editor=app.editor,schema=editor.schema,rows=[];
 const p=text=>({type:'paragraph',content:text?[{type:'text',text}]:[]});
 function table(variant=0,height=3,width=3){
  const t={type:'table',attrs:{layoutMode:variant%2?'auto':'fixed'},content:Array.from({length:height},(_,r)=>({type:'tableRow',content:Array.from({length:width},(_,c)=>({type:r===0?'tableHeader':'tableCell',attrs:{colspan:1,rowspan:1,colwidth:variant%2?null:[96+c*60],align:r===1&&c===1?'center':r===2&&c===1?'right':null},content:[p(variant===3?'':`R${r}C${c} 中文 😀`)]}))}))};
  if(variant===1){t.content[0].content[0].attrs.colspan=2;t.content[0].content.splice(1,1);}
  if(variant===2){t.content[1].content[0].attrs.rowspan=2;t.content[2].content.shift();}
  if(variant===4){t.content[0].content[0].attrs.colspan=2;t.content[0].content[0].attrs.rowspan=2;t.content[0].content[0].attrs.colwidth=[96,156];t.content[0].content.splice(1,1);t.content[1].content.splice(0,2);}
  return t;
 }
 const fixtures=[];
 for(let variant=0;variant<5;variant++)fixtures.push({doc:{type:'doc',content:[p('before'),table(variant),p('after')]}});
 fixtures.push({doc:{type:'doc',content:[{type:'blockquote',content:[table(0)]},p('after')]}});
 fixtures.push({doc:{type:'doc',content:[{type:'bulletList',content:[{type:'listItem',content:[p('item'),table(2)]}]}]}});
 const outer=table(0);outer.content[1].content[1].content=[table(1)];fixtures.push({doc:{type:'doc',content:[outer]},target:1});
 fixtures.push({doc:{type:'doc',content:[table(0),{type:'horizontalRule'}]}});
 fixtures.push({doc:{type:'doc',content:[table(0)]}});
 function mergedTable(rectangles){
  const source=table(0,4,4),covered=new Set();
  for(const [r,c,h,w] of rectangles){
   const cell=source.content[r].content[c];cell.attrs.rowspan=h;cell.attrs.colspan=w;
   cell.attrs.colwidth=Array.from({length:w},(_,i)=>96+(c+i)*60);
   for(let rr=r;rr<r+h;rr++)for(let cc=c;cc<c+w;cc++)if(rr!==r||cc!==c)covered.add(`${rr},${cc}`);
  }
  source.content.forEach((row,r)=>{row.content=row.content.filter((_,c)=>!covered.has(`${r},${c}`));});return source;
 }
 for(const rectangles of [[[0,0,3,2]],[[0,1,3,2]],[[0,0,2,2],[0,2,3,2]],[[1,1,2,2]]])fixtures.push({doc:{type:'doc',content:[mergedTable(rectangles),p('tail')]}});
 const media=table(0);media.content[1].content[1].content=[{type:'horizontalRule'},p('after media')];fixtures.push({doc:{type:'doc',content:[media,p('tail')]}});
 const mediaOnly=table(0);mediaOnly.content[1].content[1].content=[{type:'horizontalRule'}];fixtures.push({doc:{type:'doc',content:[mediaOnly,p('tail')]}});
 const mixed=table(0);mixed.content[1].content[1].content=[p('first'),{type:'blockquote',content:[p('quote')]},{type:'codeBlock',content:[{type:'text',text:'let value = 1\nvalue'}]}];fixtures.push({doc:{type:'doc',content:[mixed,p('tail')]}});
 function load(doc,selection){const node=schema.nodeFromJSON(doc);node.check();editor.view.updateState(EditorState.create({doc:node,plugins:editor.state.plugins}));editor.view.dispatch(editor.state.tr.setSelection(selection(node)));}
 for(const [fixtureIndex,fixture] of fixtures.entries()){
  const node=schema.nodeFromJSON(fixture.doc),tables=[];node.descendants((child,pos)=>{if(child.type.name==='table')tables.push({node:child,pos});});
  const target=tables[fixture.target||0],map=TableMap.get(target.node),cells=[...new Set(map.map)].map(p=>p+target.pos+1),selections=[];
  for(const anchor of cells)for(const head of cells)selections.push(doc=>CellSelection.create(doc,anchor,head));
  const positions=[];target.node.descendants((child,pos)=>{if(child.type.name==='horizontalRule')selections.push(doc=>NodeSelection.create(doc,target.pos+1+pos));if(child.isTextblock){const start=target.pos+1+pos+1;positions.push(start,start+child.content.size);}});
  for(const position of positions)selections.push(doc=>TextSelection.create(doc,position));
  if(positions.length>3){selections.push(doc=>TextSelection.create(doc,positions[1],positions[positions.length-2]));selections.push(doc=>TextSelection.create(doc,positions[positions.length-2],positions[1]));}
  for(const [selectionIndex,select] of selections.entries())for(const backward of [false,true]){
   load(fixture.doc,select);const before=editor.state.doc.toJSON(),selection=editor.state.selection.toJSON();
   const event=new KeyboardEvent('keydown',{key:'Tab',code:'Tab',keyCode:9,which:9,shiftKey:backward,bubbles:true,cancelable:true});
   const accepted=!!editor.view.someProp('handleKeyDown',handler=>handler(editor.view,event));
   rows.push({fixtureIndex,selectionIndex,input:{operation:'tableTab',document:before,selection,backward},expected:{accepted,document:editor.state.doc.toJSON(),selection:editor.state.selection.toJSON()}});
  }
 }
 for(const wrapper of ['plain','bulletList','orderedList','taskList'])for(const backward of [false,true]){
  const itemType=wrapper==='taskList'?'taskItem':'listItem';
  const contents=wrapper==='plain'?[table(0,100,1),p('tail')]:[{type:wrapper,content:[{type:itemType,content:[p('previous')]},{type:itemType,content:[p('item'),table(0,100,1)]}]}];
  const document={type:'doc',content:contents},node=schema.nodeFromJSON(document),tables=[];node.descendants((child,pos)=>{if(child.type.name==='table')tables.push({node:child,pos});});const target=tables[0],map=TableMap.get(target.node);
  load(document,node=>TextSelection.create(node,target.pos+1+map.map[backward?0:99]+2));
  const before=editor.state.doc.toJSON(),selection=editor.state.selection.toJSON();
  const accepted=!!editor.view.someProp('handleKeyDown',handler=>handler(editor.view,new KeyboardEvent('keydown',{key:'Tab',code:'Tab',keyCode:9,which:9,shiftKey:backward,bubbles:true,cancelable:true})));
  rows.push({limit:wrapper,input:{operation:'tableTab',document:before,selection,backward},expected:{accepted,document:editor.state.doc.toJSON(),selection:editor.state.selection.toJSON()}});
 }
 app.destroy();return rows;
}
const js=`(${oracle.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('data:text/html,<!DOCTYPE html><html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(result));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:120000});assert.equal(run.status,0,run.stderr+run.stdout);
const cases=JSON.parse(fs.readFileSync(output,'utf8')),input=path.join(root,'input.json'),native=path.join(root,'native.json');fs.writeFileSync(input,JSON.stringify(cases.map(row=>row.input)));
const result=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--document-cases',input,native],{encoding:'utf8',timeout:120000});assert.equal(result.status,0,result.stdout+result.stderr);
function canonical(value){if(Array.isArray(value))return value.map(canonical);if(value&&typeof value==='object'){const result={};for(const [key,child] of Object.entries(value)){if(key==='content'&&Array.isArray(child)&&!child.length)continue;result[key]=canonical(child);}return result;}return value;}
const samples=[],seen=new Set();
for(const row of cases){
 const s=row.input.selection,group=`${row.limit||row.fixtureIndex}/${s.type}/${s.anchor>s.head?'reverse':'forward'}/${row.input.backward}/${row.expected.accepted}/${JSON.stringify(row.input.document)!==JSON.stringify(row.expected.document)}`;
 if(!seen.has(group)){seen.add(group);samples.push(row);}
}
fs.writeFileSync(process.env.KANGAROO_NATIVE_TABLE_TAB_FIXTURE||'/private/tmp/kangaroo-native-table-tab-cases.json',JSON.stringify(samples));
const actual=JSON.parse(fs.readFileSync(native,'utf8'));let failures=0;
for(let i=0;i<cases.length;i++)try{assert.deepEqual(canonical(actual[i]),canonical(cases[i].expected));}catch{failures++;if(failures<=8)console.error(JSON.stringify({case:i,input:cases[i].input,actual:actual[i],expected:cases[i].expected}));}
assert.equal(failures,0,`${failures} mismatches; ${root}`);
console.log(`PASS ${cases.length} native table Tab/Shift-Tab keymap cases match original acceptance, document, text/node/cell selection and row insertion.`);
