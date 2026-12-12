const { execFileSync } = require('node:child_process');
const { resolve } = require('node:path');
const root = resolve(__dirname, '../..');
const files = execFileSync('git', ['ls-files'], { cwd: root, encoding: 'utf8' }).trim().split('\n');
for (const file of files.filter((name) =>
  /^(server|scripts|tools)\/.*\.(js|cjs|mjs)$/.test(name)
)) {
  execFileSync(process.execPath, ['--check', file], { cwd: root, stdio: 'inherit' });
}
