import {test} from 'node:test';
import assert from 'node:assert/strict';
import {readFileSync} from 'node:fs';
import vm from 'node:vm';

const html=readFileSync(new URL('../web/index.html',import.meta.url),'utf8');
const setup=readFileSync(new URL('../web/graph_browser_setup.js',import.meta.url),'utf8');
const bootstrap=readFileSync(new URL('../web/flutter_bootstrap.js',import.meta.url),'utf8')
 .replace('{{flutter_js}}','').replace('{{flutter_build_config}}','').replace('{{flutter_service_worker_version}}',"'synthetic'");
function fixture(load,baseURI='https://graphs.example/',hasStartup=true,hasSetup=true){
 const elements=new Map(['bugman-startup','bugman-startup-title','bugman-startup-message','bugman-startup-reload'].map(id=>[id,{textContent:'',hidden:true,remove(){elements.delete(id);}}]));
 const listeners={};let timeout;let reloads=0;
 const addEventListener=(name,fn)=>listeners[name]=fn;
 elements.get('bugman-startup-reload').addEventListener=addEventListener;
 if (!hasStartup) elements.clear();
 const window={location:{href:baseURI+'?graph=SYNTHETIC-KEY',reload(){reloads++;}},addEventListener};
 const context={window,URL,document:{baseURI,addEventListener,getElementById:id=>elements.get(id)},setTimeout:fn=>{timeout=fn;return 1;},clearTimeout:()=>{},console:{error:()=>{}},_flutter:{buildConfig:{builds:[{mainJsPath:'main.dart.js'}]},loader:{load}}};
 if(hasSetup)vm.runInNewContext(setup,context);
 return{context,elements,listeners,slow:()=>timeout(),reloads:()=>reloads};
}
test('Ops Brain can run setup and dismiss startup with inline scripts blocked',()=>{
 const scripts=[...html.matchAll(/<script\b([^>]*)>([\s\S]*?)<\/script>/gi)];
 assert.ok(scripts.every(([,attrs,body])=>/\bsrc="/.test(attrs) && !body.trim()));
 assert.doesNotMatch(html,/\son\w+\s*=/i);
 const setupIndex=scripts.findIndex(([,attrs])=>attrs.includes('src="graph_browser_setup.js?'));
 const bootstrapIndex=scripts.findIndex(([,attrs])=>attrs.includes('src="flutter_bootstrap.js?'));
 assert.ok(setupIndex>=0 && setupIndex<bootstrapIndex);
 assert.doesNotMatch(scripts[setupIndex][1],/\b(async|defer)\b/);
 for (const base of ['https://graphs.example/','https://ops.example/bugman-graphs/']) {
  const f=fixture(()=>Promise.resolve(),base);
  assert.equal(f.context.dartPdfJsBaseUrl,base+'vendor/pdfjs/');
  let blocked=false;
  f.listeners.contextmenu({preventDefault(){blocked=true;}});
  assert.ok(blocked);
  f.context.window.bugManStartup.complete();
  assert.equal(f.elements.has('bugman-startup'),false);
 }
 const old=fixture(()=>Promise.resolve(),'https://ops.example/bugman-graphs/',false);
 assert.equal(old.context.dartPdfJsBaseUrl,'https://ops.example/bugman-graphs/vendor/pdfjs/');
});
test('working engine dismisses the overlay even when setup failed to load',async()=>{
 const f=fixture(async options=>options.onEntrypointLoaded({
  initializeEngine:async()=>({runApp:async()=>{}}),
 }),'https://ops.example/bugman-graphs/',true,false);
 assert.ok(f.elements.has('bugman-startup'));
 vm.runInNewContext(bootstrap,f.context);
 await new Promise(resolve=>setImmediate(resolve));
 assert.equal(f.elements.has('bugman-startup'),false);
});
test('slow startup and script failure expose reload without changing graph key',()=>{
 const f=fixture(()=>Promise.resolve());f.slow();assert.match(f.elements.get('bugman-startup-title').textContent,/Still opening/);assert.equal(f.elements.get('bugman-startup-reload').hidden,false);
 f.listeners.error({target:{tagName:'SCRIPT'}});assert.match(f.elements.get('bugman-startup-title').textContent,/could not open/);f.listeners.click();assert.equal(f.reloads(),1);assert.match(f.context.window.location.href,/graph=SYNTHETIC-KEY$/);
});
test('engine initialization failure shows recovery; successful run removes loading UI',async()=>{
 for(const fails of [true,false]){
  const f=fixture(async options=>{assert.equal(options.config.canvasKitBaseUrl,'canvaskit/');await options.onEntrypointLoaded({initializeEngine:async()=>{if(fails)throw Error('synthetic failure');return{runApp:async()=>{}};}});});
  vm.runInNewContext(bootstrap,f.context);await new Promise(resolve=>setImmediate(resolve));
  if(fails)assert.match(f.elements.get('bugman-startup-title').textContent,/could not open/);else{assert.equal(f.elements.has('bugman-startup'),false);f.listeners.error({target:{tagName:'SCRIPT'}});f.listeners.unhandledrejection();assert.equal(f.elements.has('bugman-startup'),false);}
 }
});
test('entrypoint loader rejection shows recovery',async()=>{
 const f=fixture(()=>Promise.reject(Error('synthetic entrypoint failure')));vm.runInNewContext(bootstrap,f.context);await new Promise(resolve=>setImmediate(resolve));assert.match(f.elements.get('bugman-startup-title').textContent,/could not open/);
});

test('unhandled startup dependency rejection offers recovery before engine callback',()=>{
 const f=fixture(()=>Promise.resolve());f.listeners.unhandledrejection();assert.match(f.elements.get('bugman-startup-title').textContent,/could not open/);assert.equal(f.elements.get('bugman-startup-reload').hidden,false);
});


test('HTML and entrypoint use the same release cache key',()=>{
 const htmlRelease=html.match(/flutter_bootstrap\.js\?release=([^"']+)/)?.[1];
 const setupRelease=html.match(/graph_browser_setup\.js\?release=([^"']+)/)?.[1];
 const bootstrapRelease=bootstrap.match(/const bugManRelease = ['"]([^'"]+)/)?.[1];
 assert.ok(htmlRelease);assert.equal(htmlRelease,bootstrapRelease);assert.equal(setupRelease,bootstrapRelease);
});
