// Development-only comparison with the actual old editor; never bundled in the app.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-rename-oracle-'));
const bundle=path.join(root,'fixture.kangaroo');fs.mkdirSync(path.join(bundle,'attachments'),{recursive:true});
const rows=[];
for(const [i,name] of ['report.pdf','中文 space.pdf','100%#file.bin','notes.txt'].entries()) {
 const source=path.join(bundle,'attachments',name),destination=path.join(bundle,'attachments','new-'+name);fs.writeFileSync(source,'bytes');
 const href='attachments/'+encodeURIComponent(name);
 for(const type of ['kangarooAttachment','kangarooPdf','kangarooVideo','source','legacy']) {
  let node;
  if(['source','legacy'].includes(type))node={type:'paragraph',content:[{type:'text',text:type==='source'?`[我的说明](${href})`:'以前的标签',marks:[{type:'link',attrs:{href,title:null}}]}]};
  else node={type,attrs:{href,label:name,id:'node-'+i,width:560}};
  rows.push({root:bundle,source,destination,directory:false,document:{type:'doc',content:[node,{type:'paragraph'}]}});
 }
}
const source=path.join(bundle,'attachments','folder'),destination=path.join(bundle,'attachments','renamed-folder');fs.mkdirSync(source);fs.writeFileSync(path.join(source,'child.txt'),'child');
for(const href of ['attachments/folder','attachments/folder/child.txt']) for(const type of ['kangarooAttachment','source']) {
 const node=type==='source'?{type:'paragraph',content:[{type:'text',text:`[保留标签](${href})`,marks:[{type:'link',attrs:{href,title:null}}]}]}:{type,attrs:{href,label:'before',id:'folder',width:560}};
 rows.push({root:bundle,source,destination,directory:true,document:{type:'doc',content:[node,{type:'paragraph'}]}});
}
const input=path.join(root,'input.json'),output=path.join(root,'native.json'),result=path.join(root,'result.json');fs.writeFileSync(input,JSON.stringify(rows));
function oracle(rows,binary,temp,editorPath,modulePath){
 const oracleRuntime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));oracleRuntime.install(modulePath);
 const renderer=require('fs').readFileSync(require('path').join(require('path').dirname(editorPath),'renderer.js'),'utf8');
 globalThis.path=require('path');globalThis.url=require('url');globalThis.os=require('os');
 globalThis.ALLOWED_EXTERNAL_PROTOCOLS=new Set(['http:','https:','mailto:','zotero:']);globalThis.isMarkdownFilePath=p=>['.md','.markdown'].includes(path.extname(p).toLowerCase());
 for(const name of ['safeDecodeUri','getHrefProtocol','isAllowedExternalHref','resolvePreviewLinkTarget']){const start=renderer.indexOf('function '+name+'(');globalThis[name]=(0,eval)('('+renderer.slice(start,renderer.indexOf('\n}',start)+2)+')');}
 const mod=require(editorPath),host=document.createElement('div');document.body.append(host);const app=mod.createWysiwygEditor(host,'');oracleRuntime.verify();
 function decode(value){try{return decodeURIComponent(value)}catch{return value}}
 function projection(node){
  const out={type:node.type};
  if(node.attrs?.href){out.href=decode(node.attrs.href);out.label=node.attrs.label;out.id=node.attrs.id;out.width=node.attrs.width;}
  if(node.text){const parsed=mod.parseEditableMarkdownLinkSource(node.text);out.text=parsed?.label||node.text;const link=node.marks?.find(m=>m.type==='link');if(link)out.link=decode(link.attrs.href);}
  if(node.content)out.content=node.content.map(projection);
  return out;
 }
 try{return rows.map((row,i)=>{
  try {
  window.currentPath=row.root;app.setBundlePath(row.root);app.setDocumentJson(row.document,{emitChange:false});
  const fs=require('fs'),input=require('path').join(temp,'case-'+i+'.json'),out=input+'.out';
  fs.writeFileSync(input,JSON.stringify([{...row,document:app.editor.getJSON()}]));
  const run=require('child_process').spawnSync(binary,['--rename-cases',input,out],{encoding:'utf8'});
  if(run.status!==0)throw new Error(run.stderr+run.stdout);
  const native=JSON.parse(fs.readFileSync(out))[0];
  fs.renameSync(row.source,row.destination);
  let changed=app.repairRenderedAttachmentNodesByAbsolutePath(row.source,row.destination);
  changed=app.updateAttachmentReferencesAfterRename(row.source,row.destination)||changed;
  if(!changed)app.refreshDisplayState();
  const old=projection(app.editor.getJSON()),next=projection(app.editor.schema.nodeFromJSON(native).toJSON());
  function targetsExist(node){return (!node.href||fs.existsSync(require('path').resolve(row.root,node.href)))&&(!node.link||fs.existsSync(require('path').resolve(row.root,node.link)))&&(node.content||[]).every(targetsExist)}
  const oldTargetsExist=targetsExist(old),nextTargetsExist=targetsExist(next);
  fs.renameSync(row.destination,row.source);
  return {row,old,next,oldTargetsExist,nextTargetsExist};
  } catch(error) { const fs=require('fs');if(fs.existsSync(row.destination)&&!fs.existsSync(row.source))fs.renameSync(row.destination,row.source);return {row,error:error.stack||String(error)}; }
 });}finally{app.destroy();host.remove();}
}
const js=`(${oracle.toString()})(${JSON.stringify(rows)},${JSON.stringify(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'))},${JSON.stringify(root)},${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
const main=path.join(root,'oracle.cjs');fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});w.webContents.on('render-process-gone',(_,d)=>console.error('renderer gone',d));w.webContents.on('console-message',(_,level,message)=>{if(level>=2)console.error(message)});await w.loadURL('data:text/html,<html><body></body></html>');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(result)},JSON.stringify(result,null,2));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});assert.equal(run.status,0,run.stdout+run.stderr);
assert.ok(fs.existsSync(result),run.stdout+'\n'+run.stderr+'\nMissing oracle result');
let failures=0,matches=0,repairedDescendants=0;
for(const row of JSON.parse(fs.readFileSync(result))){try{
 assert.ok(!row.error,row.error);assert.ok(row.old && row.next);
 if(row.row.directory && !row.oldTargetsExist && row.nextTargetsExist){
  // The old renderer checks isDirectory after fs.rename, so child references
  // retain their missing old path. Native rename must keep those files reachable.
  const expected=JSON.parse(JSON.stringify(row.old).replaceAll('attachments/folder/','attachments/renamed-folder/'));
  assert.deepEqual(row.next,expected);repairedDescendants++;
 }else{assert.deepEqual(row.next,row.old);matches++;}
}catch(e){failures++;console.error(JSON.stringify(row));}}
console.log(`${matches}/${rows.length} rename projections match the old editor; ${repairedDescendants} directory-child cases fix verified stale old references. ${result}`);
assert.equal(failures,0);assert.equal(matches,22);assert.equal(repairedDescendants,2);
