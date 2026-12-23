// Development-only oracle: Node/Electron is not used by the native application.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const storage = require('../../bundle-storage');
const temp = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-native-interop-'));
const bundle = path.join(temp, 'Native Compatibility.kangaroo');
const paragraph = text => ({type:'paragraph',content:[{type:'text',text}]});
const doc = {type:'doc', extraRoot:{keep:true},content:[
 {type:'heading',attrs:{level:1},content:[{type:'text',text:'中文与 emoji 👩🏽‍💻'}]},
 {type:'paragraph',attrs:{keep:'unknown'},content:[{type:'text',text:'格式',marks:[{type:'bold'},{type:'textColor',attrs:{color:'#32865b'}}]},{type:'kangarooInlineMath',attrs:{latex:'x^2',delimiter:'dollar'}}]},
 {type:'codeBlock',attrs:{language:'swift',custom:'preserved'},content:[{type:'text',text:'let greeting = "你好 👩🏽‍💻"\nprint(greeting)\n'}]},
 {type:'taskList',content:[{type:'taskItem',attrs:{checked:false,id:'task-stable',calendar:{startDate:'2026-11-30'},nativeUnknown:[1,2]},content:[paragraph('安排'),{type:'taskList',content:[{type:'taskItem',attrs:{checked:true},content:[paragraph('子任务')]}]}]}]},
 {type:'table',attrs:{layoutMode:'fixed'},content:[{type:'tableRow',content:[{type:'tableHeader',attrs:{colwidth:[160],colspan:1,rowspan:1},content:[paragraph('表头')]}]},{type:'tableRow',content:[{type:'tableCell',attrs:{colwidth:[160],colspan:1,rowspan:1},content:[paragraph('正文')]}]}]},
 {type:'kangarooAttachment',attrs:{href:'attachments/example.bin',label:'附件',id:'asset-stable',width:560}},
 {type:'kangarooBlockMath',attrs:{latex:'a+b',delimiter:'bracket'}}
]};
const first = storage.commitBundleFilesSync({folderPath:bundle,documentJson:doc,markdown:'# Original projection\n',manifest:{documentId:'native-test',customMetadata:{keep:'yes'}}});
fs.mkdirSync(path.join(bundle,'attachments'));fs.writeFileSync(path.join(bundle,'attachments/example.bin'),Buffer.from([0,1,255]));
const binary = process.env.KANGAROO_NATIVE_BINARY || path.resolve(__dirname,'../.build/debug/KangarooNative');
const result = spawnSync(binary,['--roundtrip',bundle],{encoding:'utf8'});
assert.equal(result.status,0,result.stderr);
const inspected=storage.inspectBundleFilesSync(bundle);assert.equal(inspected.ok,true);
const nativeDoc=JSON.parse(inspected.documentText);assert.deepEqual(nativeDoc.content.slice(0,-1),doc.content);assert.deepEqual(nativeDoc.extraRoot,doc.extraRoot);
assert.equal(inspected.manifest.documentId,'native-test');assert.deepEqual(inspected.manifest.customMetadata,{keep:'yes'});assert.equal(inspected.manifest.revision,first.manifest.revision+1);
assert.deepEqual(fs.readFileSync(path.join(bundle,'attachments/example.bin')),Buffer.from([0,1,255]));
storage.commitBundleFilesSync({folderPath:bundle,documentJson:nativeDoc,markdown:inspected.markdownText,manifest:inspected.manifest});
assert.equal(storage.inspectBundleFilesSync(bundle).ok,true);
console.log('PASS Electron → native edit/save → Electron: nodes, unknown fields, identity, revisions, hashes, attachment bytes.');
console.log('Fixture:',bundle);

