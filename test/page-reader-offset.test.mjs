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
