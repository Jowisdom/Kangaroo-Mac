// Development fixture only; the native app never loads this file or Node.
const fs = require('node:fs'), path = require('node:path'), crypto = require('node:crypto');
const {DatabaseSync} = require('node:sqlite');
function createLegacyDatabaseFixture(temp) {
 const root=path.join(temp,'Legacy Workspace'), cache=path.join(temp,'Legacy Cache');
 const bundle=path.join(root,'资料','旧数据库.kangaroo');
 fs.mkdirSync(path.join(bundle,'attachments'),{recursive:true});
 fs.writeFileSync(path.join(bundle,'text.md'),'# 旧版不完整投影\n');
 fs.writeFileSync(path.join(bundle,'attachments/report.bin'),Buffer.from([0,1,255,10]));
 const document={type:'doc',futureRoot:{keep:true},content:[
  {type:'heading',attrs:{level:1},content:[{type:'text',text:'SQLite 旧文档原生恢复'}]},
  {type:'paragraph',content:[{type:'text',text:'数据库专属内容：中文 👩🏽‍💻 与完整格式',marks:[{type:'bold'}]}]},
  {type:'taskList',content:[{type:'taskItem',attrs:{id:'legacy-stable-task',checked:false,headingLevel:2,calendar:{startDate:'2026-12-01',future:true},completedAt:null},content:[{type:'paragraph',content:[{type:'text',text:'重庆银行日程'}]}]}]},
  {type:'kangarooAttachment',attrs:{href:'attachments/report.bin',label:'数据库附件',id:'legacy-stable-attachment'}},
  {type:'paragraph',content:[{type:'kangarooInlineMath',attrs:{latex:'x^2+y^2',delimiter:'dollar'}}]}
 ]};
 const key=crypto.createHash('sha256').update(path.resolve(root),'utf8').digest('hex').slice(0,32);
 const database=path.join(cache,key,'index.sqlite');fs.mkdirSync(path.dirname(database),{recursive:true});
 const db=new DatabaseSync(database);
 db.exec(`CREATE TABLE document_content(bundle_path TEXT PRIMARY KEY, root_path TEXT NOT NULL, relative_path TEXT NOT NULL, document_json TEXT NOT NULL, content_signature TEXT NOT NULL, indexed_at INTEGER, updated_at INTEGER);
 CREATE TABLE document_meta(bundle_path TEXT PRIMARY KEY,root_path TEXT,relative_path TEXT,document_title TEXT,document_id TEXT,format TEXT,format_version INTEGER,app_version TEXT,created_at TEXT,default_language TEXT,root_block_id TEXT,document_format TEXT);`);
 db.prepare('INSERT INTO document_content VALUES(?,?,?,?,?,?,?)').run(bundle,root,path.relative(root,bundle),JSON.stringify(document),'legacy-fixture',100,200);
 db.prepare('INSERT INTO document_meta VALUES(?,?,?,?,?,?,?,?,?,?,?,?)').run(bundle,root,path.relative(root,bundle),'数据库中的标题','legacy-ui-document-id','kangaroo',1,'1.0.0','2020-01-01T00:00:00Z','markdown','root','tiptap-json');
 db.close();return {root,cache,bundle,database,document};
}
module.exports={createLegacyDatabaseFixture};
