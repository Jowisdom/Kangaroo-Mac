require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only comparison with the exact table keyboard commands in the old editor.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const {Schema} = require('@tiptap/pm/model');
const {EditorState, Selection} = require('@tiptap/pm/state');
const {tableNodes, tableEditing} = require('@tiptap/pm/tables');
const specs = tableNodes({tableGroup: 'block', cellContent: 'block+'});
const schema = new Schema({nodes: {
  doc: {content: 'block+'}, paragraph: {group: 'block', content: 'inline*'}, text: {group: 'inline'},
  table: {...specs.table, content: 'tableRow+'}, tableRow: {...specs.table_row, content: '(tableCell | tableHeader)*'},
  tableCell: specs.table_cell, tableHeader: specs.table_header,
}});
function checkCases(path) {
  const cases = JSON.parse(fs.readFileSync(path, 'utf8'));
  const plugin = tableEditing();
  for (const [index, c] of cases.entries()) {
    const doc = schema.nodeFromJSON(c.doc);
    let state = EditorState.create({doc, selection: Selection.fromJSON(doc, c.selection)});
    const view = {get state() { return state; }, dispatch(tr) { state = state.apply(tr); }, endOfTextblock() { return true; }};
    const handled = plugin.props.handleKeyDown(view, {key: c.key, keyCode: {ArrowLeft: 37, ArrowUp: 38, ArrowRight: 39, ArrowDown: 40}[c.key], shiftKey: c.shift, ctrlKey: false, metaKey: false, altKey: false});
    assert.ok(handled, `case ${index} is handled by original table plugin`);
    assert.deepEqual(c.native, state.selection.toJSON(), `case ${index}: ${c.key} shift=${c.shift} from ${JSON.stringify(c.selection)}`);
    assert.deepEqual(state.doc.toJSON(), doc.toJSON(), 'navigation leaves document unchanged');
  }
  console.log(`PASS ${cases.length} native table keyboard cases match original ProseMirror: four directions, text/cell selection, extension/reversal, spans and table exits.`);
}
module.exports = {checkCases};
if (require.main === module) checkCases(process.argv[2] || '/private/tmp/kangaroo-native-navigation-cases.json');
