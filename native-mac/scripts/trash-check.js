// Development-only interchange with the actual renderer's recycle-bin functions.
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),vm=require('node:vm'),assert=require('node:assert/strict');
const {spawnSync}=require('node:child_process');
const storage=require('../../bundle-storage');
const root=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-trash-oracle-')));
const bundle=path.join(root,'中文.kangaroo'),binary=path.resolve(__dirname,'../.build/debug/KangarooCoreChecks');
const doc={type:'doc',unknown:{keep:true},content:[{type:'paragraph',content:[{type:'text',text:'保留正文'}]}]};
storage.commitBundleFilesSync({folderPath:bundle,documentJson:doc,markdown:'保留正文\n',manifest:{documentId:'trash-interop'}});
fs.mkdirSync(path.join(bundle,'attachments'));
const before=['document.json','text.md','manifest.json'].map(n=>fs.readFileSync(path.join(bundle,n)));
const source=fs.readFileSync(path.resolve(__dirname,'../../renderer.js'),'utf8');
const names=['createTrashItemId','getPathSizeSync','getTrashBaseRootForPath','getTrashRootPath','getTrashMetaDir','ensureWorkspaceTrashRoot','getUniqueRestorePath','readTrashItemMeta','getUniqueTrashPayloadPath','isImageFilePath','movePathRobustSync','movePathToTrash','restoreTrashItem'];
const context=vm.createContext({fs,path,crypto:require('node:crypto'),console,workspaceRootPath:root,
 APP_TRASH_DIR_NAME:'回收站',APP_TRASH_META_DIR_NAME:'.meta',APP_TRASH_META_FILE:'meta.json',APP_TRASH_PAYLOAD_DIR_NAME:'payload',
 ensureDirectory:p=>fs.mkdirSync(p,{recursive:true}),readJsonFileIfExists:p=>fs.existsSync(p)?JSON.parse(fs.readFileSync(p)):null,
 writeJsonFile:(p,v)=>fs.writeFileSync(p,JSON.stringify(v)),cleanupTrashForRoot:()=>{}, // retention is outside interchange checks
 isSameOrNestedPath:(p,r)=>p===r||p.startsWith(r+path.sep),findContainingTextBundlePath:()=>bundle});
for(const name of names){const start=source.indexOf('function '+name+'(');assert.ok(start>=0);vm.runInContext(source.slice(start,source.indexOf('\n}',start)+2),context);}
function native(action,value){const result=spawnSync(binary,[action,bundle,value],{encoding:'utf8'});assert.equal(result.status,0,result.stdout+result.stderr);return result.stdout.trim();}
let count=0;
for(const [index,name] of ['空格 #%.bin','.hidden','image.png','资料'].entries()) {
 const original=path.join(bundle,'attachments',name),isDirectory=index===3;
 const bytes=Buffer.from([0,255,index,10]);
 function write(){if(isDirectory){fs.mkdirSync(path.join(original,'empty'),{recursive:true});fs.writeFileSync(path.join(original,'.hidden'),bytes);}else fs.writeFileSync(original,bytes);}
 function verify(p){assert.deepEqual(fs.readFileSync(isDirectory?path.join(p,'.hidden'):p),bytes);if(isDirectory)assert.deepEqual(fs.readdirSync(path.join(p,'empty')),[]);}
 write();const metaPath=native('--trash-delete','attachments/'+name),meta=context.readTrashItemMeta(metaPath);
 assert.equal(path.join(fs.realpathSync(path.dirname(meta.originalPath)),path.basename(meta.originalPath)),original);assert.equal(meta.size,bytes.length);assert.equal(meta.type,index===2?'image':'attachment');assert.equal(meta.isDirectory,isDirectory);
 assert.match(meta.id,/^\d{8}-\d{6}Z-[0-9a-f]{12}$/);assert.equal(meta.relativePath,path.relative(root,original));
 const legacyRestored=context.restoreTrashItem(meta);assert.ok(legacyRestored);verify(legacyRestored.restoredPath);count++;
 const deleted=context.movePathToTrash(original,{bundlePath:bundle,type:index===2?'image':'attachment'});assert.equal(deleted.ok,true,deleted.error);
 // Existing same-name data must survive native restore.
 write();const restored=native('--trash-restore',deleted.item.metaPath);assert.notEqual(restored,original);verify(restored);verify(original);count++;
}
// Early version's items/<id>/payload layout, with no payloadPath field.
const old=path.join(root,'回收站/items/legacy');fs.mkdirSync(path.join(old,'payload'),{recursive:true});fs.writeFileSync(path.join(old,'payload/old.bin'),'old');
const legacyMeta=path.join(old,'meta.json');fs.writeFileSync(legacyMeta,JSON.stringify({id:'legacy',displayName:'old.bin',originalPath:path.join(bundle,'attachments/old.bin'),future:{keep:1}}));
assert.equal(fs.readFileSync(native('--trash-restore',legacyMeta),'utf8'),'old');count++;
for(const [i,name] of ['document.json','text.md','manifest.json'].entries())assert.deepEqual(fs.readFileSync(path.join(bundle,name)),before[i]);
assert.equal(storage.inspectBundleFilesSync(bundle).ok,true);
console.log(`PASS ${count} native ↔ original recycle-bin exchanges: file/folder/hidden/percent paths, image type, identity, bytes, empty folders, restore collisions, legacy layout; document bytes unchanged.`);
console.log('Fixture: '+root);
