// Development-only: obtain the installed application's actual schema, including
// defining/isolating boundaries and default attributes. No browser ships in the app.
const fs=require('node:fs'),os=require('node:os'),path=require('node:path'),assert=require('node:assert/strict');
const {spawnSync}=require('node:child_process');
module.exports=function editorSchema(){
 const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-schema-'));
 const output=path.join(root,'schema.json'),main=path.join(root,'main.cjs');
 function read(editorPath,modulePath){
  const oracleRuntime=require(require('path').join(require('path').dirname(editorPath),'native-mac/scripts/original-editor-runtime.js'));oracleRuntime.install(modulePath);
  const host=document.createElement('div');document.body.append(host);
  const app=require(editorPath).createWysiwygEditor(host,'');oracleRuntime.verify();
  try{
   const schema=app.editor.schema,out={nodes:{},marks:{}};
   for(const kind of ['nodes','marks'])for(const [name,type] of Object.entries(schema[kind])){
    const spec={};for(const key of ['content','group','marks','inline','atom','defining','definingAsContext','definingForContent','isolating','attrs','excludes','inclusive','spanning','tableRole'])if(type.spec[key]!==undefined)spec[key]=type.spec[key];
    out[kind][name]=spec;
   }
   return out;
  }finally{app.destroy();host.remove();}
 }
 const js=`(${read.toString()})(${JSON.stringify(path.resolve(__dirname,'../../wysiwyg-editor.js'))},${JSON.stringify(process.env.NODE_PATH||'')})`;
 fs.writeFileSync(main,`const {app,BrowserWindow,ipcMain}=require('electron');ipcMain.on('cache:getPdfPreviewCacheDirSync',e=>{e.returnValue=''});app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('about:blank');const result=await w.webContents.executeJavaScript(${JSON.stringify(js)});require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(result));app.exit(0)}catch(e){console.error(e);app.exit(1)}});`);
 const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
 const result=spawnSync(process.env.KANGAROO_ELECTRON||'/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron',[main],{encoding:'utf8',env,timeout:30000});
 assert.equal(result.status,0,result.stderr+result.stdout);assert.ok(fs.existsSync(output),'Missing original editor schema');
 return JSON.parse(fs.readFileSync(output,'utf8'));
};
