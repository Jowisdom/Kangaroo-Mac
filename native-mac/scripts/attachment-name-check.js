// Development-only comparison against the original renderer's filename allocators.
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),vm=require('node:vm'),assert=require('node:assert/strict'),{spawnSync}=require('node:child_process');
const temp=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-name-oracle-'));
const source=fs.readFileSync(path.resolve(__dirname,'../../renderer.js'),'utf8');
const date='2026-12-01T12:34:56Z',nonce='12345678-90ab-cdef-1234-567890abcdef';
class FixedDate extends Date { constructor(...args){super(...(args.length?args:[date]));} }
const context=vm.createContext({fs,path,Date:FixedDate,crypto:{randomUUID:()=>nonce},window:{currentPath:''},SESSION_HISTORY_DIR_NAME:'.kangaroo-session-history',RECOVERY_DIR_NAME:'.kangaroo-recovery',LEGACY_RECOVERY_DIR_NAMES:['recovery','.kangaroo-recoery']});
for(const name of ['getRecoveryRootCandidates','doesEntryNameExist','generateUniqueEntryName','generateFileName']) {
 const start=source.indexOf('function '+name+'(');assert.ok(start>=0);vm.runInContext(source.slice(start,source.indexOf('\n}',start)+2),context);
}
const rows=[],expected=[];
function touch(p){fs.mkdirSync(path.dirname(p),{recursive:true});fs.writeFileSync(p,'occupied');}
for(const name of ['报告 100%#.pdf','file.tar.gz','README','.env','trailing.','..hidden','éclair.txt','e\u0301clair.txt','表格 🦘.pdf','photo.JPG','...']) {
 for(const count of [0,1,3,12]) {
  const root=path.join(temp,String(rows.length)+'.kangaroo'),target=path.join(root,'attachments');fs.mkdirSync(target,{recursive:true});context.window.currentPath=root;
  for(let i=0;i<count;i++)touch(path.join(target,context.generateUniqueEntryName(target,name)));
  const value=context.generateUniqueEntryName(target,name);
  rows.push({root,name,mode:'file'});expected.push('attachments/'+value);
 }
}
for(const mode of ['image','copy-image']) for(const count of [0,1,3,12]) {
 const root=path.join(temp,String(rows.length)+'.kangaroo'),target=path.join(root,'attachments/images');fs.mkdirSync(target,{recursive:true});context.window.currentPath=root;
 const generate=()=>mode==='image'?context.generateFileName(target):context.generateUniqueEntryName(target,'photo.jpg');
 for(let i=0;i<count;i++)touch(path.join(target,generate()));
 const candidate=generate();
 // Reserve both the modern nested location and the old images-only history layout.
 touch(path.join(root,'.kangaroo-session-history/attachments/images',candidate));
 const candidate2=generate();touch(path.join(root,'.kangaroo-recovery/images',candidate2));
 rows.push({root,name:'photo.jpg',mode,date,nonce});expected.push('attachments/images/'+generate());
}
for(const recovery of ['.kangaroo-session-history','.kangaroo-recovery','recovery','.kangaroo-recoery']) {
 const root=path.join(temp,String(rows.length)+'.kangaroo'),target=path.join(root,'attachments');fs.mkdirSync(target,{recursive:true});context.window.currentPath=root;
 touch(path.join(root,recovery,'attachments/name.txt'));fs.symlinkSync(path.join(root,'missing'),path.join(target,'name-01.txt'));
 rows.push({root,name:'name.txt',mode:'file'});expected.push('attachments/'+context.generateUniqueEntryName(target,'name.txt'));
}
const input=path.join(temp,'input.json'),output=path.join(temp,'output.json');fs.writeFileSync(input,JSON.stringify(rows));
const result=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--asset-name-cases',input,output],{encoding:'utf8'});assert.equal(result.status,0,result.stdout+result.stderr);
const actual=JSON.parse(fs.readFileSync(output));for(let i=0;i<rows.length;i++)assert.equal(actual[i],expected[i],JSON.stringify(rows[i]));
console.log(`PASS ${rows.length} native/original attachment names: readable basenames, numeric suffixes, Unicode/dot names, images, recovery reservations and broken links.`);
console.log('Fixture: '+temp);
