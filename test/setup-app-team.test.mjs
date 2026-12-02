// Which Developer ID teams the installer trusts for Poki Setup. Poki Setup 0.2.2 and earlier are signed by
// team Q64ZL36CJN, 0.2.3 and later by ANVS3UQK9W; the installer has to accept both, and nothing else.
//
// The first two tests run everywhere. The rest run verifyApp for real (codesign and spctl), so they need a
// Mac; the signed disk images are too large and too private to keep in the repository, so point the
// environment at them:
//   POKI_TEST_SETUP_DMG_NEW=<PokiSetup-0.2.3-*-macos.dmg>   signed by ANVS3UQK9W
//   POKI_TEST_SETUP_DMG_OLD=<PokiSetup-0.2.2-661-macos.dmg> signed by Q64ZL36CJN (a release asset)
//   POKI_TEST_OTHER_TEAM_APP=<a notarized .app from any other Developer ID team>   (optional)
//   POKI_TEST_SETUP_APP_NEW=<an installed Poki Setup.app signed by ANVS3UQK9W>
import assert from 'node:assert/strict';
import childProcess, { execFile } from 'node:child_process';
import { cp, mkdir, mkdtemp, rm, writeFile } from 'node:fs/promises';
import { syncBuiltinESMExports } from 'node:module';
import { tmpdir } from 'node:os';
import { join } from 'node:path';
import test from 'node:test';
import { promisify } from 'node:util';
import * as installer from '../src/install/setup-app.mjs';

const exec = promisify(execFile);
const mac = process.platform === 'darwin';

test('recognizes the current and previous teams by their Apple certificate requirements', async () => {
  for (const team of ['ANVS3UQK9W', 'Q64ZL36CJN']) {
    const accepted = `anchor apple generic and certificate leaf[subject.OU] = "${team}"`;
    assert.equal(await installer.pokiTeamOf(requirement => requirement === accepted), team);
  }
});

test('returns no team when every signing requirement fails', async () => {
  assert.equal(await installer.pokiTeamOf(async () => false), null);
});

test('verifyApp follows the requirement exit status despite contrary diagnostics', async () => {
  let exitCode;
  let diagnostic;
  async function run(command, args) {
    assert.equal(args.at(-1), 'candidate.fixture');
    if (command === 'spctl') return { stderr: 'accepted\nsource=Notarized Developer ID' };
    assert.equal(command, 'codesign');
    assert.ok(args.includes('--verify') && args.includes('-R'));
    if (exitCode) throw Object.assign(new Error('fixture exit 3'), { code: exitCode, stderr: diagnostic });
    return { stderr: diagnostic };
  }

  // Capture the process double in an isolated import, then restore the platform binding.
  const original = childProcess.execFile;
  let fixture;
  try {
    childProcess.execFile = Object.assign(() => assert.fail('expected promisified execFile'), {
      [promisify.custom]: run,
    });
    syncBuiltinESMExports();
    fixture = await import('../src/install/setup-app.mjs?controlled-signing-status');
  } finally {
    childProcess.execFile = original;
    syncBuiltinESMExports();
  }

  for (diagnostic of ['signature requirement satisfied', 'signature requirement failed']) {
    exitCode = 3;
    await assert.rejects(fixture.verifyApp('candidate.fixture'),
      error => error.code === 'setup_signature_invalid' && /not signed by team/.test(error.message));
    exitCode = 0;
    assert.equal(await fixture.verifyApp('candidate.fixture'), 'ANVS3UQK9W');
  }
});

async function withMounted(dmg, run) {
  const mount = await mkdtemp(join(tmpdir(), 'poki-team-test-'));
  await exec('hdiutil', ['attach', '-nobrowse', '-readonly', '-noautoopen', '-mountpoint', mount, dmg]);
  try { return await run(join(mount, 'Poki Setup.app')); }
  finally { await exec('hdiutil', ['detach', mount, '-quiet']).catch(() => exec('hdiutil', ['detach', mount, '-force', '-quiet'])); await rm(mount, { recursive: true, force: true }); }
}

const newDmg = process.env.POKI_TEST_SETUP_DMG_NEW;
const oldDmg = process.env.POKI_TEST_SETUP_DMG_OLD;
const otherApp = process.env.POKI_TEST_OTHER_TEAM_APP;
const newApp = process.env.POKI_TEST_SETUP_APP_NEW;

test('verifyApp identifies the signed release when codesign emits no diagnostics', {
  skip: !mac ? 'needs macOS' : !newApp ? 'POKI_TEST_SETUP_APP_NEW is not set' : false,
}, async t => {
  const bin = await mkdtemp(join(tmpdir(), 'poki-quiet-codesign-'));
  t.after(() => rm(bin, { recursive: true, force: true }));
  await writeFile(join(bin, 'codesign'), '#!/bin/sh\nexec /usr/bin/codesign "$@" 2>/dev/null\n', { mode: 0o755 });
  const moduleUrl = new URL('../src/install/setup-app.mjs', import.meta.url);
  const { stdout } = await exec(process.execPath, ['--input-type=module', '-e',
    'const { verifyApp } = await import(process.argv[1]); console.log(await verifyApp(process.argv[2]));',
    moduleUrl.href, newApp,
  ], { env: { ...process.env, PATH: `${bin}:${process.env.PATH}` } });
  assert.equal(stdout.trim(), 'ANVS3UQK9W');
});

test('verifyApp accepts Poki Setup signed by the new team (ANVS3UQK9W)', { skip: !mac ? 'needs macOS' : !newDmg ? 'POKI_TEST_SETUP_DMG_NEW is not set' : false }, async () => {
  await withMounted(newDmg, installer.verifyApp);
});

test('verifyApp still accepts the published Poki Setup 0.2.2 (Q64ZL36CJN)', { skip: !mac ? 'needs macOS' : !oldDmg ? 'POKI_TEST_SETUP_DMG_OLD is not set' : false }, async () => {
  await withMounted(oldDmg, installer.verifyApp);
});

test('verifyApp rejects a notarized app from another team', { skip: !mac ? 'needs macOS' : !otherApp ? 'POKI_TEST_OTHER_TEAM_APP is not set' : false }, async () => {
  await assert.rejects(installer.verifyApp(otherApp), error => error.code === 'setup_signature_invalid' && /not signed by team ANVS3UQK9W or Q64ZL36CJN/.test(error.message));
});

test('verifyApp rejects an app that has no team at all', { skip: mac ? false : 'needs macOS' }, async () => {
  const dir = await mkdtemp(join(tmpdir(), 'poki-team-test-'));
  try {
    const app = join(dir, 'Poki Setup.app');
    await mkdir(join(app, 'Contents/MacOS'), { recursive: true });
    await cp('/usr/bin/true', join(app, 'Contents/MacOS/PokiSetup'));
    await writeFile(join(app, 'Contents/Info.plist'), '<?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleExecutable</key><string>PokiSetup</string><key>CFBundleIdentifier</key><string>test.poki.setup</string></dict></plist>');
    await exec('codesign', ['--force', '-s', '-', app]);
    await assert.rejects(installer.verifyApp(app), error => error.code === 'setup_signature_invalid' && /not signed by team/.test(error.message));
  } finally { await rm(dir, { recursive: true, force: true }); }
});
