// Executes the original renderer resolver in a closed development VM; no browser or shell opening.
const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),url=require('node:url'),vm=require('node:vm'),assert=require('node:assert/strict');
const {spawnSync}=require('node:child_process');
const renderer=fs.readFileSync(path.resolve(__dirname,'../../renderer.js'),'utf8');
function source(name){const start=renderer.indexOf(`function ${name}(`);assert.ok(start>=0);return renderer.slice(start,renderer.indexOf('\n}',start)+2);}
const context=vm.createContext({URL,url,path,os:{homedir:()=>'/Users/native-fixture'},window:{currentPath:''},process:{cwd:()=>'/fixture'},ALLOWED_EXTERNAL_PROTOCOLS:new Set(['http:','https:','mailto:','zotero:']),isMarkdownFilePath:p=>['.md','.markdown'].includes(path.extname(p).toLowerCase())});
vm.runInContext(['safeDecodeUri','getHrefProtocol','isAllowedExternalHref','resolvePreviewLinkTarget'].map(source).join('\n'),context);
const hrefs=['','#heading','%23heading','https://example.com','https://example.com/%E4%B8%AD%E6%96%87?q=a%26b#part','HTTP://example.com/a%2Fb','https://example.com/a%20b','mailto:hello@example.com','zotero://select/library/items/ABC','javascript:alert(1)','data:text/plain,hello','tel:123','ftp://example.com/file','attachments/report.pdf','./attachments/report.pdf','assets/中文%20文件.png','../other.kangaroo','../../outside.txt','~/资料/a.txt','/tmp/中文.txt','./literal%23.txt','bad%ZZ.txt','bad%FF.txt','a%2520b.txt','semi%3Bcolon.txt','file:///tmp/a%20b.txt','file://localhost/tmp/a.txt','file:///tmp/a%2Fb.txt','file://server/a.txt','file:///tmp/%E4%B8%AD%E6%96%87.txt','www.example.com'];
const fixtures=['/workspace/资料.kangaroo','/workspace/note.md','/workspace/note.MARKDOWN'].flatMap(document=>hrefs.map(href=>({href,document,home:'/Users/native-fixture'})));
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-link-target-')),input=path.join(root,'input.json'),output=path.join(root,'native.json');fs.writeFileSync(input,JSON.stringify(fixtures));
const run=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--link-target-cases',input,output],{encoding:'utf8'});assert.equal(run.status,0,run.stdout+run.stderr);
const actual=JSON.parse(fs.readFileSync(output));let failures=0;
for(const [index,row] of fixtures.entries()){
 context.window.currentPath=row.document;context.href=row.href;
 let expected;try{expected=vm.runInContext('resolvePreviewLinkTarget(href)',context);expected=JSON.parse(JSON.stringify(expected));if(expected?.type==='external'){expected.value=new URL(expected.value).href;if(actual[index]?.type==='external')actual[index].value=new URL(actual[index].value).href;}}catch{expected={error:true};}
 try{assert.deepEqual(actual[index],expected)}catch{failures++;console.error(JSON.stringify({row,expected,actual:actual[index]}));}
}
console.log(`${fixtures.length-failures}/${fixtures.length} link target cases match original macOS renderer. ${root}`);assert.equal(failures,0);
