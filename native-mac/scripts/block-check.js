require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only comparison with the application's installed Tiptap commands.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const {Editor,Node}=require('@tiptap/core'),{StarterKit}=require('@tiptap/starter-kit');
const {TaskList,TaskItem}=require('@tiptap/extension-list');
const tableSpecs=require('@tiptap/pm/tables').tableNodes({tableGroup:'block',cellContent:'block+'});
const tableNames={table:'table',table_row:'tableRow',table_cell:'tableCell',table_header:'tableHeader'};
const tableExtensions=Object.entries(tableSpecs).map(([name,spec])=>Node.create({name:tableNames[name],group:spec.group,content:spec.content.replace(/table_row|table_cell|table_header/g,n=>tableNames[n]),isolating:spec.isolating,addAttributes(){return spec.attrs||{}}}));
const {Fragment}=require('@tiptap/pm/model'),{TextSelection}=require('@tiptap/pm/state');
const t=(text,marks)=>({type:'text',text,...(marks?{marks:marks.map(type=>({type}))}:{})});
const p=text=>({type:'paragraph',...(text?{content:[t(text)]}:{})});
const h=text=>({...p(text),type:'heading',attrs:{level:2}});
const code=text=>({...p(text),type:'codeBlock',attrs:{language:null}});
const li=(...content)=>({type:'listItem',content}),ti=(...content)=>({type:'taskItem',attrs:{checked:true},content});
const ul=(...content)=>({type:'bulletList',content}),ol=(...content)=>({type:'orderedList',attrs:{start:4},content}),tl=(...content)=>({type:'taskList',content});
const quote=(...content)=>({type:'blockquote',content});
const documents=[
 [p('one'),p('two'),p('last')], [p('')], [h('title'),p('body')], [p('first'),h('title')],
 [quote(p('one'),p('two'),p('last')),p('after')], [quote(quote(p('deep')),p('tail'))],
 [ul(li(p('one')),li(p('two')),li(p('last')))],
 [ol(li(p('one')),li(p('two')),li(p('last')))],
 [tl(ti(p('one')),ti(p('two')),ti(p('last')))],
 [ul(li(p('one'),p('more')),li(p('next')))],
 [ul(li(p('one'),ul(li(p('nested')),li(p('later')))),li(p('tail')))],
 [ul(li(p('one'),ul(li(p('nested')),li(p('later'))),p('after')),li(p('tail')))],
 [ul(li(p('one'),ol(li(p('nested')),li(p('later')))),li(p('tail')))],
 [ul(li(p('one'),tl(ti(p('nested')),ti(p('later')))),li(p('tail')))],
 [ul(li(p('one'),quote(p('quoted'),p('later')))),p('after')],
 [ul(li(p('before'))),p('insert'),ul(li(p('after')))],
 [ol(li(p('before'))),p('insert'),ol(li(p('after')))],
 [code('first\nsecond\n'),p('next')], [code('first'),code('last')],
 [{type:'paragraph',content:[t('bold',['bold']),{type:'hardBreak'},t('normal')]}],
 [{type:'table',content:[{type:'tableRow',content:[{type:'tableCell',content:[p('a'),p('b')]},{type:'tableCell',content:[p('c')]}]}]},p('end')],
 [p('before'),{type:'image',attrs:{src:'attachments/image.png'}},p('after')],
 [{type:'paragraph',content:[t('math'),{type:'kangarooInlineMath',attrs:{latex:'x^2'}},t('tail')]}],
];
const Image=Node.create({name:'image',group:'block',atom:true,addAttributes(){return {src:{default:''}}}});
const Math=Node.create({name:'kangarooInlineMath',group:'inline',inline:true,atom:true,addAttributes(){return {latex:{default:''}}}});
const extensions=[StarterKit,TaskList,TaskItem.configure({nested:true}),...tableExtensions,Image,Math];
const source=fs.readFileSync(path.resolve(__dirname,'../../wysiwyg-editor.js'),'utf8');
const codeText=source.slice(source.indexOf('function toggleUnifiedCodeBlock(editor) {'),source.indexOf('\nfunction getSelectedInlineMathNode'));
const toggleCode=new Function('Fragment','TextSelection',codeText+'; return toggleUnifiedCodeBlock;')(Fragment,TextSelection);
const cases=[],wants=[];let schema;
for(const [docIndex,content] of documents.entries()) {
 const seed=new Editor({element:null,extensions,content:{type:'doc',content}});schema=seed.schema;
 const doc=seed.state.doc,blocks=[];doc.descendants((n,pos)=>{if(n.isTextblock)blocks.push({from:pos+1,to:pos+1+n.content.size});});
 const selections=blocks.flatMap(b=>[{from:b.from,to:b.from},{from:b.to,to:b.to},{from:b.from,to:b.to}]);
 for(let i=0;i<blocks.length;i++) for(let j=i+1;j<blocks.length;j++)selections.push({from:blocks[i].from,to:blocks[j].to});
 selections.push({all:true});seed.destroy();
 for(const selection of selections)for(const type of ['bulletList','orderedList','taskList','blockquote','codeBlock']) {
  const e=new Editor({element:null,extensions,content:doc.toJSON()});
  if(selection.all)e.commands.selectAll();else e.commands.setTextSelection(selection);
  const base={document:e.getJSON(),from:e.state.selection.from,to:e.state.selection.to,type,docIndex};
  let ok;
  if(type==='codeBlock')ok=toggleCode({state:e.state,view:{dispatch:tr=>e.view.dispatch(tr)},commands:{focus:()=>{}}});
  else ok=e.commands[{bulletList:'toggleBulletList',orderedList:'toggleOrderedList',taskList:'toggleTaskList',blockquote:'toggleBlockquote'}[type]]();
  cases.push(base);wants.push({document:e.getJSON(),from:e.state.selection.from,to:e.state.selection.to,ok});e.destroy();
 }
}
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-block-oracle-'));
fs.writeFileSync('/private/tmp/kangaroo-last-block-oracle',root);
const input=path.join(root,'input.json'),output=path.join(root,'native.json');fs.writeFileSync(input,JSON.stringify(cases));fs.writeFileSync(path.join(root,'expected.json'),JSON.stringify(wants));
const run=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--block-cases',input,output],{encoding:'utf8',timeout:60000});assert.equal(run.status,0,run.stdout+run.stderr);
const actual=JSON.parse(fs.readFileSync(output));const failures=[];
for(let i=0;i<cases.length;i++) {
 try {
  assert.ok(!actual[i].error,actual[i].error);
  assert.deepEqual(schema.nodeFromJSON(actual[i].document).toJSON(),wants[i].document);
  assert.equal(actual[i].from,wants[i].from);assert.equal(actual[i].to,wants[i].to);
 } catch(e) {failures.push({index:i,case:cases[i],actual:actual[i],expected:wants[i]});}
}
fs.writeFileSync(path.join(root,'failures.json'),JSON.stringify(failures,null,2));
if(failures.length){console.log(`${failures.length}/${cases.length} mismatches: ${root}/failures.json`);console.log(failures.slice(0,20).map(f=>`${f.index}: doc ${f.case.docIndex} ${f.case.type} ${f.case.from}..${f.case.to} ${f.actual.error||''}`).join('\n'));process.exit(1);}
console.log(`PASS ${cases.length} native block formatting cases match existing Tiptap list/quote commands and Kangaroo's actual unified code command, including caret positions and cross-block selection ranges.`);
