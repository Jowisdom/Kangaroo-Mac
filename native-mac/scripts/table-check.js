require('./original-editor-runtime').install(process.env.NODE_PATH);
// Development-only oracle using the same ProseMirror table engine as the existing editor.
const assert = require('node:assert/strict');
const fs = require('node:fs');
const os = require('node:os');
const path = require('node:path');
const {spawnSync} = require('node:child_process');
const {Schema} = require('@tiptap/pm/model');
const {tableNodes, TableMap} = require('@tiptap/pm/tables');
const MarkdownIt = require('markdown-it');
const specs = tableNodes({tableGroup: 'block', cellContent: 'block+'});
const schema = new Schema({nodes: {
  doc: {content: 'block+'}, paragraph: {group: 'block', content: 'inline*'}, text: {group: 'inline'},
  table: {...specs.table, content: 'tableRow+'},
  tableRow: {...specs.table_row, content: '(tableCell | tableHeader)*'},
  tableCell: specs.table_cell, tableHeader: specs.table_header,
}});
const root = fs.mkdtempSync(path.join(os.tmpdir(), 'kangaroo-table-oracle-'));
const output = path.join(root, 'tables.json');
const binary = path.resolve(__dirname, '../.build/debug/KangarooCoreChecks');
const result = spawnSync(binary, ['--table-fixtures', output], {encoding: 'utf8'});
assert.equal(result.status, 0, result.stderr + result.stdout);
const parser = new MarkdownIt({html: true});
const fixtures = JSON.parse(fs.readFileSync(output, 'utf8'));
for (const fixture of fixtures) {
  const table = schema.nodeFromJSON(fixture.table);
  table.check();
  const map = TableMap.get(table);
  assert.equal(map.problems, null, `${fixture.name}: ${JSON.stringify(map.problems)}`);
  const tokens = parser.parse(fixture.markdown, {});
  const rows = tokens.filter(token => token.type === 'tr_open').length;
  const cells = tokens.filter(token => ['th_open', 'td_open'].includes(token.type)).length;
  assert.equal(rows, map.height, fixture.name + ' Markdown rows');
  assert.equal(cells, map.height * map.width, fixture.name + ' Markdown columns');
}
console.log(`PASS ${fixtures.length} native table variants: original ProseMirror schema and span validator, Markdown grid dimensions.`);
