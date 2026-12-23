const fs=require('node:fs'),path=require('node:path'),os=require('node:os'),cp=require('node:child_process'),assert=require('node:assert/strict');
const core=require('../../search-core');
const {pinyin}=require('pinyin-pro');
const sources=['中文搜索','重庆银行行长','音乐快乐长大','项目计划','研究生生命起源','一个人不一样','了不起的旅行','hello world','CAFÉ résumé','文件名 Report.pdf','版本 2.0.140','ＡＢＣ１２３','待办事项完成','附件/设计草图.png','关于 macOS AppKit 的笔记','重复々中文','学习 Swift 中文教程','重行还长数乐藏得了','中国人民银行','北京大学生物系','Alpha beta gamma','foo-bar_baz','cafe\u0301','İstanbul','吕梁女儿','龘齉龖','繁體漢字臺灣','123 一二三','很长的正文 '.repeat(80)+'末尾搜索'];
const queries=['中文','zhongwen','zw','zws','chongqing','cq','yinhang','yh','yinhagn','hangzhang','yinle','yy','kuail','jihu','计划 项目','zhong 文','swift 中文','alpha gamma','cafe','resume','ABC','123','设计','sjct','完成','wanceng','liang','nv','lu','input','foobar','bar baz','___',' ','搜索','sousuo','ss','zg','sh','z','了','liao','lü','cgq','worsd'];
const cases=[];
for(const source of sources){const forms=core.buildSearchForms(source);const derived=[forms.pinyinFull,forms.initials,forms.pinyinFull.slice(0,5),forms.pinyinFull.slice(1,5)];for(const query of [...queries,...derived])for(const kind of ['body','heading','task','attachment'])cases.push({source,query,kind});}
const dictionary=JSON.parse(fs.readFileSync(path.resolve('native-mac/Sources/KangarooCore/Resources/SearchPinyin.json')));
for(const item of dictionary.patterns){const forms=core.buildSearchForms(item.text);for(const query of [forms.pinyinFull,forms.initials])cases.push({source:item.text,query,kind:'heading'});}
const dir=fs.mkdtempSync(path.join(os.tmpdir(),'kangaroo-search-oracle-'));fs.writeFileSync(path.join(dir,'input.json'),JSON.stringify(cases));
const result=cp.spawnSync(path.resolve('native-mac/.build/debug/KangarooCoreChecks'),['--search-cases',path.join(dir,'input.json'),path.join(dir,'output.json')],{encoding:'utf8'});assert.equal(result.status,0,result.stderr+result.stdout);
const actual=JSON.parse(fs.readFileSync(path.join(dir,'output.json'))),failures=[];
cases.forEach((c,i)=>{const value=core.matchSearchText(c.source,c.query,{kind:c.kind});const expected=value?{score:value.score,type:value.matchType,matchedBy:value.matchedBy,ranges:value.ranges}:null;try{if(expected&&actual[i]){assert.ok(Math.abs(expected.score-actual[i].score)<1e-8);expected.score=actual[i].score;}assert.deepEqual(actual[i],expected);}catch{failures.push({case:c,expected,actual:actual[i]});}});
fs.writeFileSync(path.join(dir,'failures.json'),JSON.stringify(failures,null,2));console.log('Search cases:',cases.length,'failures:',failures.length,'details:',dir);if(failures.length)console.log(JSON.stringify(failures.slice(0,5),null,2));process.exitCode=failures.length?1:0;
