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

test('late connector tool lists cannot replace a newer refresh', { skip: process.platform !== 'darwin' }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-refresh-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const source = await readFile(join(root, 'native/ios-app/Poki/Connectors/ConnectorSessions.swift'), 'utf8');
  const start = source.includes('private final class Refresh:') ? 'private final class Refresh:' : 'func refresh(';
  const methods = source.slice(source.indexOf('    private var clients:'), source.indexOf('    /// The account'))
    + source.slice(source.indexOf(start), source.indexOf('    func call('))
    + source.slice(source.indexOf('    func close('), source.indexOf('    nonisolated static var metadata'));
  const fixture = await readFile(join(root, 'test/fixtures/connector-refresh/Check.swift'), 'utf8');
  const file = join(dir, 'Check.swift');
  await writeFile(file, fixture.replace('// SESSION_METHODS', () => methods));
  const bin = join(dir, 'check');
  await exec('swiftc', ['-parse-as-library', file, '-o', bin], { timeout: 90000 });
  const { stdout } = await exec(bin, { timeout: 10000 });
  assert.equal(stdout.trim(), 'success: current\nfailure: current\nclosed: empty\noverlap: current\nlatestFailure: failed');
});
