const { execFileSync } = require('node:child_process');
const { readFileSync, existsSync } = require('node:fs');
const path = require('node:path');
const parser = require('../../server/node_modules/@babel/parser');
const root = path.resolve(__dirname, '../..');
const files = execFileSync('git', ['ls-files'], { cwd: root, encoding: 'utf8' }).trim().split('\n');
const errors = [];
const graph = new Map();
const relative = (from, spec) => {
  if (!spec.startsWith('.')) return null;
  const candidate = path.posix.normalize(path.posix.join(path.posix.dirname(from), spec));
  return [candidate, candidate + '.js', candidate + '/index.js'].find((p) =>
    existsSync(path.join(root, p))
  );
};
function walk(node, visit) {
  if (!node || typeof node !== 'object') return;
  if (Array.isArray(node)) return node.forEach((value) => walk(value, visit));
  if (node.type) visit(node);
  for (const [key, value] of Object.entries(node)) if (key !== 'loc') walk(value, visit);
}
for (const file of files) {
  if (/^(\.omx\/|playwright-report\/|test-results\/|test_bundle\.dart$)/.test(file))
    errors.push('Generated artifact tracked: ' + file);
  if (/^server\/.*\.js$/.test(file) && !file.startsWith('server/test/')) {
    const ast = parser.parse(readFileSync(path.join(root, file), 'utf8'), {
      sourceType: 'unambiguous'
    });
    const edges = [];
    walk(ast, (node) => {
      const spec =
        node.type === 'CallExpression' &&
        node.callee.name === 'require' &&
        node.arguments[0]?.type === 'StringLiteral'
          ? node.arguments[0].value
          : node.type === 'ImportDeclaration'
            ? node.source.value
            : null;
      if (!spec) return;
      const target = relative(file, spec);
      if (!target) return;
      edges.push(target);
      if (
        file.startsWith('server/observability/') &&
        (target === 'server/index.js' || target.startsWith('server/admin/'))
      )
        errors.push(file + ' -> ' + target);
      if (file.startsWith('server/domain/') && !target.startsWith('server/domain/'))
        errors.push(file + ' -> ' + target);
      if (file.startsWith('server/admin/') && target === 'server/index.js')
        errors.push(file + ' -> ' + target);
    });
    graph.set(file, edges);
  }
  if (/^lib\/features\/[^/]+\/domain\/.*\.dart$/.test(file)) {
    const source = readFileSync(path.join(root, file), 'utf8');
    for (const match of source.matchAll(/\b(?:import|export)\s+['"]([^'"]+)['"]/g)) {
      const spec = match[1];
      const target = spec.startsWith('package:boxmatch/')
        ? 'lib/' + spec.slice(17)
        : relative(file, spec) || spec;
      if (
        /\/data\/|\/presentation\/|^lib\/app\/|^package:(?:cloud_firestore|firebase_|flutter\/)/.test(
          target
        )
      )
        errors.push(file + ' -> ' + target);
    }
  }
}
const publicListing = readFileSync(
  path.join(root, 'lib/features/surplus/domain/listing.dart'),
  'utf8'
);
if (/\b(?:editTokenHash|ownerUid|enterpriseKey)\b/.test(publicListing))
  errors.push('Public listing must not contain private credential fields');
const clientRepository = readFileSync(
  path.join(root, 'lib/features/surplus/data/firestore_surplus_repository.dart'),
  'utf8'
);
if (/\.(?:batch|runTransaction|set|update|delete)\s*\(/.test(clientRepository))
  errors.push('Firestore client repository must not mutate business data');
const active = new Set(),
  done = new Set();
function visit(file) {
  if (active.has(file)) {
    errors.push('Circular backend dependency: ' + file);
    return;
  }
  if (done.has(file) || !graph.has(file)) return;
  active.add(file);
  for (const next of graph.get(file)) visit(next);
  active.delete(file);
  done.add(file);
}
for (const file of graph.keys()) visit(file);
const reachable = new Set();
function mark(file) {
  if (reachable.has(file)) return;
  reachable.add(file);
  for (const next of graph.get(file) || []) mark(next);
}
mark('server/index.js');
for (const file of graph.keys()) {
  // firebaseAdmin is a facade and the business entrypoint imports it.
  if (!reachable.has(file)) errors.push('Unreachable production module: ' + file);
}
if (errors.length) {
  console.error(errors.join('\n'));
  process.exit(1);
}
console.log('Architecture and tracked artifact checks passed');
