// Check static Swift literals too, including operations outside the command-line test targets.
// Interpolated catalog and library selections are validated by the compiled query exporters.
const fs = require('node:fs');
const path = require('node:path');
const root = path.resolve(__dirname, '..');
const { buildClientSchema, parse, validate } = require(path.join(root, 'build/catalog-schema-tools/node_modules/graphql'));
const source = JSON.parse(fs.readFileSync(path.join(root, 'build/hardcover-schema.json'), 'utf8'));
const schema = buildClientSchema(source.data ?? source);

const files = ['HardcoverService+Reviews.swift', 'HardcoverService+WantToRead.swift', 'ReleaseCountdownWidget.swift',
               'ReleaseSelectionIntent.swift', 'WantToReadView.swift'];
for (const folder of ['Hardcover Reading Widget', 'ReadingProgressWidget']) {
  for (const name of fs.readdirSync(path.join(root, folder))) {
    if (name.endsWith('.swift')) files.push(path.join(folder, name));
  }
}

let checked = 0;
let failed = 0;
for (const file of files) {
  const contents = fs.readFileSync(path.join(root, file), 'utf8');
  // Only match unescaped, static operation literals. Skip strings containing JSON envelopes.
  const literals = /"""([\s\S]*?)"""|(?<!\\)"((?:query |mutation |\{ [A-Za-z])[^"\n]*)"/g;
  for (const match of contents.matchAll(literals)) {
    const text = (match[1] ?? match[2]).trim();
    if (!/^(?:(?:query|mutation)\s+(?:[A-Za-z_]+\s*)?[({]|\{\s*[A-Za-z])/.test(text) || text.includes('\\(')) continue;
    const line = contents.slice(0, match.index).split('\n').length;
    try {
      const errors = validate(schema, parse(text));
      if (errors.length) throw new Error(errors.map(e => e.message).join(' '));
      checked++;
    } catch (error) {
      console.error(`${file}:${line} ${error.message}`);
      failed++;
    }
  }
}
if (!checked || failed) process.exit(1);
console.log(`Validated ${checked} static GraphQL literals from ${files.length} Swift source files.`);
