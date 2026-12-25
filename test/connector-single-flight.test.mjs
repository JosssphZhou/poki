import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';
import { fileURLToPath } from 'node:url';
const exec = promisify(execFile);
const root = fileURLToPath(new URL('../', import.meta.url));
test('connector-single-flight regression in production Swift', {skip: process.platform !== 'darwin'}, async t => {
 const dir = await mkdtemp(join(tmpdir(), 'poki-connector-single-flight-'));
 t.after(() => rm(dir, {recursive:true, force:true}));
 let source = await readFile(join(root, 'native/ios-app/Poki/Connectors/ConnectorSessions.swift'), 'utf8');
 source = 'import Foundation\n' + source.slice(source.indexOf('actor MCPSessions'),source.indexOf('enum MCPConnectorError')); source = source.replaceAll('private ', ''); // Test-only admission of an already-resolved pending connection.
 await writeFile(join(dir, 'Source.swift'), source);
 const bin = join(dir, 'check');
 await exec('swiftc', ['-parse-as-library', join(dir, 'Source.swift'), join(root, 'test/fixtures/connector-single-flight/Support.swift'), join(root, 'test/fixtures/connector-single-flight/main.swift'), '-o', bin], {timeout:180000});
 const {stdout} = await exec(bin, [dir], {timeout:10000});
 assert.match(stdout, /PASS: connector-single-flight/);
});
