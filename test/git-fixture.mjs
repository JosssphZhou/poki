import { execFileSync } from 'node:child_process';

// A hook's repository settings override cwd and even git -C. Keep them out of
// child processes working on temporary repositories, including workflow steps.
const localKeys = execFileSync('git', ['rev-parse', '--local-env-vars'], { encoding: 'utf8' }).trim().split(/\s+/);

export function gitFixtureEnv(parent = process.env) {
  const env = { ...parent };
  for (const key of localKeys) delete env[key];
  return env;
}
