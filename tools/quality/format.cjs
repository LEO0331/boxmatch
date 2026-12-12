const { execFileSync } = require('node:child_process');
const { resolve } = require('node:path');
const baseline = require('./format-baseline.json');
const root = resolve(__dirname, '../..');
const git = (...args) => execFileSync('git', args, { cwd: root, encoding: 'utf8' }).trim();
const mode = process.argv[2];
if (!['dart', 'js'].includes(mode)) throw new Error('Expected dart or js');
const files = git('ls-files')
  .split('\n')
  .filter((file) =>
    mode === 'dart'
      ? /^(lib|test|patrol_test)\/.*\.dart$/.test(file)
      : /^(server|scripts|tools\/e2e|tools\/firestore|tools\/quality)\/.*\.(js|cjs|mjs)$/.test(file)
  );
const changed = files.filter((file) => baseline[file] !== git('hash-object', file));
console.log(
  'Format gate: ' +
    changed.length +
    ' new/modified files; ' +
    (files.length - changed.length) +
    ' unchanged baseline files.'
);
if (changed.length) {
  const command = mode === 'dart' ? 'dart' : resolve(__dirname, 'node_modules/.bin/prettier');
  const args =
    mode === 'dart'
      ? process.argv.includes('--write')
        ? ['format']
        : ['format', '--output=none', '--set-exit-if-changed']
      : [
          process.argv.includes('--write') ? '--write' : '--check',
          '--single-quote',
          '--trailing-comma',
          'none',
          '--print-width',
          '100'
        ];
  if (mode === 'js' && process.argv.includes('--print')) {
    for (const file of changed) {
      console.log('FORMAT_BEGIN ' + file);
      console.log(
        execFileSync(command, [...args.slice(1), file], { cwd: root, encoding: 'utf8' }).trimEnd()
      );
      console.log('FORMAT_END ' + file);
    }
  } else {
    execFileSync(command, [...args, ...changed], { cwd: root, stdio: 'inherit' });
  }
}
