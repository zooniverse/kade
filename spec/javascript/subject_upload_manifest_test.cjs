const { test } = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const vm = require('node:vm');
const Papa = require('../../public/vendor/papaparse-5.4.1.min.js');
const sandbox = { Papa };
vm.runInNewContext(fs.readFileSync('public/subject-upload-manifest.js', 'utf8'), sandbox);
const parse = csv => sandbox.SubjectUploadManifest.parse(csv);
const build = (csv, column = 'Image') => JSON.parse(JSON.stringify(sandbox.SubjectUploadManifest.build(parse(csv), column)));

test('preserves quoted multiline metadata, private headings, BOM and leading zeros', () => {
  assert.deepEqual(build('\uFEFF%Image,#id,!note\r\ncat.jpg,001,"a,b\nnext"\r\n')[0],
    { row: 2, filename: 'cat.jpg', metadata: { Image: 'cat.jpg', '#id': '001', '!note': 'a,b\nnext' } });
});
test('selects any filename column without attached images', () => {
  assert.equal(build('note,image_name_1\nvalue,cat.jpg\n', 'image_name_1')[0].filename, 'cat.jpg');
  assert.throws(() => build('note,image_name_1\nvalue,cat.jpg\n'), /Choose the filename column/);
});
test('previews all rows and leaves duplicate-metadata validation to the worker', () => {
  const csv = 'Image\n' + Array.from({ length: 3000 }, (_, i) => `cat-${i}.jpg`).join('\n');
  const rows = build(csv);
  assert.equal(rows.length, 3000);
  assert.equal(rows[2999].filename, 'cat-2999.jpg');
  assert.equal(build('Image,#id\ncat.jpg,001\ncat.jpg,001\n').length, 2);
  assert.equal(build('Image,#id\ncat.jpg,001\ncat.jpg,002\n').length, 2);
});
test('reports malformed CSV, heading collisions and invalid filenames immediately', () => {
  assert.throws(() => build('Image\n"cat.jpg'), /Invalid CSV/);
  assert.throws(() => build('%Image,Image\ncat.jpg,x\n'), /headings/);
  assert.deepEqual(build('Image,id\ncat.jpg\n')[0].metadata, { Image: 'cat.jpg', id: '' });
  assert.throws(() => build('Image\ncat.jpg\n\n'), /basename/);
});
test('rejects paths and URLs and preserves object-like metadata headings', () => {
  assert.throws(() => build('Image\nfolder/cat.jpg\n'), /basename/);
  assert.throws(() => build('Image\nhttps://host/cat.jpg\n'), /basename/);
  const metadata = build('Image,__proto__\ncat.jpg,original\n')[0].metadata;
  assert.equal(Object.hasOwn(metadata, '__proto__'), true);
  assert.equal(metadata.__proto__, 'original');
});

test('reads headings independently and previews rows beyond the former limit', () => {
  const invalid = 'Image,#id\ncat.jpg,001\nbad.jpg\n';
  assert.deepEqual(Array.from(sandbox.SubjectUploadManifest.headers(invalid)), ['Image', '#id']);
  assert.equal(parse(invalid).metadata.length, 2);
  const csv = 'Image\n' + Array.from({ length: 150 }, (_, i) => `cat-${i}.jpg\n`).join('');
  const table = sandbox.SubjectUploadManifest.parse(csv);
  assert.equal(table.metadata.length, 150);
  assert.equal(table.metadata[149].Image, 'cat-149.jpg');
  assert.throws(() => build(csv + 'folder/bad.jpg\n'), /CSV row 152:.*basename/);
});
