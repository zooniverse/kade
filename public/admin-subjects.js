(() => {
  const form = document.querySelector('[data-subject-deletion]');
  if (!form) return;

  const checkboxes = Array.from(form.querySelectorAll('[data-subject-selection]'));
  const selectAll = form.querySelector('[data-subject-select-all]');
  const button = form.querySelector('[data-subject-delete]');
  const selectedCount = () => checkboxes.filter(checkbox => checkbox.checked).length;
  const update = () => {
    const count = selectedCount();
    button.disabled = count === 0;
    button.textContent = `Delete selected (${count})`;
    selectAll.disabled = checkboxes.length === 0;
    selectAll.checked = count > 0 && count === checkboxes.length;
    selectAll.indeterminate = count > 0 && count < checkboxes.length;
  };

  selectAll.addEventListener('change', () => {
    checkboxes.forEach(checkbox => { checkbox.checked = selectAll.checked; });
    update();
  });
  checkboxes.forEach(checkbox => checkbox.addEventListener('change', update));
  form.addEventListener('submit', event => {
    const count = selectedCount();
    if (!count || !window.confirm(`Delete ${count} selected Subjects and their reductions and predictions from KaDE?`)) {
      event.preventDefault();
    }
  });
  update();
})();
