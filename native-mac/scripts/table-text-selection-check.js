require('./original-editor-runtime').install(process.env.NODE_PATH);
// Exhaustive valid text endpoints against the actual editor schema and its
// original table plugin. Development verification only; no JS ships in the app.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const {Schema}=require('@tiptap/pm/model');
const {EditorState,TextSelection}=require('@tiptap/pm/state');
const {tableEditing}=require('@tiptap/pm/tables');
const schema=new Schema(require('./editor-schema')());
const text=value=>({type:'text',text:value});
const p=value=>({type:'paragraph',content:value?[text(value)]:[]});
const cell=(content,attrs={})=>({type:'tableCell',attrs,content});
const row=content=>({type:'tableRow',content});
const table=content=>({type:'table',content});
const regular=table([row([cell([p('a')]),cell([p('a')])]),row([cell([p('a')]),cell([p('a')])])]);
const empty=table([row([cell([p()]),cell([p()])]),row([cell([p()]),cell([p()])])]);
const merged=table([row([cell([p('a'),p('b')],{rowspan:2}),cell([p('c')])]),row([cell([p('d')])])]);
const nested=table([row([cell([p('a'),empty,p('b')]),cell([p('c')])])]);
const documents=[
 [p('before'),regular,p('after')], [empty], [regular,empty,p('tail')],
 [p(),merged,p()], [p('x'),nested,p('y')],
 [{type:'blockquote',content:[p('a'),regular,p('b')]},p('c')],
 [{type:'bulletList',content:[{type:'listItem',content:[p('a'),empty,p('b')]}]},p('c')],
 [p('😀'),{type:'codeBlock',content:[text('a\nb')]},empty,p('é')],
];
const cases=[],expected=[];
for(const content of documents){
 const doc=schema.nodeFromJSON({type:'doc',content});doc.check();
 const invalid=new Set(),positions=[];
 doc.descendants((node,pos)=>{if(node.isText)for(let i=1;i<node.text.length;i++){
  if(/[\uDC00-\uDFFF]/.test(node.text[i])&&/[\uD800-\uDBFF]/.test(node.text[i-1]))invalid.add(pos+i);
 }});
 doc.descendants((node,pos)=>{if(node.isTextblock)for(let offset=0;offset<=node.content.size;offset++){
  const value=pos+1+offset;if(!invalid.has(value))positions.push(value);
 }});
 const state=EditorState.create({schema,doc,plugins:[tableEditing()]});
 for(const anchor of positions)for(const head of positions){
  const result=state.apply(state.tr.setSelection(TextSelection.create(doc,anchor,head))).selection.toJSON();
  cases.push({operation:'normalizeSelection',document:doc.toJSON(),from:anchor,to:head});expected.push(result);
 }
}
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-text-selection-'));
const input=path.join(root,'input.json'),output=path.join(root,'output.json');
fs.writeFileSync(input,JSON.stringify(cases));
const binary=process.env.KANGAROO_CORE_BINARY||path.resolve(__dirname,'../.build/debug/KangarooCoreChecks');
const run=spawnSync(binary,['--document-cases',input,output],{encoding:'utf8',timeout:60000});
assert.equal(run.status,0,run.stdout+run.stderr);
const results=JSON.parse(fs.readFileSync(output,'utf8'));assert.equal(results.length,cases.length);
for(let i=0;i<cases.length;i++)assert.deepEqual(results[i],expected[i],JSON.stringify({case:i,input:cases[i]}));
console.log(`PASS ${cases.length} table text-selection ranges match the original table plugin: both directions, identical/empty cells, row boundaries, spans, nested tables, lists, quotes and Unicode.`);
