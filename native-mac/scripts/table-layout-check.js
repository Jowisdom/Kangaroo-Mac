require('./original-editor-runtime').install(process.env.NODE_PATH);
// Original application layout functions, including its actual resize method and
// transaction writer. Development-only; no JS is included in the native app.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const {Schema}=require('@tiptap/pm/model'),{EditorState}=require('@tiptap/pm/state');
const layout=require('../../table-layout');
const schema=new Schema(require('./editor-schema')());
const p={type:'paragraph',content:[{type:'text',text:'中文 😀'}]};
const cell=(widths,attrs={})=>({type:'tableCell',attrs:{colspan:widths?.length||1,rowspan:1,colwidth:widths,...attrs},content:[p]});
const table=rows=>({type:'table',attrs:{layoutMode:'auto'},content:rows.map(content=>({type:'tableRow',content}))});
const tables=[
 table([[cell(null),cell(null),cell(null)]]),
 table([[cell([160]),cell([240]),cell([80])],[cell([160]),cell([240]),cell([80])]]),
 table([[cell([20]),cell([12000]),cell([78.5])]]),
 table([[cell([0]),cell([null]),cell([-10])],[cell([90]),cell([130]),cell([210])]]),
 table([[cell([120,180],{rowspan:2}),cell([95])],[cell([95])]]),
 table([[cell(['88']),cell([true]),cell([false]),cell(['invalid'])]]),
 table([[cell([60]),cell([60])]]),
 table([[cell([10000]),cell([60]),cell([96]),cell([60])]]),
];
const cases=[],expected=[];
for(const json of tables){
 const node=schema.nodeFromJSON(json);node.check();const stored=layout.getColumnWidths(node);
 for(const available of [0,1,119,180,287,288,319,480,599,600,777,1001,4096,30000]){
  const fitted=layout.fitColumnWidths(stored,available);
  for(let boundary=0;boundary<stored.length;boundary++)for(const delta of [-10000,-101,-35,-1,0,1,35,101,10000]){
   const resized=layout.ResizableTableView.prototype.resizeWidths(fitted,delta,boundary,boundary===stored.length-1);
   const doc=schema.nodes.doc.create(null,[node]);const state=EditorState.create({schema,doc});const tr=state.tr;
   assert.equal(layout.writeTableLayout(tr,0,resized,'fixed'),true);
   cases.push({operation:'tableLayout',document:node.toJSON(),available,boundary,delta});
   expected.push({stored,fitted,resized,document:tr.doc.child(0).toJSON()});
  }
 }
}
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-table-layout-'));
const input=path.join(root,'input.json'),output=path.join(root,'output.json');fs.writeFileSync(input,JSON.stringify(cases));
const binary=path.resolve(__dirname,'../.build/debug/KangarooCoreChecks');
const run=spawnSync(binary,['--document-cases',input,output],{encoding:'utf8',timeout:60000});assert.equal(run.status,0,run.stdout+run.stderr);
const results=JSON.parse(fs.readFileSync(output,'utf8'));assert.equal(results.length,cases.length);
for(let i=0;i<cases.length;i++)assert.deepEqual(results[i],JSON.parse(JSON.stringify(expected[i])),JSON.stringify({case:i,input:cases[i]}));
console.log(`PASS ${cases.length} native table layout cases match original width resolution, proportional fitting, adjacent/whole-table resizing and layout transactions.`);
