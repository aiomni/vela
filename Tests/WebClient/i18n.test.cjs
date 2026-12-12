'use strict';
const test=require('node:test'),assert=require('node:assert/strict');
const fs=require('node:fs'),path=require('node:path'),vm=require('node:vm');
const web=path.resolve(__dirname,'../../Sources/RemoteServer/Web');
const catalog=JSON.parse(fs.readFileSync(path.join(web,'locales/zh-Hans.json'),'utf8'));
function client(saved){
 const storage=new Map(saved?[['vela.language',saved]]:[]);
 const context={localStorage:{getItem:key=>storage.get(key),setItem:(key,value)=>storage.set(key,value)},module:{exports:{}},Event:class{}};
 vm.runInNewContext(fs.readFileSync(path.join(web,'i18n.js'),'utf8'),context);
 const api=context.module.exports;api.setCatalog(catalog);return {api,storage};
}
test('English is the default and unsupported preferences fall back to English',()=>{
 assert.equal(client().api.language,'en');assert.equal(client('fr').api.language,'en');
 assert.equal(client().api.t('Connect'),'Connect');
});
test('Chinese selection persists and switching back restores English',async()=>{
 const {api,storage}=client();await api.setLanguage('zh-Hans');
 assert.equal(storage.get('vela.language'),'zh-Hans');assert.equal(api.t('Connect'),catalog.Connect);
 assert.equal(api.t('An unknown display name'),'An unknown display name');
 await api.setLanguage('en');assert.equal(api.t(catalog.Connect),'Connect');
 assert.equal(client('zh-Hans').api.language,'zh-Hans');
});
test('formatted messages localize in either direction without interpreting argument braces',async()=>{
 const {api}=client();assert.equal(api.t('Error {0}: {1}','{1}','reason'),'Error {1}: reason');
 await api.setLanguage('zh-Hans');assert.ok(api.t('Display {0}','Connect').endsWith('Connect'));const translated=api.t('Display {0}',42);
 assert.equal(api.t('Display 42'),translated);await api.setLanguage('en');assert.equal(api.t(translated),'Display 42');
});
test('every catalog template substitutes opaque arguments once in either language', async () => {
 const {api}=client();
 const slots=/\{(\d+)\}/g;
 const templates=Object.keys(catalog).filter(key=>/\{\d+\}/.test(key));
 assert.ok(templates.length>0);
 for(const language of ['en','zh-Hans']){
  await api.setLanguage(language);
  for(const key of templates){
   const indices=[...key.matchAll(slots)].map(match=>Number(match[1]));
   const args=Array.from({length:Math.max(...indices)+1},(_,i)=>`⟦${i}: {${i+1}} \u6d4b\u8bd5 $&⟧`);
   const expected=(language==='en'?key:catalog[key]).replace(slots,(_,index)=>args[Number(index)]);
   assert.equal(api.t(key,...args),expected,`${language} ${key}`);
  }
 }
});
test('web and native catalogs match, with the same placeholders and English keys',()=>{
 const native=JSON.parse(fs.readFileSync(path.resolve(__dirname,'../../Sources/VelaLocalization/Resources/zh-Hans.json'),'utf8'));
 assert.deepEqual(catalog,native);
 for(const [english,chinese] of Object.entries(catalog)){
  assert.doesNotMatch(english,/\p{Script=Han}/u);assert.ok(chinese.length);
  assert.deepEqual((english.match(/\{\d+\}/g)||[]).sort(),(chinese.match(/\{\d+\}/g)||[]).sort(),english);
 }
});
test('the HTML fallback is English and language selection is available before and after login',()=>{
 const html=fs.readFileSync(path.join(web,'index.html'),'utf8');
 assert.match(html,/<html lang="en">/);assert.doesNotMatch(html,/\p{Script=Han}/u);
 assert.equal((html.match(/class="language-switch"/g)||[]).length,2);
 assert.equal((html.match(/button type="button" data-language=/g)||[]).length,4);
 assert.doesNotMatch(html,/<select[^>]*data-language/);
 assert.ok(html.indexOf('/i18n.js')<html.indexOf('/app.js'));
});

test('the original DOM key survives duplicate translations and controller updates', async()=>{
 const {api}=client();
 const nodes=['Color','Colors'].map(nodeValue=>({nodeValue}));
 const scope={createTreeWalker(){const it=nodes.values();return {nextNode:()=>it.next().value};},querySelectorAll:()=>[]};
 // The fixture supplies only the translatable text nodes.
 for(const language of ['zh-Hans','en','zh-Hans','en']){
  await api.setLanguage(language);api.apply(scope);
  assert.deepEqual(nodes.map(n=>n.nodeValue),language==='en'?['Color','Colors']:[catalog.Color,catalog.Colors]);
 }
 nodes[0].nodeValue='Connect';
 await api.setLanguage('zh-Hans');api.apply(scope);
 assert.equal(nodes[0].nodeValue,catalog.Connect);
});
