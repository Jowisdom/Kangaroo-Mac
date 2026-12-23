require('./original-editor-runtime').install(process.env.NODE_PATH);
// Oracle for the Swift position/slice/replacement implementation. No JS ships in the app.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const {Schema, Slice, Fragment} = require('@tiptap/pm/model');
const {Transform} = require('@tiptap/pm/transform');
const {tableNodes, TableMap} = require('@tiptap/pm/tables');
const rangeMode=process.argv.includes('--range');
const fitMode=process.argv.includes('--fit')||rangeMode;
const tables = tableNodes({tableGroup: 'block', cellContent: 'block+'});
const schemaSpec = {nodes: {
  doc: {content:'block+'}, paragraph: {group:'block', content:'inline*'}, text: {group:'inline'},
  heading: {defining:rangeMode,group:'block',content:'inline*',attrs:{level:{default:1}}},
  codeBlock: {defining:rangeMode,group:'block',content:'text*',marks:''},
  blockquote: {defining:rangeMode,group:'block',content:'block+'}, hardBreak: {group:'inline',inline:true},
  bulletList: {group:'block',content:'listItem+'},listItem: {defining:rangeMode,content:'paragraph block*'},
  orderedList: {group:'block',content:'listItem+',attrs:{start:{default:1}}},
  taskList: {group:'block',content:'taskItem+'},taskItem:{defining:rangeMode,content:'paragraph block*',attrs:{checked:{default:false}}},
  image: {group:'block',atom:true,attrs:{src:{default:''}}},
  kangarooInlineMath: {group:'inline',inline:true,atom:true,attrs:{latex:{default:''}}},
  table: {...tables.table,content:'tableRow+'},tableRow:{...tables.table_row,content:'(tableCell | tableHeader)*'},
  tableCell:tables.table_cell,tableHeader:tables.table_header,
},marks:{bold:{},italic:{}}};
const schema=new Schema(process.argv.includes('--actual')?require('./editor-schema')():schemaSpec);
const t = (text, marks) => ({type:'text',text,...(marks ? {marks:marks.map(type=>({type}))} : {})});
const p = (...content) => ({type:'paragraph',content});
const documents = [
  {type:'doc',content:[p(t('中😀文'),t('bold',['bold'])),p(t('middle')),p(t('after',['italic']))]},
  {type:'doc',content:[{type:'bulletList',content:[{type:'listItem',content:[p(t('one')),p(t('more'))]},{type:'listItem',content:[p(t('two'))]}]},p(t('end'))]},
  {type:'doc',content:[{type:'blockquote',content:[p(t('first')),{type:'heading',attrs:{level:2},content:[t('next')]}]},p(t('end'))]},
  {type:'doc',content:[{type:'table',content:[{type:'tableRow',content:[{type:'tableCell',content:[p(t('a'))]},{type:'tableCell',content:[p(t('b'))]}]},{type:'tableRow',content:[{type:'tableCell',content:[p(t('c'))]},{type:'tableCell',content:[p(t('d'))]}]}]}]},
];
documents.push({type:'doc',content:[p(t('start')), {type:'codeBlock',content:[t('a\nb')]}, p(t('tail'))]});
documents.push({type:'doc',content:[{type:'taskList',content:[{type:'taskItem',attrs:{checked:true},content:[p(t('done'))]},{type:'taskItem',content:[p(t('todo'))]}]},p(t('end'))]});
documents.push({type:'doc',content:[{type:'orderedList',attrs:{start:4},content:[{type:'listItem',content:[p(t('first'))]}]},{type:'image',attrs:{src:'attachments/a.png'}},p(t('math'),{type:'kangarooInlineMath',attrs:{latex:'x^2'}})]});
if(rangeMode) {
  documents.push({type:'doc',content:[p()]});
  documents.push({type:'doc',content:[{type:'heading',attrs:{level:2},content:[t('Title')]},p(t('tail'))]});
  documents.push({type:'doc',content:[{type:'blockquote',content:[{type:'bulletList',content:[{type:'listItem',content:[p(t('nested'))]}]}]},p(t('end'))]});
}
const cases=[], expected=[];
function transformed(doc,from,to,insert) {
  const tr=new Transform(doc)[rangeMode?'replaceRange':'replace'](from,to,insert);
  validate(tr.doc);let caret=from;
  if(tr.steps.length){let set=false;tr.mapping.maps.at(-1).forEach((a,b,c,d)=>{if(!set){caret=d;set=true;}});}
  return {document:tr.doc.toJSON(),...(rangeMode?{caret}:{})};
}
function validate(doc) {doc.check();doc.descendants(node=>{if(node.type.name==='table' && TableMap.get(node).problems)throw Error('invalid table');});}
for(const source of documents) {
  const doc=schema.nodeFromJSON(source);const invalid=new Set();
  doc.descendants((node,pos)=>{if(node.isText)for(let i=1;i<node.text.length;i++){if(/[\uDC00-\uDFFF]/.test(node.text[i]) && /[\uD800-\uDBFF]/.test(node.text[i-1]))invalid.add(pos+i);}});
  const positions=Array.from({length:doc.content.size+1},(_,i)=>i).filter(i=>!invalid.has(i));
  for(let a=0;a<positions.length;a+=2)for(let b=a;b<positions.length;b+=3) {
    const from=positions[a],to=positions[b];
    const base={document:doc.toJSON(),from,to};
    const slice=doc.slice(from,to);
    cases.push({...base,operation:'slice'});expected.push({slice});
    const inserts=[Slice.empty,new Slice(Fragment.from(schema.text('X')),0,0),slice];
    if(doc.resolve(from).depth && doc.resolve(to).depth) inserts.push(new Slice(Fragment.fromArray([schema.node('paragraph',null,[schema.text('A')]),schema.node('paragraph',null,[schema.text('B')])]),1,1));
    for(const insert of inserts) {
      if(fitMode) {
        cases.push({...base,operation:rangeMode?'range':'fit',slice:insert.toJSON()});
        try {expected.push(transformed(doc,from,to,insert));}
        catch {expected.push({error:true});}
        continue;
      }
      cases.push({...base,operation:'replace',slice:insert.toJSON()});
      try {const result=doc.replace(from,to,insert);validate(result);expected.push({document:result.toJSON()});}
      catch {expected.push({error:true});}
    }
  }
}
if(fitMode) {
  // Paste slices from unrelated documents into containers with different depths.
  const sources=documents.map(d=>schema.nodeFromJSON(d));
  for(const target of sources) for(const source of sources) {
    for(let a=0;a<=source.content.size;a+=3) for(let b=a;b<=source.content.size;b+=5) {
      const insert=source.slice(a,b);
      // Keep the oracle focused on valid UTF-16 selection boundaries.
      if(JSON.stringify(insert.toJSON()).match(/\\u[dD][89aAbBcCdDeEfF][0-9a-fA-F]{2}/))continue;
      for(let pos=0;pos<=target.content.size;pos+=4) {
        const $pos=target.resolve(pos);
        if($pos.textOffset && /[\uDC00-\uDFFF]/.test($pos.parent.textBetween($pos.parentOffset,$pos.parentOffset+1)))continue;
        for(const to of (rangeMode?[...new Set([pos,Math.min(target.content.size,pos+6),target.content.size])]:[pos])) {
          const end=target.resolve(to);
          if(end.textOffset && /[\uDC00-\uDFFF]/.test(end.parent.textBetween(end.parentOffset,end.parentOffset+1)))continue;
          cases.push({document:target.toJSON(),from:pos,to,operation:rangeMode?'range':'fit',slice:insert.toJSON()});
          try {expected.push(transformed(target,pos,to,insert));}
          catch {expected.push({error:true});}
        }
      }
    }
  }
}
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-document-oracle-'));
const input=path.join(root,'input.json'), output=path.join(root,'output.json');fs.writeFileSync(input,JSON.stringify(cases));
const run=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--document-cases',input,output],{encoding:'utf8',timeout:60000});
assert.equal(run.status,0,run.stderr+run.stdout);
const results=JSON.parse(fs.readFileSync(output,'utf8'));
assert.equal(results.length,cases.length,'Every requested operation must return a result');
for(let i=0;i<results.length;i++) {
  const actual=results[i],want=expected[i],label=`case ${i}: ${JSON.stringify(cases[i])}`;
  if(want.error) {assert.ok(actual.error,label);continue;}
  assert.ok(!actual.error,label+'\n'+actual.error);
  if(want.slice) {
    assert.equal(actual.openStart,want.slice.openStart,label);assert.equal(actual.openEnd,want.slice.openEnd,label);
    assert.deepEqual(Fragment.fromJSON(schema,actual.content).toJSON(),want.slice.content.toJSON(),label);
  } else {
    assert.deepEqual(schema.nodeFromJSON(actual.document).toJSON(),want.document,label);
    if(want.caret!==undefined)assert.equal(actual.caret,want.caret,label+" caret");
  }
}
console.log(`PASS ${cases.length} Swift document ${rangeMode?'range expansion':fitMode?'fitting':'slices/replacements'} cases match the existing ProseMirror model, including lists, quotes, formatting, Unicode and table integrity.`);
