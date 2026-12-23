// Development-only oracle isolation. NODE_PATH alone can mix a partial project
// node_modules with a complete build tree. ProseMirror uses instanceof checks,
// so two copies silently change selection behavior even at identical versions.
const fs=require('node:fs'),path=require('node:path'),Module=require('node:module');
let configured;
function modules(){
 return Object.keys(require.cache).filter(file=>/[\\/]prosemirror-(state|model|view)[\\/]dist[\\/]index\.(?:cjs|js)$/.test(file));
}
function verify(){
 const groups=new Map();
 for(const file of modules()){
  const name=file.match(/prosemirror-(state|model|view)[\\/]dist/)[1];
  if(groups.has(name))throw Error(`Oracle loaded duplicate prosemirror-${name}: ${groups.get(name)} and ${file}`);
  groups.set(name,file);
 }
}
function install(modulePath){
 if(!modulePath){verify();return;}
 const directory=fs.realpathSync(path.resolve(modulePath.split(path.delimiter)[0]));
 if(configured){if(configured!==directory)throw Error('Cannot switch oracle dependencies within one process');return;}
 const prefix=directory+path.sep;
 const existing=modules().filter(file=>!file.startsWith(prefix));
 if(existing.length)throw Error('Install oracle dependency isolation before importing editor modules: '+existing.join(', '));
 const resolver=Module._resolveFilename;
 const parent=new Module(path.join(path.dirname(directory),'package.json'));
 parent.filename=parent.id;parent.paths=[directory];
 Module._resolveFilename=function(request,source,isMain,options){
  const bare=!request.startsWith('.')&&!path.isAbsolute(request);
  if(bare&&!Module.isBuiltin(request)&&request!=='electron'&&!request.startsWith('electron/')&&!source?.filename?.startsWith(prefix)){
   // Missing dependencies must fail instead of falling back to the partial tree.
   return resolver.call(this,request,parent,isMain,options);
  }
  return resolver.call(this,request,source,isMain,options);
 };
 configured=directory;
 process.env.NODE_PATH=directory;Module._initPaths();
}
module.exports={install,verify};
