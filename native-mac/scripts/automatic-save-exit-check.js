// Exercise actual NSApplication termination, not an injected completion callback.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const storage=require('../../bundle-storage');
function checkExit(binary,temp) {
 const paragraph=text=>({type:'paragraph',content:[{type:'text',text}]});
 for(const mode of ['--autosave-exit','--autosave-window-close','--autosave-save-then-exit','--autosave-save-then-window-close','--autosave-close-then-quit','--autosave-save-close-then-quit']) {
  const bundle=path.join(temp,mode.slice(2)+'.kangaroo'),scratchRecord=path.join(temp,mode.slice(2)+'.json');
  const document={type:'doc',futureExit:true,content:[paragraph('退出前正文')]};
  const before=storage.commitBundleFilesSync({folderPath:bundle,documentJson:document,markdown:'退出前正文\n',manifest:{documentId:mode}});
  const result=spawnSync(binary,['--ui-smoke',mode,bundle],{encoding:'utf8',timeout:20000,env:{...process.env,KANGAROO_NATIVE_EXIT_SCRATCH_PATH:scratchRecord}});
  assert.equal(result.status,0,`${mode}: ${result.error?.message||result.signal||''} ${result.stderr} ${result.stdout}`);
  const after=storage.inspectBundleFilesSync(bundle);assert.equal(after.ok,true);
  assert.deepEqual(JSON.parse(after.documentText),{...document,content:[...document.content,paragraph('自动保存退出验证')]});
  assert.equal(after.manifest.revision,before.manifest.revision+1);assert.equal(after.manifest.documentId,mode);
  assert.ok(!fs.existsSync(path.join(bundle,'.native-recovery'))||fs.readdirSync(path.join(bundle,'.native-recovery')).length===0);
  const temporary=JSON.parse(fs.readFileSync(scratchRecord));
  assert.ok(!fs.existsSync(temporary.scratch),`${mode}: untitled scratch survived normal termination`);
  assert.ok(!fs.existsSync(temporary.preview),`${mode}: preview scratch survived normal termination`);
 }
 console.log('PASS 6 actual native quit/close sequences during background write: complete files, exact latest document, identity, one revision and normal-exit scratch cleanup.');
}
module.exports={checkExit};
if(require.main===module)checkExit(process.env.KANGAROO_NATIVE_BINARY||path.resolve(__dirname,'../.build/debug/KangarooNative'),fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-autosave-exit-')));
