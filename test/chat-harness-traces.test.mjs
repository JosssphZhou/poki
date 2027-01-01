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

test('incomplete chat traces fail XCTest before indexing', { skip: process.platform !== 'darwin' }, async t => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-chat-traces-'));
  t.after(() => rm(dir, { recursive: true, force: true }));
  const source = await readFile(join(root, 'native/ios-app/PokiTests/ChatHarnessTests.swift'), 'utf8');
  const sites = [
    ['EachTaskTellsTheModelWhatMemoryHolds', 'requests', 5],
    ['OwnerBackupFileImportWaitsForManualContinuation', 'restored.entries', 3],
    ['ATaskFromVoiceCannotAsk', 'requests', 8],
    ['DirectEngineWidensResultCardSchemaWhenSwitchingAppsMidTask', 'requests', 3],
    ['ScreenshotIDStrippedForNonCardTasksAndKeptAfterWideningToCardApp', 'server.requests', 3],
    ['ResultCardSchemaIsGatedPerTaskAndWidensForObservedApps', 'widenServer.requests', 3],
    ['ChineseAppTaskOffersMatchingSkillInPromptAndOmitsUnrelatedSkills', 'server.requests', 3],
    ['ChineseAppTaskOffersMatchingSkillInPromptAndOmitsUnrelatedSkills', 'server.requests', 7],
    ['InAppChatOmitsExternalFinishGuidanceAndSkipsScreenReadOnEmptyFinish', 'counts', 5],
  ];
  const cases = sites.flatMap(([name, path, expected], i) => {
    const body = source.split(`func test${name}()`)[1]?.split('\n    }')[0];
    assert.ok(body, name);
    // Include the original non-fatal assertions as well as their guarded replacements.
    const checks = body.split('\n').filter(line =>
      line.includes(`${path}.count`) && /^(guard |XCTAssert)/.test(line.trim()) &&
      new RegExp(`count(?: [>=]= |, )${expected}\\b`).test(line)).join('\n');
    const [variable, member] = path.split('.');
    return [0, expected - 1, expected].map(count => `
      func testSite${i}_${count}() {
        let ${variable} = ${member ? `Trace(${member}: Array(0..<${count}))` : `Array(0..<${count})`}
        ${checks}
        // Stand in for the first subscript without risking an array trap.
        print("INDEX ${i} ${count}")
      }`);
  });
  const main = join(dir, 'main.swift');
  await writeFile(main, `import XCTest
    struct Trace { var entries: [Int] = []; var requests: [Int] = [] }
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
  sites.forEach(([name, , expected], i) => {
    for (const count of [0, expected - 1, expected]) {
      const result = results.find(line => line.includes(`testSite${i}_${count}]`));
      assert.equal(stdout.includes(`INDEX ${i} ${count}\n`), count === expected, name);
      assert.equal(result?.split(' ').at(-1), count === expected ? '0' : '1', result ?? results[0]);
    }
  });
});
