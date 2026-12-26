import test from 'node:test';
import assert from 'node:assert/strict';
import { execFile } from 'node:child_process';
import { promisify } from 'node:util';
import { mkdtemp, readFile, writeFile, rm } from 'node:fs/promises';
import { join } from 'node:path';
import { tmpdir } from 'node:os';

const exec = promisify(execFile);

test('voice action count failures stop before the first subscript', { skip: process.platform !== 'darwin' }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-voice-traces-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const source = await readFile(new URL('../native/ios-app/PokiTests/FastVoiceActionsTests.swift', import.meta.url), 'utf8');
  const sites = {
    recordedCalls: 1, dispatchedTools: 4, doCalls: 1, fastArgs: 1, normalizedDoArgs: 1,
    lookArgs: 1, tapTypeDoArgs: 4, voiceDoArgs: 4, labelChangeDoArgs: 3,
  };
  const cases = [];
  for (const [name, expected] of Object.entries(sites)) {
    const index = source.indexOf(name + '[');
    assert.ok(index > 0, name);
    const body = source.slice(source.lastIndexOf('func test', index), index);
    const check = body.split('\n').filter(line =>
      line.trimStart().startsWith('guard ' + name + '.count ') ||
      line.trimStart().startsWith('XCTAssertEqual(' + name + '.count,')).join('\n');
    // Missing guards fall through to the marker, never an unsafe array read.
    for (const count of new Set([0, expected - 1, expected])) {
      cases.push(`
        func test_${name}_${count}() {
          let ${name} = Array(0..<${count})
          ${check}
          print("INDEX ${name} ${count}")
        }`);
    }
  }
  const main = join(dir, 'main.swift');
  await writeFile(main, `import XCTest
    final class Checks: XCTestCase { ${cases.join('\n')} }
    let suite = XCTestSuite(forTestCaseClass: Checks.self)
    for test in suite.tests {
      test.run()
      print("RESULT", test.name, test.testRun!.failureCount)
    }`);
  const { stdout: platform } = await exec('xcrun', ['--sdk', 'macosx', '--show-sdk-platform-path']);
  const lib = join(platform.trim(), 'Developer/usr/lib');
  const frameworks = join(platform.trim(), 'Developer/Library/Frameworks');
  const bin = join(dir, 'checks');
  await exec('xcrun', ['--sdk', 'macosx', 'swiftc', '-I', lib, '-L', lib, '-F', frameworks,
    '-Xlinker', '-rpath', '-Xlinker', frameworks, main, '-o', bin]);
  const { stdout } = await exec(bin, [], { env: { ...process.env, DYLD_LIBRARY_PATH: lib } });
  const results = stdout.split('\n').filter(line => line.startsWith('RESULT '));
  assert.equal(results.length, cases.length);
  for (const [name, expected] of Object.entries(sites)) {
    for (const count of new Set([0, expected - 1, expected])) {
      const result = results.find(line => line.includes(`test_${name}_${count}]`));
      assert.equal(stdout.includes(`INDEX ${name} ${count}\n`), count === expected, name);
      assert.equal(result?.split(' ').at(-1), count === expected ? '0' : '1', result ?? name);
    }
  }
});
