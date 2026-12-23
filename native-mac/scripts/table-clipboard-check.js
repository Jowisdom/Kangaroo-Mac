require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only comparison against the existing editor's table implementation.
const assert = require('node:assert/strict'), fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const {Schema,Fragment,Slice}=require('@tiptap/pm/model');
const {EditorState}=require('@tiptap/pm/state');
const {tableNodes,TableMap,fixTables,CellSelection,mergeCells,splitCell,toggleHeader,__insertCells,__clipCells}=require('@tiptap/pm/tables');
const schema=new Schema({nodes:{doc:{content:'block+'},paragraph:{group:'block',content:'text*'},text:{},...tableNodes({tableGroup:'block',cellContent:'paragraph+'})}});
const cell=(text,cs=1,rs=1)=>schema.node('table_cell',{colspan:cs,rowspan:rs,colwidth:Array(cs).fill(123)},[schema.node('paragraph',null,text?[schema.text(text)]:[])]);
const row=c=>schema.node('table_row',null,c);
const table=rows=>schema.node('table',null,rows.map(row));
const base=table(Array.from({length:3},(_,r)=>Array.from({length:3},(_,c)=>cell(`${r},${c}`))));
const sources=[table([[cell('X')]]),table([[cell('A'),cell('B')],[cell('C'),cell('D')]]),table([[cell('merged',2,2),cell('right')],[cell('below')]])];
const targets=[base,table([[cell('wide',3,2)],[ ],[cell('a'),cell('b'),cell('c')]]),sources[2]];
// Include wide and narrow leading row spans, partial replacements, and the
// same operation in the interior of a table. Retain the unmodified PM output.
for (let span=1;span<=3;span++) for(let start=0;start<=1;start++) {
 const cells=(r,n)=>Array.from({length:n},(_,i)=>cell('R'+r+'C'+i));
 targets.push(table([...(start?[cells(0,3)]:[]),[cell('top',span,2),...cells(1,3-span)],cells(2,3-span),cells(3,3)]));
}
const cases=[],expected=[];
function js(node){const v=node.toJSON();function rename(n){n.type=({table_row:'tableRow',table_cell:'tableCell',table_header:'tableHeader'})[n.type]||n.type;n.content?.forEach(rename);}rename(v);return v;}
function pm(value){value=structuredClone(value);function rename(n){n.type=({tableRow:'table_row',tableCell:'table_cell',tableHeader:'table_header'})[n.type]||n.type;n.content?.forEach(rename);}rename(value);return schema.nodeFromJSON(value);}
for(const target of targets)for(const source of sources){const map=TableMap.get(target),sm=TableMap.get(source);for(let r=0;r<map.height;r++)for(let c=0;c<map.width;c++){
 // A text caret/rectangle starts at the owning cell, never inside its span.
 const owner=map.findCell(map.map[r*map.width+c]);if(owner.top!==r || owner.left!==c)continue;
 const state=EditorState.create({schema,doc:schema.node('doc',null,[target])});let result;
 __insertCells(state,tr=>result=tr.doc.child(0),1,{top:r,left:c},{width:sm.width,height:sm.height,rows:Array.from({length:source.childCount},(_,i)=>source.child(i).content)});
 for(let pass=0;pass<5;pass++){const fixed=fixTables(EditorState.create({schema,doc:schema.node("doc",null,[result])}));if(!fixed)break;result=fixed.doc.child(0);}
 assert.equal(TableMap.get(result).problems,null);
 cases.push({operation:'insert',table:js(target),source:js(source),top:r,left:c});expected.push(result);
}}
// Include clipped and repeated merged cells. Repair the same way as the editor.
for(const source of sources)for(let height=1;height<=4;height++)for(let width=1;width<=4;width++){
 const map=TableMap.get(source),clip=__clipCells({width:map.width,height:map.height,rows:Array.from({length:source.childCount},(_,i)=>source.child(i).content)},width,height);
 cases.push({operation:'tile',table:js(source),height,width});let result=schema.node('table',null,clip.rows.map(c=>schema.node('table_row',null,c)));
 for(let pass=0;pass<5;pass++){const fixed=fixTables(EditorState.create({schema,doc:schema.node("doc",null,[result])}));if(!fixed)break;result=fixed.doc.child(0);}
 assert.equal(TableMap.get(result).problems,null);
 expected.push(result);
}
const clipboardCount = cases.length;
const actions = {merge: mergeCells, split: splitCell, row: toggleHeader('row'), column: toggleHeader('column')};
const variants = [...targets];
for (const fixed of [true, false]) for (const hasRow of [true, false]) for (const hasColumn of [true, false]) {
  variants.push(table(Array.from({length: 3}, (_, r) => Array.from({length: 3}, (_, c) =>
    schema.node((hasRow && !r) || (hasColumn && !c) ? 'table_header' : 'table_cell',
      {colwidth: fixed ? [100 + c * 30] : null}, cell((r + c) % 2 ? '中文🙂' : '').content)))));
}
for (const target of variants) {
  const doc = schema.node('doc', null, [target]);
  const map = TableMap.get(target);
  const cells = [...new Set(map.map)];
  for (const start of cells) for (const end of cells) {
    const rect = map.rectBetween(start, end);
    const selection = CellSelection.create(doc, start + 1, end + 1);
    const state = EditorState.create({schema, doc, selection});
    for (const [operation, command] of Object.entries(actions)) {
      if ((operation === 'merge') === (start === end)) continue;
      let changed;
      if (!command(state, tr => { changed = tr.doc; })) continue;
      const fixed = fixTables(EditorState.create({schema, doc: changed}));
      const result = (fixed?.doc || changed).firstChild;
      assert.equal(TableMap.get(result).problems, null);
      cases.push({operation, table: js(target), top: rect.top, left: rect.left,
        bottom: rect.bottom - 1, right: rect.right - 1});
      expected.push(result);
    }
  }
}
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-clipboard-'));fs.writeFileSync(path.join(root,'in.json'),JSON.stringify(cases));
const run=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--table-clipboard-cases',path.join(root,'in.json'),path.join(root,'out.json')],{encoding:'utf8'});assert.equal(run.status,0,run.stdout+run.stderr);
const results=JSON.parse(fs.readFileSync(path.join(root,'out.json')));
results.forEach((value,i)=>{assert.ok(!value.error,`case ${i}: ${value.error}`);const actual=pm(value.table);assert.equal(TableMap.get(actual).problems,null);assert.deepEqual(actual.toJSON(),expected[i].toJSON(),`case ${i}: ${JSON.stringify(cases[i])}`);});
console.log('PASS', clipboardCount, 'table clipboard cases and', cases.length - clipboardCount,
  'merge, split and header cases match ProseMirror.');
fs.rmSync(root, {recursive:true, force:true});
