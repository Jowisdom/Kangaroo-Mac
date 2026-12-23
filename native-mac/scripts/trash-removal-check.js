// Calls the old renderer's actual deletion and retention functions, without Electron.
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),vm=require('node:vm'),assert=require('node:assert/strict');
const {spawnSync}=require('node:child_process'),storage=require('../../bundle-storage');
const root=fs.realpathSync(fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-trash-removal-oracle-')));
const binary=path.resolve(__dirname,'../.build/debug/KangarooCoreChecks');
const now=Date.parse('2026-12-01T00:00:00Z');
class FixedDate extends Date { constructor(...args){super(...(args.length?args:[now]));} static now(){return now;} }
const source=fs.readFileSync(path.resolve(__dirname,'../../renderer.js'),'utf8');
const context=vm.createContext({fs,path,Date:FixedDate,console,window:{confirm:()=>true,localStorage:{getItem:()=>null}},t:s=>s,alert:s=>{throw Error(s)},
 APP_TRASH_DIR_NAME:'回收站',APP_TRASH_META_DIR_NAME:'.meta',APP_TRASH_META_FILE:'meta.json',APP_TRASH_PAYLOAD_DIR_NAME:'payload',
 VALID_TRASH_RETENTION_DAYS:new Set([0,7,30,90,180]),DEFAULT_TRASH_SETTINGS:{retentionDays:30},TRASH_SETTINGS_KEY:'codex.trash.settings.v1',workspaceRootPath:'',
 ensureDirectory:p=>fs.mkdirSync(p,{recursive:true}),readJsonFileIfExists:p=>{try{return JSON.parse(fs.readFileSync(p));}catch{return null;}},
 refreshAfterTrashMutation:()=>{},isSameOrNestedPath:(p,r)=>p===r||p.startsWith(r+path.sep),findContainingTextBundlePath:()=>''});
for(const name of ['normalizeTrashSettings','loadTrashSettings','getTrashBaseRootForPath','getTrashRootPath','getTrashMetaDir','ensureWorkspaceTrashRoot','readTrashItemMeta','findTrashItemByPayloadPath','cleanupTrashForRoot','permanentlyDeleteTrashPath','emptyWorkspaceTrash']) {
 const start=source.indexOf('function '+name+'(');assert.ok(start>=0,name);vm.runInContext(source.slice(start,source.indexOf('\n}',start)+2),context);
}
function fixture(name){const base=path.join(root,name),bundle=path.join(base,'fixture.kangaroo');storage.commitBundleFilesSync({folderPath:bundle,documentJson:{type:'doc',content:[{type:'paragraph'}]},markdown:'\n',manifest:{documentId:name}});fs.mkdirSync(path.join(base,'回收站/.meta'),{recursive:true});return {base,bundle};}
function item(f,id,age,{directory=false,date=null}={}){const payload=path.join(f.base,'回收站',id),meta=path.join(f.base,'回收站/.meta',id+'.json');if(directory){fs.mkdirSync(path.join(payload,'empty'),{recursive:true});fs.writeFileSync(path.join(payload,'.hidden'),'bytes');}else fs.writeFileSync(payload,'bytes');fs.utimesSync(payload,new Date(now-age),new Date(now-age));fs.writeFileSync(meta,JSON.stringify({id,displayName:id,originalPath:path.join(f.bundle,'attachments',id),payloadPath:payload,metaPath:meta,deletedAt:date??new Date(now-age).toISOString(),unknown:{keep:true}}));return {payload,meta};}
function native(action,f,...args){const r=spawnSync(binary,[action,f.bundle,...args.map(String)],{encoding:'utf8'});assert.equal(r.status,0,r.stdout+r.stderr);return r.stdout.trim();}
function remaining(f){return fs.readdirSync(path.join(f.base,'回收站')).filter(n=>n!=='.native-recovery').sort();}
let checks=0;
for(const days of [0,7,30,90,180]) {
 const a=fixture('native-'+days),b=fixture('legacy-'+days);
 for(const f of [a,b]) {
  for(const [name,offset] of [['before',-1],['boundary',0],['after',1]])item(f,name,days*86400000-offset);
  item(f,'folder',400*86400000,{directory:true});item(f,'recent',0);
  fs.writeFileSync(path.join(f.base,'回收站/.meta/broken.json'),'not JSON');fs.writeFileSync(path.join(f.base,'回收站/orphan'),'keep');
 }
 const actual=Number(native('--trash-cleanup',a,days,now/1000)),expected=context.cleanupTrashForRoot(b.base,{retentionDays:days});
 assert.equal(actual,expected,'count '+days);assert.deepEqual(remaining(a),remaining(b),'payloads '+days);
 assert.deepEqual(fs.readdirSync(path.join(a.base,'回收站/.meta')).sort(),fs.readdirSync(path.join(b.base,'回收站/.meta')).sort());checks++;
}
// Intentional difference from Electron: neither file mtime nor an unknown
// retention preference establishes that permanent deletion is warranted.
for(const days of [30,-1]) {
 const a=fixture('guard-'+days);
 const old=item(a,'old',400*86400000,days===30?{date:'invalid',directory:true}:{});
 assert.equal(Number(native('--trash-cleanup',a,days,now/1000)),0);
 assert.ok(fs.existsSync(old.payload) && fs.existsSync(old.meta));
}
console.log('PASS native retention guards: keep items with an unknown deletion time or retention preference.');
for(const directory of [false,true]) {
 const a=fixture('native-delete-'+directory),b=fixture('legacy-delete-'+directory);
 const aa=item(a,'selected',0,{directory}),bb=item(b,'selected',0,{directory});
 item(a,'keep',0);item(b,'keep',0);context.workspaceRootPath=b.base;
 native('--trash-permanent',a,aa.meta);assert.equal(context.permanentlyDeleteTrashPath(bb.payload),true);
 assert.deepEqual(remaining(a),remaining(b));checks++;
 for(const f of [a,b]){fs.mkdirSync(path.join(f.base,'回收站/orphan/empty'),{recursive:true});fs.writeFileSync(path.join(f.base,'回收站/orphan/.hidden'),'orphan');}
 native('--trash-empty',a,'unused');assert.equal(context.emptyWorkspaceTrash(b.base),true);
 assert.deepEqual(remaining(a),remaining(b));assert.deepEqual(fs.readdirSync(path.join(a.base,'回收站/.meta')),[]);checks++;
}
console.log(`PASS ${checks} actual old/native trash-management comparisons: retention choices, cutoff milliseconds, invalid records, files/directories, selected deletion and orphan-inclusive empty.`);
console.log('Fixture: '+root);