if(process.argv.includes('--ui')) {
 const legacy=require('./legacy-database-fixture').createLegacyDatabaseFixture(temp);
 const legacyDatabaseBefore=fs.readFileSync(legacy.database);
 const importBundle=path.join(temp,'Native Import.kangaroo');
 const assetBundle=path.join(temp,'Native Assets.kangaroo');
 const directoryBundle=path.join(temp,'Native Directories.kangaroo');
 const renameBundle=path.join(temp,'Native Renamed Attachments.kangaroo');
 const formatBundle=path.join(temp,'Native Formatting.kangaroo');
 const blockBundle=path.join(temp,'Native Blocks.kangaroo');
 const saveAsBundle=path.join(temp,'Native Save As.kangaroo');
 const untitledBundle=path.join(temp,'Native First Save.kangaroo');
 const autoSaveBundle=path.join(temp,'Native Automatic Save.kangaroo'),autoSaveAssets=path.join(temp,'Native Automatic Assets.kangaroo');
 const mediaBundle=path.join(temp,'Native Media.kangaroo'),office=path.join(temp,'Native Office.docx'),docxRoot=path.join(temp,'docx');
 fs.mkdirSync(path.join(docxRoot,'word'),{recursive:true});fs.mkdirSync(path.join(docxRoot,'_rels'));
 fs.writeFileSync(path.join(docxRoot,'[Content_Types].xml'),'<?xml version="1.0" encoding="UTF-8"?><Types xmlns="http://schemas.openxmlformats.org/package/2006/content-types"><Default Extension="rels" ContentType="application/vnd.openxmlformats-package.relationships+xml"/><Default Extension="xml" ContentType="application/xml"/><Override PartName="/word/document.xml" ContentType="application/vnd.openxmlformats-officedocument.wordprocessingml.document.main+xml"/></Types>');
 fs.writeFileSync(path.join(docxRoot,'_rels/.rels'),'<?xml version="1.0" encoding="UTF-8"?><Relationships xmlns="http://schemas.openxmlformats.org/package/2006/relationships"><Relationship Id="rId1" Type="http://schemas.openxmlformats.org/officeDocument/2006/relationships/officeDocument" Target="word/document.xml"/></Relationships>');
 fs.writeFileSync(path.join(docxRoot,'word/document.xml'),'<?xml version="1.0" encoding="UTF-8"?><w:document xmlns:w="http://schemas.openxmlformats.org/wordprocessingml/2006/main"><w:body><w:p><w:r><w:rPr><w:b/><w:sz w:val="36"/></w:rPr><w:t>Native Office Preview</w:t></w:r></w:p><w:p><w:r><w:t>原生 macOS 文档预览：中文、段落与格式。</w:t></w:r></w:p><w:sectPr><w:pgSz w:w="12240" w:h="15840"/></w:sectPr></w:body></w:document>');
 assert.equal(spawnSync('/usr/bin/zip',['-qr',office,'.'],{cwd:docxRoot}).status,0);
 const structureFixture=path.join(temp,'table-structure.json'),tabFixture=path.join(temp,'table-tab.json');
 if(process.env.NODE_PATH){
  const structure=spawnSync(process.execPath,[path.join(__dirname,'table-structure-check.js')],{encoding:'utf8',timeout:180000,env:{...process.env,KANGAROO_NATIVE_TABLE_STRUCTURE_FIXTURE:structureFixture},maxBuffer:8*1024*1024});
  assert.equal(structure.status,0,structure.stderr+structure.stdout);process.stdout.write(structure.stdout);
  const tab=spawnSync(process.execPath,[path.join(__dirname,'table-tab-check.js')],{encoding:'utf8',timeout:180000,env:{...process.env,KANGAROO_NATIVE_TABLE_TAB_FIXTURE:tabFixture},maxBuffer:8*1024*1024});
  assert.equal(tab.status,0,tab.stderr+tab.stdout);process.stdout.write(tab.stdout);
  const focus=spawnSync(process.execPath,[path.join(__dirname,'table-tab-focus-check.js'),tabFixture],{encoding:'utf8',timeout:40000,env:process.env});
  assert.equal(focus.status,0,focus.stderr+focus.stdout);process.stdout.write(focus.stdout);
 } else {
  fs.copyFileSync(path.join(__dirname,'../Checks/Fixtures/TableStructure.json'),structureFixture);
  fs.copyFileSync(path.join(__dirname,'../Checks/Fixtures/TableTab.json'),tabFixture);
 }
 for (const feature of [
  '--pomodoro-only', '--ordered-list-only', '--detail-rail-only', '--detail-layout-only',
  '--navigation-rail-only', '--editor-page-only', '--welcome-recents-only', '--quick-open-only',
  '--writing-focus-only', '--find-only', '--markdown-export-only', '--help-and-recents-only',
  '--save-progress-only', '--input-access-only', '--save-conflict-only', '--search-cache-only'
 ]) {
  const check = spawnSync(binary, ['--ui-smoke', feature, bundle], {encoding:'utf8',timeout:30000});
  assert.equal(check.status,0,check.stdout+check.stderr);process.stdout.write(check.stdout);
 }
 const ui=spawnSync(binary,['--ui-smoke',bundle],{encoding:'utf8',timeout:600000,maxBuffer:8*1024*1024,env:{...process.env,KANGAROO_NATIVE_TABLE_STRUCTURE_FIXTURE:structureFixture,KANGAROO_NATIVE_TABLE_TAB_FIXTURE:tabFixture,KANGAROO_NATIVE_RENAME_FIXTURE:renameBundle,KANGAROO_NATIVE_DIRECTORY_FIXTURE:directoryBundle,KANGAROO_NATIVE_EXPORT_DIR:path.join(temp,'exports'),KANGAROO_NATIVE_AUTOSAVE_FIXTURE:autoSaveBundle,KANGAROO_NATIVE_AUTOSAVE_ASSETS_FIXTURE:autoSaveAssets,KANGAROO_NATIVE_UNTITLED_FIXTURE:untitledBundle,KANGAROO_NATIVE_LEGACY_WORKSPACE:legacy.root,KANGAROO_NATIVE_LEGACY_CACHE:legacy.cache,KANGAROO_NATIVE_IMPORT_FIXTURE:importBundle,KANGAROO_NATIVE_TABLE_LAYOUT_FIXTURE:path.join(temp,'table-layout.json'),KANGAROO_NATIVE_POINTER_FIXTURE:path.join(temp,'pointer.json'),KANGAROO_NATIVE_DOCUMENT_NAVIGATION_FIXTURE:path.join(temp,'document-navigation.json'),KANGAROO_NATIVE_NAVIGATION_FIXTURE:path.join(temp,'navigation.json'),KANGAROO_NATIVE_SAVEAS_FIXTURE:saveAsBundle,KANGAROO_NATIVE_BLOCK_FIXTURE:blockBundle,KANGAROO_NATIVE_FORMAT_FIXTURE:formatBundle,KANGAROO_NATIVE_ASSET_FIXTURE:assetBundle,KANGAROO_NATIVE_MEDIA_FIXTURE:mediaBundle,KANGAROO_NATIVE_OFFICE_FIXTURE:office}});
 fs.writeFileSync(path.join(temp,'ui.log'),ui.stderr+'\n'+ui.stdout);
 assert.equal(ui.status,0,`UI log: ${path.join(temp,'ui.log')} ${ui.error?.message||ui.signal||''}\n${ui.stderr.slice(-2500)}\n${ui.stdout}`);console.log(ui.stdout.trim());
 require('./navigation-check').checkCases(path.join(temp,'navigation.json'));
 if(process.env.NODE_PATH){
  const navigation=spawnSync(process.execPath,[path.join(__dirname,'document-navigation-check.js'),path.join(temp,'document-navigation.json')],{encoding:'utf8',timeout:70000,env:process.env});
  assert.equal(navigation.status,0,navigation.stderr+navigation.stdout);process.stdout.write(navigation.stdout);
  const pointer=spawnSync(process.execPath,[path.join(__dirname,'pointer-selection-check.js'),path.join(temp,'pointer.json')],{encoding:'utf8',timeout:130000,env:process.env});
  assert.equal(pointer.status,0,pointer.stderr+pointer.stdout);process.stdout.write(pointer.stdout);
  const tableText=spawnSync(process.execPath,[path.join(__dirname,'table-text-selection-check.js')],{encoding:'utf8',timeout:90000,env:process.env});
  assert.equal(tableText.status,0,tableText.stderr+tableText.stdout);process.stdout.write(tableText.stdout);
  for(const [script,args] of [['table-layout-check.js',[]],['table-toolbar-check.js',[]],['table-appearance-check.js',[path.join(temp,'table-layout.json')]]]){
   const layout=spawnSync(process.execPath,[path.join(__dirname,script),...args],{encoding:'utf8',timeout:90000,env:process.env});
   assert.equal(layout.status,0,layout.stderr+layout.stdout);process.stdout.write(layout.stdout);
  }
 }
 const firstSave=storage.inspectBundleFilesSync(untitledBundle);assert.equal(firstSave.ok,true);
 const firstSaveDoc=JSON.parse(firstSave.documentText);
 assert.deepEqual(firstSaveDoc.futureDraft,{keep:true});
 assert.equal(firstSaveDoc.content[0].type,'heading');assert.equal(firstSaveDoc.content[0].content[0].text,'Native First Save');
 assert.equal(firstSaveDoc.content[1].content[0].text,'中文 😀 草稿');
 assert.equal(firstSaveDoc.content[2].attrs.id,'untitled-asset');
 assert.deepEqual(fs.readFileSync(path.join(untitledBundle,decodeURIComponent(firstSaveDoc.content[2].attrs.href))),Buffer.from([0,1,255,10]));
 storage.commitBundleFilesSync({folderPath:untitledBundle,documentJson:firstSaveDoc,markdown:firstSave.markdownText,manifest:firstSave.manifest});
 assert.equal(storage.inspectBundleFilesSync(untitledBundle).ok,true);
 console.log('PASS native untitled first save → existing bundle reader/writer: title, rich JSON, unknown metadata, staged attachment bytes and hashes.');
 const automatic=storage.inspectBundleFilesSync(autoSaveBundle);assert.equal(automatic.ok,true);
 const autoDoc=JSON.parse(automatic.documentText);assert.deepEqual(autoDoc.futureAutosave,{keep:true});
 const autoText=autoDoc.content[0].content.map(n=>n.text||'').join('');
 assert.ok(autoText.includes('另存前'));assert.ok(autoText.includes('候选'));assert.ok(!autoText.includes('取消候选'));assert.ok(!autoText.includes('副本独有'));
 assert.ok(automatic.manifest.revision>3);assert.ok(!fs.existsSync(path.join(autoSaveBundle,'.native-recovery'))||fs.readdirSync(path.join(autoSaveBundle,'.native-recovery')).length===0);
 storage.commitBundleFilesSync({folderPath:autoSaveBundle,documentJson:autoDoc,markdown:automatic.markdownText,manifest:automatic.manifest});assert.equal(storage.inspectBundleFilesSync(autoSaveBundle).ok,true);
 const automaticAssets=storage.inspectBundleFilesSync(autoSaveAssets);assert.equal(automaticAssets.ok,true);
 const autoAssetsDoc=JSON.parse(automaticAssets.documentText);assert.deepEqual(autoAssetsDoc.futureAutosave,{keep:true});
 const savedAsset=autoAssetsDoc.content.find(n=>n.type==='kangarooAttachment');assert.ok(savedAsset);
 assert.deepEqual(fs.readFileSync(path.join(autoSaveAssets,decodeURIComponent(savedAsset.attrs.href))),Buffer.from([0,255,10,20]));
 storage.commitBundleFilesSync({folderPath:autoSaveAssets,documentJson:autoAssetsDoc,markdown:automaticAssets.markdownText,manifest:automaticAssets.manifest});assert.equal(storage.inspectBundleFilesSync(autoSaveAssets).ok,true);
 console.log('PASS native background automatic save → existing bundle reader/writer: newest committed input, IME, source isolation, unknown fields, attachments, revisions and hashes.');
 require('./automatic-save-exit-check').checkExit(binary,temp);
 const draftCheck = spawnSync(process.execPath, [path.join(__dirname, 'draft-recovery-check.js')], {
  encoding: 'utf8', env: {...process.env, KANGAROO_NATIVE_BINARY: binary}
 });
 assert.equal(draftCheck.status, 0, draftCheck.error?.message || draftCheck.stdout + draftCheck.stderr);
 console.log(draftCheck.stdout.trim());
 const restored=storage.inspectBundleFilesSync(legacy.bundle);assert.equal(restored.ok,true);
 const restoredDoc=JSON.parse(restored.documentText);assert.deepEqual(restoredDoc.content[2],legacy.document.content[2]);assert.deepEqual(restoredDoc.futureRoot,legacy.document.futureRoot);
 assert.ok(restoredDoc.content[1].content.some(n=>n.text?.includes('原生编辑已保存')));assert.equal(restored.manifest.documentId,'legacy-ui-document-id');
 assert.deepEqual(fs.readFileSync(legacy.database),legacyDatabaseBefore);assert.deepEqual(fs.readFileSync(path.join(legacy.bundle,'attachments/report.bin')),Buffer.from([0,1,255,10]));
 storage.commitBundleFilesSync({folderPath:legacy.bundle,documentJson:restoredDoc,markdown:restored.markdownText,manifest:restored.manifest});assert.equal(storage.inspectBundleFilesSync(legacy.bundle).ok,true);
 console.log('PASS native legacy SQLite recovery → existing bundle reader/writer: document/task identities, calendar, rich metadata, attachments, revisions and hashes.');
 assert.equal(storage.inspectBundleFilesSync(bundle).ok,true);
 const imported=storage.inspectBundleFilesSync(importBundle);assert.equal(imported.ok,true);
 const importDoc=JSON.parse(imported.documentText);assert.ok(importDoc.content.some(n=>n.type==='taskList'));assert.ok(imported.markdownText.includes('[附件](attachments/report.txt \"说明\")'));
 assert.equal(fs.readFileSync(path.join(importBundle,'attachments/report.txt'),'utf8'),'Native attachment');assert.ok(fs.statSync(path.join(importBundle,'attachments/images/example.png')).size>0);
 storage.commitBundleFilesSync({folderPath:importBundle,documentJson:importDoc,markdown:imported.markdownText,manifest:imported.manifest});assert.equal(storage.inspectBundleFilesSync(importBundle).ok,true);
 console.log('PASS native Markdown/TextBundle import → existing bundle reader/writer: tasks, editable links, resources, manifest and hashes.');
 const assets=storage.inspectBundleFilesSync(assetBundle);assert.equal(assets.ok,true);
 const assetDoc=JSON.parse(assets.documentText),media=assetDoc.content.filter(n=>['image','kangarooAttachment'].includes(n.type));
 assert.equal(media.length,6);assert.equal(new Set(media.map(n=>n.attrs.src||n.attrs.href)).size,5);
 assert.equal(new Set(media.map(n=>n.attrs.id)).size,6);
 let pngCount=0,jpegCount=0;
 for(const node of media) {
   const ref=node.attrs.src||node.attrs.href,bytes=fs.readFileSync(path.join(assetBundle,decodeURIComponent(ref)));
   if(node.type==='image'){
     assert.match(decodeURIComponent(ref),/^attachments\/images\/image-\d{8}-\d{6}Z-[a-f0-9]{12}\.png$/);
     if(bytes[0]===137){assert.deepEqual(bytes.subarray(0,8),Buffer.from([137,80,78,71,13,10,26,10]));pngCount++;}
     else {assert.deepEqual(bytes.subarray(0,3),Buffer.from([255,216,255]));jpegCount++;}
   }
   else assert.deepEqual(bytes,Buffer.from([0,255,13,10,1]));
   assert.ok(assets.markdownText.includes(ref));
 }
 assert.equal(pngCount,1);assert.equal(jpegCount,2);
 storage.commitBundleFilesSync({folderPath:assetBundle,documentJson:assetDoc,markdown:assets.markdownText,manifest:assets.manifest});
 assert.equal(storage.inspectBundleFilesSync(assetBundle).ok,true);
 console.log('PASS native imported/copied files → existing bundle reader/writer: paths, independent names, binary bytes, PNG and Markdown references.');
 const directoryState=storage.inspectBundleFilesSync(directoryBundle);assert.equal(directoryState.ok,true);
 const directoryDoc=JSON.parse(directoryState.documentText);assert.deepEqual(directoryDoc.futureDirectory,{keep:true});
 const directoryNode=directoryDoc.content.find(n=>n.type==='kangarooAttachment');assert.ok(directoryNode);assert.equal(directoryNode.attrs.label,'资料 report.pdf');
 const directoryPath=decodeURIComponent(directoryNode.attrs.href),folder=path.join(directoryBundle,directoryPath);
 const verifyDirectory=()=>{
   assert.equal(fs.readFileSync(path.join(folder,'data.bin'),'utf8'),'external edit');
   assert.equal(fs.readFileSync(path.join(folder,'子目录/文字.txt'),'utf8'),'中文 😀');
   assert.equal(fs.readFileSync(path.join(folder,'.hidden'),'utf8'),'hidden');
   assert.deepEqual(fs.readdirSync(path.join(folder,'空目录')),[]);
   assert.deepEqual(fs.readdirSync(path.join(folder,'子目录/空白')),[]);
 };
 verifyDirectory();assert.ok(directoryState.markdownText.includes(directoryNode.attrs.href));
 storage.commitBundleFilesSync({folderPath:directoryBundle,documentJson:directoryDoc,markdown:directoryState.markdownText,manifest:directoryState.manifest});
 assert.equal(storage.inspectBundleFilesSync(directoryBundle).ok,true);verifyDirectory();
 console.log('PASS native directory attachments → existing bundle reader/writer: nested and empty directories, hidden files, Chinese names, external edits, node identity, metadata and hashes.');
 const renameState=storage.inspectBundleFilesSync(renameBundle);assert.equal(renameState.ok,true);
 const renameDoc=JSON.parse(renameState.documentText),renamedAssets=renameDoc.content.filter(n=>n.type==='kangarooAttachment');
 assert.deepEqual(renamedAssets.map(n=>n.attrs.label),['再次.bin','完成目录']);
 assert.equal(new Set(renamedAssets.map(n=>n.attrs.id)).size,2);
 const verifyRename=()=>{
   assert.deepEqual(fs.readFileSync(path.join(renameBundle,'attachments/再次.bin')),Buffer.from([0,255,10]));
   assert.deepEqual(fs.readFileSync(path.join(renameBundle,'attachments/完成目录/nested.bin')),Buffer.from([0,255,10]));
   assert.deepEqual(fs.readdirSync(path.join(renameBundle,'attachments/完成目录/空目录')),[]);
   assert.deepEqual(fs.readFileSync(path.join(renameBundle,'attachments/collision.bin')),Buffer.from([9]));
   assert.ok(!fs.existsSync(path.join(renameBundle,'attachments/中文目录')));
 };
 verifyRename();storage.commitBundleFilesSync({folderPath:renameBundle,documentJson:renameDoc,markdown:renameState.markdownText,manifest:renameState.manifest});
 assert.equal(storage.inspectBundleFilesSync(renameBundle).ok,true);verifyRename();
 console.log('PASS native attachment rename → existing reader/writer: renamed files/folders, empty directories, node identities, references, collisions and valid hashes.');
 const mediaState=storage.inspectBundleFilesSync(mediaBundle);assert.equal(mediaState.ok,true);
 const mediaDocument=JSON.parse(mediaState.documentText);assert.deepEqual(mediaDocument.content.filter(n=>n.type!=='paragraph').map(n=>n.type),['kangarooPdf','image','kangarooVideo']);
 for(const n of mediaDocument.content.filter(n=>n.type!=='paragraph'))assert.ok(fs.statSync(path.join(mediaBundle,decodeURIComponent(n.attrs.href||n.attrs.src))).size>0);
 console.log('PASS native media document → existing bundle reader: PDF/image/video nodes and referenced files.');
 const formatted=storage.inspectBundleFilesSync(formatBundle);assert.equal(formatted.ok,true);
 const formatDoc=JSON.parse(formatted.documentText);
 assert.equal(formatDoc.content[0].type,'heading');assert.equal(formatDoc.content[0].attrs.level,2);
 const firstRun=formatDoc.content[2].content[0];assert.equal(firstRun.future,true);
 assert.equal(firstRun.marks.find(m=>m.type==='link').attrs.href,'https://example.org/native');
 assert.equal(firstRun.marks.find(m=>m.type==='textHighlight').attrs.color,'#e9bb32');
 assert.equal(firstRun.marks.find(m=>m.type==='textColor').attrs.future,7);
 const cellRun=formatDoc.content[1].content[1].content[0].content[0].content[0];
 assert.equal(cellRun.marks.find(m=>m.type==='textColor').attrs.color,'#7954b3');
 assert.ok(formatted.markdownText.includes('https://example.org/native'));
 storage.commitBundleFilesSync({folderPath:formatBundle,documentJson:formatDoc,markdown:formatted.markdownText,manifest:formatted.manifest});
 assert.equal(storage.inspectBundleFilesSync(formatBundle).ok,true);
 console.log('PASS native formatting → existing bundle reader/writer: headings, table colors, hyperlinks, highlights and unknown mark metadata.');

 const blocks=storage.inspectBundleFilesSync(blockBundle);assert.equal(blocks.ok,true);
 const blockDoc=JSON.parse(blocks.documentText);
 assert.deepEqual(blockDoc.content.map(n=>n.type),['heading','taskList','blockquote','codeBlock']);
 const tasks=blockDoc.content[1].content;assert.equal(tasks.length,2);
 assert.ok(tasks.every(n=>typeof n.attrs.id==='string'&&n.attrs.id.length>0&&!n.attrs.checked));
 assert.equal(new Set(tasks.map(n=>n.attrs.id)).size,2);
 assert.ok(blockDoc.content[3].content.every(n=>n.type==='text'));
 assert.ok(blockDoc.content[3].content.map(n=>n.text).join('').includes('\nprint("完成")'));
 assert.ok(blocks.markdownText.includes('```')&&blocks.markdownText.includes('> 原生引用'));
 storage.commitBundleFilesSync({folderPath:blockBundle,documentJson:blockDoc,markdown:blocks.markdownText,manifest:blocks.manifest});
 assert.equal(storage.inspectBundleFilesSync(blockBundle).ok,true);
 console.log('PASS native block commands → existing bundle reader/writer: task identities, headings, quotes, literal code newlines and Markdown projection.');

 const savedCopy=storage.inspectBundleFilesSync(saveAsBundle);assert.equal(savedCopy.ok,true);
 const savedCopyDoc=JSON.parse(savedCopy.documentText);
 assert.equal(savedCopyDoc.content[0].type,'heading');
 assert.equal(savedCopyDoc.content[0].content[0].text,'Native Save As');
 assert.equal(savedCopyDoc.content[1].content[0].text,'中文 😀 未保存');
 assert.equal(savedCopyDoc.futureRoot,true);
 assert.equal(savedCopyDoc.content[2].attrs.id,'stable-asset');
 assert.deepEqual(fs.readFileSync(path.join(saveAsBundle,savedCopyDoc.content[2].attrs.href)),Buffer.from([0,255,13,10]));
 assert.equal(savedCopy.manifest.title,'Native Save As');assert.equal(savedCopy.manifest.revision,1);
 storage.commitBundleFilesSync({folderPath:saveAsBundle,documentJson:savedCopyDoc,markdown:savedCopy.markdownText,manifest:savedCopy.manifest});
 assert.equal(storage.inspectBundleFilesSync(saveAsBundle).ok,true);
 console.log('PASS native Save As → existing bundle reader/writer: filename/title, new identity, rich JSON metadata, unsaved attachment bytes and valid revisions/hashes.');

}
