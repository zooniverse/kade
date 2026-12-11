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
  const build = (table, columns) => {
    columns = Array.isArray(columns) ? columns : [columns];
    if (!columns.length || columns.some(column => !table.headers.includes(column))) throw new Error('Choose the filename columns');
    columns = table.headers.filter(header => columns.includes(header));
    return table.metadata.map((metadata, index) => {
      const filenames = [...new Set(columns.map(column => metadata[column]))];
      filenames.forEach(filename => {
        if (!filename || ['.', '..'].includes(filename) || /[/\\\x00-\x1f\x7f]/.test(filename)) {
          throw new Error(`CSV row ${index + 2}: filename must be a basename without a folder path`);
        }
      });
      return { row: index + 2, filename: filenames[0], filenames, metadata };
    });
  };
  globalThis.SubjectUploadManifest = { headers, parse, build };
})();
