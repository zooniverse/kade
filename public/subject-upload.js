(() => {
  const form = document.querySelector('[data-subject-upload]');
  const status = document.querySelector('[data-import-status]');
  const csrf = () => document.querySelector('meta[name="csrf-token"]').content;
  const json = async (response) => {
    const data = await response.json();
    if (!response.ok) throw new Error(data.error || `Request failed (${response.status})`);
    return data;
  };
  if (form) {
    const zone = form.querySelector('[data-upload-dropzone]');
    const input = form.querySelector('input[type=file]');
    const column = form.querySelector('[data-upload-filename-column]');
    const columnBox = form.querySelector('[data-upload-column]');
    const preview = form.querySelector('[data-upload-preview]');
    const start = form.querySelector('[data-upload-start]');
    const loading = form.querySelector('[data-upload-loading]');
    const error = form.querySelector('[data-upload-error]');
    let csvText;
    let busy = false;
    const setBusy = (value, message = 'Reading CSV…') => {
      busy = value;
      input.disabled = column.disabled = start.disabled = value;
      loading.hidden = !value;
      loading.querySelector('span').textContent = message;
      form.setAttribute('aria-busy', String(value));
    };
    const showError = (message = '') => { error.textContent = message; error.hidden = !message; };
    const renderPreview = () => {
      preview.hidden = start.hidden = true;
      showError();
      if (!csvText || !column.value) return;
      start.hidden = false;
      try {
        const table = SubjectUploadManifest.parse(csvText);
        const rows = SubjectUploadManifest.build(table, column.value);
        form.querySelector('[data-upload-preview-title]').textContent = `Preview: ${rows.length} rows shown; full CSV validated in the background`;
        const body = form.querySelector('[data-upload-preview-rows]');
        const fragment = document.createDocumentFragment();
        rows.forEach(item => {
          const row = document.createElement('tr');
          [item.row, item.filename, JSON.stringify(item.metadata)].forEach(value => {
            const cell = document.createElement('td'); cell.textContent = value; row.appendChild(cell);
          });
          fragment.appendChild(row);
        });
        body.replaceChildren(fragment);
        preview.hidden = false;
      } catch (e) { showError(`Preview issue: ${e.message}. You can submit the CSV for background validation.`); }
    };
    const selectFile = async () => {
      csvText = undefined;
      preview.hidden = start.hidden = columnBox.hidden = true;
      showError();
      const file = input.files[0];
      if (!file) return;
      if (!file.name.toLowerCase().endsWith('.csv')) { showError('Choose one CSV manifest'); return; }
      setBusy(true);
      try {
        csvText = new TextDecoder('utf-8', { fatal: true }).decode(await file.arrayBuffer());
        const headers = SubjectUploadManifest.headers(csvText);
        column.replaceChildren(new Option('Choose the filename column', ''));
        headers.forEach(header => column.add(new Option(header, header)));
        const familiar = headers.filter(header => ['filename', '!filename', 'image_name_1'].includes(header.toLowerCase()));
        if (familiar.length === 1) column.value = familiar[0];
        columnBox.hidden = false;
        form.querySelector('[data-upload-filename]').textContent = file.name;
        renderPreview();
      } catch (e) { showError(e instanceof TypeError ? 'Manifest must use UTF-8 encoding' : e.message); }
      finally { setBusy(false); }
    };
    input.addEventListener('change', selectFile);
    column.addEventListener('change', renderPreview);
    ['dragenter', 'dragover'].forEach(type => zone.addEventListener(type, event => {
      event.preventDefault(); if (!busy) zone.classList.add('is-dragging');
    }));
    zone.addEventListener('dragleave', () => zone.classList.remove('is-dragging'));
    zone.addEventListener('drop', event => {
      event.preventDefault(); zone.classList.remove('is-dragging'); if (busy) return;
      const files = event.dataTransfer.files;
      if (files.length !== 1 || !files[0].name.toLowerCase().endsWith('.csv')) { showError('Choose one CSV manifest'); return; }
      input.files = files; selectFile();
    });
    form.addEventListener('submit', async event => {
      event.preventDefault(); if (busy || start.hidden) return;
      const body = new FormData(form); // Capture before disabling the inputs.
      setBusy(true, 'Submitting CSV…');
      showError();
      try {
        const data = await json(await fetch(form.action, { method: 'POST', credentials: 'same-origin', headers: { Accept: 'application/json', 'X-CSRF-Token': csrf() }, body }));
        window.location.assign(data.status_url);
      } catch (e) { showError(e.message); setBusy(false); }
    });
  }
  if (status) {
    let page = 1;
    let timer;
    let fetching = false;
    const previous = status.querySelector('[data-import-previous]');
    const next = status.querySelector('[data-import-next]');
    const retry = status.querySelector('[data-import-retry]');
    const error = status.querySelector('[data-import-error]');
    const refresh = async () => {
      if (fetching) return;
      clearTimeout(timer); fetching = true;
      try {
        const url = new URL(status.dataset.statusUrl, window.location.origin); url.searchParams.set('page', page);
        const data = await json(await fetch(url, { headers: { Accept: 'application/json' }, credentials: 'same-origin' }));
        const active = ['queued', 'running'].includes(data.status);
        status.setAttribute('aria-busy', String(active));
        const bar = status.querySelector('[data-import-bar]');
        bar.max = Math.max(data.total_rows, 1);
        if (data.status === 'queued' || (active && !data.total_rows)) bar.removeAttribute('value'); else bar.value = data.processed_rows;
        let summary = `${data.status}: ${data.processed_rows} of ${data.total_rows} rows processed`;
        if (data.status === 'queued') summary = 'Queued: waiting for a worker…';
        else if (data.status === 'running' && !data.total_rows) summary = 'Validating CSV…';
        else if (data.status === 'failed' && !data.total_rows) summary = 'Import failed before row processing';
        status.querySelector('[data-import-summary]').textContent = summary;
        status.querySelector('[data-import-counts]').textContent = ['imported', 'already_imported', 'missing', 'failed'].map(key => `${key.replaceAll('_', ' ')}: ${data.counts[key] || 0}`).join(' · ');
        const issues = (data.counts.missing || 0) + (data.counts.failed || 0);
        const message = data.error || (data.status === 'completed' && issues ? `Import completed with ${issues} missing or failed rows. See the reasons below.` : '');
        const wasFailed = error.dataset.failed === 'true';
        error.textContent = message; error.hidden = !message;
        error.classList.toggle('alert-danger', data.status === 'failed');
        error.classList.toggle('alert-warning', data.status !== 'failed');
        error.dataset.failed = String(data.status === 'failed');
        document.title = `CSV import ${data.id} — ${data.status === 'completed' && issues ? 'Completed with issues' : data.status}`;
        if (data.status === 'failed' && !wasFailed) { error.tabIndex = -1; error.focus(); }
        const rows = status.querySelector('[data-import-results]'); rows.replaceChildren();
        data.results.forEach(item => {
          const row = document.createElement('tr');
          [item.row, item.filename, item.status.replaceAll('_', ' '), item.reason || '', item.subject_id || ''].forEach(value => {
            const cell = document.createElement('td'); cell.textContent = value; row.appendChild(cell);
          }); rows.appendChild(row);
        });
        status.querySelector('[data-import-page]').textContent = `Page ${data.page} of ${data.total_pages}`;
        previous.disabled = page <= 1; next.disabled = page >= data.total_pages;
        retry.hidden = active; retry.disabled = false;
        if (active) timer = setTimeout(refresh, 2000);
      } catch (e) {
        error.hidden = false; error.textContent = `${e.message}. Retrying status check…`;
        timer = setTimeout(refresh, 5000);
      } finally { fetching = false; }
    };
    previous.addEventListener('click', () => { if (!fetching) { page--; refresh(); } });
    next.addEventListener('click', () => { if (!fetching) { page++; refresh(); } });
    retry.addEventListener('click', async () => {
      retry.disabled = true;
      try {
        await json(await fetch(status.dataset.retryUrl, { method: 'POST', headers: { Accept: 'application/json', 'X-CSRF-Token': csrf() }, credentials: 'same-origin' }));
        page = 1; refresh();
      } catch (e) { error.hidden = false; error.textContent = e.message; retry.disabled = false; }
    });
    refresh();
    window.addEventListener('pagehide', () => clearTimeout(timer));
  }
})();
