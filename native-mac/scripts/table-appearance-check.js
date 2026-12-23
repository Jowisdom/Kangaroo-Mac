// Compare native geometry with the real editor node view and existing macOS CSS.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const cases=JSON.parse(fs.readFileSync(process.argv[2]||'/private/tmp/kangaroo-native-table-layout-cases.json','utf8'));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-appearance-'));
const output=path.join(root,'browser.json'),main=path.join(root,'main.cjs');
async function measure(editorPath,modulePath,cases){
 const root=require('path').dirname(editorPath),runtime=require(require('path').join(root,'native-mac/scripts/original-editor-runtime.js'));runtime.install(modulePath);
 const html=require('fs').readFileSync(require('path').join(root,'index.html'),'utf8');
 const style=document.createElement('style');style.textContent=[...html.matchAll(/<style>([\s\S]*?)<\/style>/g)].map(m=>m[1]).join('\n');document.head.append(style);
 document.body.className='is-macos';document.body.style='display:block;margin:0;overflow:auto';
 const host=document.createElement('div');host.style='padding:0;box-sizing:content-box;font:16px -apple-system;line-height:1.3;--editor-line-height:1.3;--editor-width:100%;';document.body.append(host);
 const app=require(editorPath).createWysiwygEditor(host,'',{fontFamily:'-apple-system',fontSize:16});runtime.verify();app.updateOptions({fontFamily:'-apple-system',fontSize:16});
 host.querySelector('.wysiwyg-editor-host').style.padding='0';
 const layout=require(require('path').join(root,'table-layout.js'));
 const rows=[];
 for(const row of cases){
  host.style.width=row.available+'px';
  app.editor.commands.setContent(row.document);
  await new Promise(r=>setTimeout(r,60));
  const wrapper=host.querySelector('.tableWrapper'),table=wrapper.querySelector('table');
  const cells=[...table.rows].flatMap((tr,row)=>[...tr.cells].map(cell=>{
   const css=getComputedStyle(cell),rect=cell.getBoundingClientRect();
   const p=cell.querySelector('p'),pc=getComputedStyle(p);
   return {font:pc.font,fontFamily:pc.fontFamily,fontSize:pc.fontSize,lineHeight:pc.lineHeight,pHeight:p.getBoundingClientRect().height,margin:pc.margin,padding:pc.padding,row,width:rect.width,height:rect.height,paddingX:parseFloat(css.paddingLeft),paddingY:parseFloat(css.paddingTop),bold:Number(getComputedStyle(cell.querySelector('p')).fontWeight)>=700};
  }));
  rows.push({available:wrapper.getBoundingClientRect().width,clientWidth:wrapper.clientWidth,widths:layout.getRenderedColumnWidths(app.editor,app.editor.state.doc.child(0),0),tableWidth:table.getBoundingClientRect().width,cells});
 }
 app.destroy();return rows;
}
const js=`(${measure.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')},${JSON.stringify(cases)})`;
fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,width:1500,height:1000,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('data:text/html;charset=utf-8,'+encodeURIComponent('<!DOCTYPE html><html><head></head><body></body></html>'));const rows=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(rows));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});assert.equal(run.status,0,run.stderr+run.stdout);
const rows=JSON.parse(fs.readFileSync(output,'utf8'));assert.equal(rows.length,cases.length);
for(let index=0;index<cases.length;index++){
 const native=cases[index],browser=rows[index];assert.equal(browser.available,native.available);
 // clientWidth rounds to CSS pixels, while native and DOM frames can have half-point widths.
 assert.equal(browser.clientWidth,Math.round(native.available));
 assert.deepEqual(browser.widths,native.widths,`column widths ${index}`);
 assert.ok(Math.abs(browser.tableWidth-native.tableWidth)<=1.1,`table width ${index}: ${JSON.stringify({native,browser})}`);
 assert.equal(browser.cells.length,native.cells.length);
 for(let i=0;i<native.cells.length;i++){
  const a=native.cells[i],b=browser.cells[i];
  assert.equal(b.fontFamily,'-apple-system');assert.equal(b.fontSize,'16px');
  for(const key of ['paddingX','paddingY','bold'])assert.equal(a[key],b[key],`${index} cell ${i} ${key}`);
  assert.ok(Math.abs(a.width-b.width)<=1.1,`cell width ${index}/${i}: ${a.width} != ${b.width}`);
  assert.ok(Math.abs(a.height-b.height)<=2,`cell height ${index}/${i}: ${a.height} != ${b.height}`);
 }
}
console.log(`PASS ${cases.length} native table layouts match original editor CSS: auto/fixed/merged geometry, padding and header weight (within 2pt text rounding).`);
