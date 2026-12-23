// Development-only extraction of the pinned pinyin-pro dictionaries. The app
// reads JSON data with Swift; no JavaScript engine or source is shipped.
import fs from 'node:fs';
import path from 'node:path';
import {createRequire} from 'node:module';
const require=createRequire(import.meta.url);
const root=path.dirname(require.resolve('pinyin-pro/package.json'));
const version=JSON.parse(fs.readFileSync(path.join(root,'package.json'))).version;
if(version!=='3.28.1')throw Error('Review dictionary changes before updating the pinned version.');
const code=fs.readFileSync(path.join(root,'dist/index.mjs'),'utf8')+'\nexport {map, PatternsNormal};';
const library=await import('data:text/javascript;base64,'+Buffer.from(code).toString('base64'));
const characters={};
for(const [readings,chars] of Object.entries(library.map))for(const char of chars)
 characters[char]=[...new Set(library.convert(readings.split(' '),{format:'toneNone'}))];
const patterns=library.PatternsNormal.filter(p=>p.priority===1).map(p=>({text:p.zh,syllables:library.convert(p.pinyin.split(' '),{format:'toneNone'}),probability:p.probability}));
const destination=new URL('../Sources/KangarooCore/Resources/SearchPinyin.json',import.meta.url);
fs.writeFileSync(destination,JSON.stringify({version,characters,patterns})+'\n');
fs.copyFileSync(path.join(root,'LICENSE'),new URL('../ThirdParty/Pinyin-Pro-LICENSE',import.meta.url));
console.log('Exported',Object.keys(characters).length,'characters,',patterns.length,'phrases; max length',Math.max(...patterns.map(p=>Array.from(p.text).length)));
