import test from 'node:test';
import assert from 'node:assert/strict';
import { readFile } from 'node:fs/promises';
import vm from 'node:vm';
test('page reader tolerates a negative model-provided line offset', async () => {
 const source = await readFile(new URL('../native/ios-app/Poki/Browser/PageReader.swift', import.meta.url), 'utf8');
 const begin = source.indexOf('  function read('); const end = source.indexOf('  // A short ring', begin);
 assert.ok(begin > 0 && end > begin);
 const context = {performance, location:{href:'https://fixture.invalid'}, document:{title:'Fixture'}, seen:new Set(),
   collect:()=>({lines:[{text:'first'}, {text:'second'}],interactive:0}), format:x=>x.text, plain:x=>x,
   REJECT:/reject/, ACCEPT:/accept/, consentBox:()=>false, humanCheck:()=>false};
 vm.createContext(context); vm.runInContext(source.slice(begin,end)+'; this.read = read;',context);
 assert.equal(JSON.stringify(context.read({offset:-1}).lines), JSON.stringify(['first','second']));
 assert.equal(JSON.stringify(context.read({offset:1}).lines), JSON.stringify(['second']));
});

test('the Swift footer uses the normalized start of the returned page', {skip:process.platform !== 'darwin'}, async () => {
 const {execFileSync} = await import('node:child_process');
 const js = await readFile(new URL('../native/ios-app/Poki/Browser/PageReader.swift', import.meta.url), 'utf8');
 const context = {performance, location:{href:'https://fixture.invalid'}, document:{title:'Fixture'}, seen:new Set(),
   collect:()=>({lines:['first','second'],interactive:0}), format:x=>x, plain:x=>x, REJECT:/reject/, ACCEPT:/accept/, consentBox:()=>false, humanCheck:()=>false};
 vm.createContext(context);
 vm.runInContext(js.slice(js.indexOf('  function read('),js.indexOf('  // A short ring')),context);
 const page = context.read({offset:-5,budget:5});
 assert.equal(page.from,0);
 assert.equal(page.next,1);
 const swift = await readFile(new URL('../native/ios-app/Poki/Browser/WebTools.swift', import.meta.url), 'utf8');
 const start = swift.indexOf('        let total = read["total"]');
 const footer = swift.slice(start,swift.indexOf('        if let banner',start));
 assert.ok(start > 0);
 const program = `import Foundation
 let offset = -5, lines = ["first"]
 for read in [["from":${page.from},"next":1,"total":2],["next":1,"total":2],["from":1,"next":2,"total":3]] as [[String:Any]] {
 var text = ""
 ${footer}
 print(text)
 }`;
 const output = execFileSync('swift',['-'],{input:program,encoding:'utf8'});
 assert.equal(output.match(/lines 1 to 1 of 2/g)?.length,2);
 assert.match(output,/lines 2 to 2 of 3/);
});
