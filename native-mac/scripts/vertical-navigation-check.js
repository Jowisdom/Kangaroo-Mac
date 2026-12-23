// Development-only real keyboard oracle; Electron is never part of the native app.
const assert = require('node:assert/strict'), fs = require('node:fs'), os = require('node:os'), path = require('node:path');
const {spawnSync} = require('node:child_process');
const cases = JSON.parse(fs.readFileSync(process.argv[2] || '/private/tmp/kangaroo-native-vertical-cases.json', 'utf8'));
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-vertical-oracle-'));
const output = path.join(root, 'browser.json');
const setup = `var {Schema}=require(${JSON.stringify(require.resolve('@tiptap/pm/model'))});
var {EditorState,Selection}=require(${JSON.stringify(require.resolve('@tiptap/pm/state'))});
var {EditorView}=require(${JSON.stringify(require.resolve('@tiptap/pm/view'))});
var schema=new Schema({nodes:{doc:{content:'paragraph+'},paragraph:{content:'text*',toDOM:()=>['p',0]},text:{}}});
document.body.style.cssText='font:16px -apple-system;width:600px';
var view=new EditorView(document.body,{state:EditorState.create({schema})});`;
const main = path.join(root, 'main.cjs');
fs.writeFileSync(main, `const {app,BrowserWindow}=require('electron');
app.whenReady().then(async()=>{try{
const w=new BrowserWindow({show:false,width:800,height:700,webPreferences:{backgroundThrottling:false,nodeIntegration:true,contextIsolation:false,sandbox:false}});
await w.loadURL('about:blank');await w.webContents.executeJavaScript(${JSON.stringify(setup)});
const cases=${JSON.stringify(cases)},results=[];
for(const c of cases){
await w.webContents.executeJavaScript('var doc=schema.nodeFromJSON('+JSON.stringify(c.doc)+');view.updateState(EditorState.create({doc,selection:Selection.fromJSON(doc,'+JSON.stringify(c.selection)+')}));view.focus();');
w.webContents.focus();const event={keyCode:c.key,modifiers:c.shift?['shift']:[]};
w.webContents.sendInputEvent({...event,type:'keyDown'});w.webContents.sendInputEvent({...event,type:'keyUp'});
await new Promise(r=>setTimeout(r,35));results.push(await w.webContents.executeJavaScript('view.state.selection.toJSON()'));
}
require('fs').writeFileSync(${JSON.stringify(output)},JSON.stringify(results));app.exit(0);
}catch(e){console.error(e);app.exit(1)}});`);
const electron = process.env.KANGAROO_ELECTRON || require('electron');
const result = spawnSync(electron, [main], {encoding: 'utf8', timeout: 60000});
assert.equal(result.status, 0, result.stderr + result.stdout);
const browser = JSON.parse(fs.readFileSync(output, 'utf8'));
for (let i = 0; i < cases.length; i++) assert.deepEqual(cases[i].native, browser[i], `case ${i}: ${cases[i].key} shift=${cases[i].shift} from ${JSON.stringify(cases[i].selection)}`);
console.log(`PASS ${cases.length} native vertical navigation cases match actual ProseMirror browser keystrokes: carets, forward/backward ranges, collapse, extension and document boundaries.`);
