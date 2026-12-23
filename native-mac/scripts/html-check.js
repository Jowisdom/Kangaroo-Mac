// Development oracle only: the native app never runs Electron or a browser parser.
const assert=require('node:assert/strict'),fs=require('node:fs'),os=require('node:os'),path=require('node:path');
const {spawnSync}=require('node:child_process');
const fixtures=[
 '<p>中文 &amp; emoji 👩🏽‍💻 &lt;literal&gt;</p>',
 '<p>A <strong>bold <em>both</em></strong> after</p>',
 '<p><u>under</u> <s>strike</s> <code>code</code> <a href="https://example.com/a?x=1&amp;y=2">link</a></p>',
 '<h1>One</h1><h3>Three</h3><blockquote><p>quote</p><p>another</p></blockquote><hr>',
 '<ul><li>first<ul><li>nested</li></ul></li><li>second</li></ul>',
 '<ol start="5"><li><p>first</p><p>second paragraph</p></li><li>last</li></ol>',
 '<pre><code class="language-swift">let a = 1\n  print(a)\n</code></pre>',
 '<p>before<br>after<br>last</p>',
 '<table><tr><th colspan="2">Title</th></tr><tr><td>A</td><td><strong>B</strong></td></tr></table>',
 '<table><tr><td rowspan="2" data-colwidth="180">Span</td><td>X</td></tr><tr><td>Y</td></tr></table>',
 '<table><tr><td><p>First</p><ul><li>nested</li></ul></td><td><table><tr><td>inner</td></tr></table></td></tr></table>',
 '<p><span style="color:#123456">color</span><mark data-kangaroo-highlight="#ffcc00">highlight</mark></p>',
 '<p>  A   <b>B </b> C  </p>',
 '<div><p>one</p><div><p>two</p></div></div>',
 '<h2></h2><p></p>',
 '<p>Latin&nbsp;space 汉字</p>',
 '<pre>one<br>two</pre>',
];
const root=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-html-oracle-'));
const input=path.join(root,'input.json'),output=path.join(root,'native.json');fs.writeFileSync(input,JSON.stringify(fixtures.map(html=>({html}))));
const native=spawnSync(path.resolve(__dirname,'../.build/debug/KangarooCoreChecks'),['--html-cases',input,output],{encoding:'utf8'});assert.equal(native.status,0,native.stdout+native.stderr);
const values=JSON.parse(fs.readFileSync(output));for(const value of values)assert.ok(!value.error,value.error);
const model=require.resolve('@tiptap/pm/model'),tables=require.resolve('@tiptap/pm/tables');
function browserCheck(fixtures,values,modelPath,tablePath){
 const {Schema,DOMParser}=require(modelPath),{tableNodes}=require(tablePath);
 const t=tableNodes({tableGroup:'block',cellContent:'block+'});
 const schema=new Schema({nodes:{doc:{content:'block+'},text:{group:'inline'},paragraph:{group:'block',content:'inline*',parseDOM:[{tag:'p'}]},heading:{group:'block',content:'inline*',attrs:{level:{default:1}},parseDOM:[1,2,3,4,5,6].map(level=>({tag:'h'+level,attrs:{level}}))},blockquote:{group:'block',content:'block+',parseDOM:[{tag:'blockquote'}]},horizontalRule:{group:'block',parseDOM:[{tag:'hr'}]},hardBreak:{inline:true,group:'inline',parseDOM:[{tag:'br'}]},codeBlock:{group:'block',content:'text*',marks:'',code:true,attrs:{language:{default:null}},parseDOM:[{tag:'pre',preserveWhitespace:'full',getAttrs:el=>({language:el.querySelector('code')?.className.match(/language-([^ ]+)/)?.[1]||null})}]},bulletList:{group:'block',content:'listItem+',parseDOM:[{tag:'ul'}]},orderedList:{group:'block',content:'listItem+',attrs:{start:{default:1}},parseDOM:[{tag:'ol',getAttrs:el=>({start:+el.getAttribute('start')||1})}]},listItem:{content:'paragraph block*',parseDOM:[{tag:'li'}]},table:{...t.table,content:'tableRow+'},tableRow:{...t.table_row,content:'(tableCell|tableHeader)*'},tableCell:t.table_cell,tableHeader:t.table_header},marks:{bold:{parseDOM:[{tag:'b'},{tag:'strong'}]},italic:{parseDOM:[{tag:'i'},{tag:'em'}]},underline:{parseDOM:[{tag:'u'}]},strike:{parseDOM:[{tag:'s'},{tag:'del'}]},code:{parseDOM:[{tag:'code'}]},link:{attrs:{href:{}},parseDOM:[{tag:'a[href]',getAttrs:el=>({href:el.getAttribute('href')})}]},textColor:{attrs:{color:{}},parseDOM:[{tag:'span[style]',getAttrs:el=>{const raw=el.style.color;const nums=raw.match(/\d+/g);return nums?{color:'#'+nums.map(x=>(+x).toString(16).padStart(2,'0')).join('')}:false;}}]},textHighlight:{attrs:{color:{}},parseDOM:[{tag:'mark[data-kangaroo-highlight]',getAttrs:el=>({color:el.getAttribute('data-kangaroo-highlight')})}]}}});
 const parse=html=>DOMParser.fromSchema(schema).parse(new window.DOMParser().parseFromString(html,'text/html').body).toJSON();
 return fixtures.map((html,i)=>({original:parse(html),native:schema.nodeFromJSON({type:'doc',content:values[i].content}).toJSON(),exported:parse(values[i].html)}));
}
const resultPath=path.join(root,'browser.json');
const code=`const {app,BrowserWindow}=require('electron');app.whenReady().then(async()=>{try{const w=new BrowserWindow({show:false,webPreferences:{nodeIntegration:true,contextIsolation:false,sandbox:false}});await w.loadURL('about:blank');const result=await w.webContents.executeJavaScript(${JSON.stringify(`(${browserCheck.toString()})(${JSON.stringify(fixtures)},${JSON.stringify(values)},${JSON.stringify(model)},${JSON.stringify(tables)})`)});require('fs').writeFileSync(${JSON.stringify(resultPath)},JSON.stringify(result));app.exit(0);}catch(e){console.error(e);app.exit(1);}});`;
const main=path.join(root,'oracle.cjs');fs.writeFileSync(main,code);
const electron=process.env.KANGAROO_ELECTRON || '/private/tmp/kangaroo-electron-41.3.0/Electron.app/Contents/MacOS/Electron';
assert.ok(fs.existsSync(electron),'Set KANGAROO_ELECTRON to a development Electron executable for the browser oracle.');
const env={...process.env};delete env.ELECTRON_RUN_AS_NODE;
const run=spawnSync(electron,[main],{encoding:'utf8',env,timeout:30000,maxBuffer:2*1024*1024});assert.equal(run.status,0,run.stderr+run.stdout);
const results=JSON.parse(fs.readFileSync(resultPath));results.forEach((result,i)=>{assert.deepEqual(result.native,result.original,`HTML import ${i}: ${fixtures[i]}`);assert.deepEqual(result.exported,result.original,`HTML export ${i}: ${fixtures[i]}`);});
console.log(`PASS ${fixtures.length} HTML fixtures: native import and export match ProseMirror DOM parsing in the existing development browser runtime.`);
