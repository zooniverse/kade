/* Browser-only preview. The server validates the original CSV again. */
(() => {
  const cleanHeaders = values => {
    const headers = (values || []).map(value => value.trim().replace(/^%/, ''));
    if (!headers.length || headers.some(header => !header) || new Set(headers).size !== headers.length) {
      throw new Error('Manifest headings must be nonempty and unique after cleanup');
    }
    return headers;
  };
  const headers = csv => cleanHeaders(Papa.parse(csv.replace(/^\uFEFF/, ''), { delimiter: ',', preview: 1 }).data[0]);
  const parse = csv => {
    const parsed = Papa.parse(csv.replace(/^\uFEFF/, ''), { delimiter: ',', dynamicTyping: false, skipEmptyLines: false });
    if (parsed.errors.length) throw new Error(`Invalid CSV: ${parsed.errors[0].message}`);
    const rows = parsed.data;
    if (/[\r\n]$/.test(csv)) rows.pop();
    const headers = cleanHeaders(rows.shift());
    if (!rows.length) throw new Error('Manifest must contain at least one subject row');
    const metadata = rows.map(row => Object.fromEntries(
      headers.map((header, i) => [header, (row[i] || '').trim()])
    ));
    return { headers, metadata };
  };
  const build = (table, column) => {
    if (!table.headers.includes(column)) throw new Error('Choose the filename column');
    return table.metadata.map((metadata, index) => {
      const filename = metadata[column];
      if (!filename || ['.', '..'].includes(filename) || /[/\\\x00-\x1f\x7f]/.test(filename)) {
        throw new Error(`CSV row ${index + 2}: filename must be a basename without a folder path`);
      }
      return { row: index + 2, filename, metadata };
    });
  };
  globalThis.SubjectUploadManifest = { headers, parse, build };
})();
