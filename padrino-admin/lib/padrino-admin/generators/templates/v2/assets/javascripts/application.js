/* Padrino Admin UI 2 — progressive enhancement (plain JS, no dependencies).
 * Works cleanly without JS: every delete and bulk-delete is a real HTML form.
 */
(function () {
  'use strict';

  /* Mark JS-enhanced mode (also covers strict CSP where the inline head script is blocked). */
  document.documentElement.classList.add('admin-js');

  /* Apply data-bs-theme on load and keep it synchronized when OS color scheme changes live. */
  if (window.matchMedia) {
    var media = window.matchMedia('(prefers-color-scheme: dark)');
    var applyTheme = function (e) {
      document.documentElement.setAttribute('data-bs-theme', e.matches ? 'dark' : 'light');
    };
    applyTheme(media);
    if (media.addEventListener) {
      media.addEventListener('change', applyTheme);
    }
  }

  /* Fallback for dismissible flash alerts if Bootstrap JS is unavailable. */
  document.addEventListener('click', function (event) {
    var btn = event.target.closest('[data-bs-dismiss="alert"]');
    if (!btn || (window.bootstrap && window.bootstrap.Alert)) return;
    var alertEl = btn.closest('.alert');
    if (alertEl) alertEl.remove();
  });

  /* Select-all checkbox and bulk-delete toolbar state. */
  var selectAll = document.getElementById('select-all-rows');
  var bulkBtn = document.getElementById('bulk-delete-submit');
  var bulkCount = document.getElementById('bulk-delete-count');

  function rowCheckboxes() {
    return Array.prototype.slice.call(document.querySelectorAll('.admin-row-checkbox'));
  }

  function syncSelection() {
    var boxes = rowCheckboxes();
    var checked = boxes.filter(function (cb) { return cb.checked; }).length;
    if (selectAll) {
      selectAll.checked = boxes.length > 0 && checked === boxes.length;
      selectAll.indeterminate = checked > 0 && checked < boxes.length;
    }
    if (bulkBtn) {
      bulkBtn.disabled = checked === 0;
    }
    if (bulkCount) {
      bulkCount.textContent = checked > 0 ? '(' + checked + ')' : '';
    }
  }

  if (selectAll) {
    selectAll.addEventListener('change', function () {
      var target = selectAll.checked;
      rowCheckboxes().forEach(function (cb) { cb.checked = target; });
      syncSelection();
    });
  }

  document.addEventListener('change', function (event) {
    if (event.target && event.target.classList && event.target.classList.contains('admin-row-checkbox')) {
      syncSelection();
    }
  });

  /* On every page view: after Back, the browser can restore the button's state once this script has run,
     and Safari resets the checkboxes just after this event. They have autocomplete="off", since
     the browser would restore them by position, on other records. */
  if (selectAll || bulkBtn) {
    window.addEventListener('pageshow', function () {
      syncSelection();
      setTimeout(syncSelection);
    });
  }

  /* Native <dialog> confirmation for delete and bulk-delete forms. */
  var dialog = document.getElementById('admin-confirm-dialog');
  if (dialog && typeof dialog.showModal === 'function') {
    var dialogTitle = dialog.querySelector('[data-dialog-title]');
    var dialogMessage = dialog.querySelector('[data-dialog-message]');
    var cancelBtn = dialog.querySelector('[data-dialog-cancel]');
    var confirmBtn = dialog.querySelector('[data-dialog-confirm]');
    var pendingForm = null;
    var lastFocused = null;

    var closeAndRestore = function () {
      pendingForm = null;
      if (dialog.open) dialog.close();
      if (lastFocused && typeof lastFocused.focus === 'function') {
        lastFocused.focus();
      }
      lastFocused = null;
    };

    document.addEventListener('submit', function (event) {
      var form = event.target;
      if (!form || !form.matches || !form.matches('form[data-confirm]')) return;
      if (form.dataset.confirmed === 'true') {
        delete form.dataset.confirmed;
        return;
      }
      if (form.dataset.confirmBulk === 'true') {
        var count = rowCheckboxes().filter(function (cb) { return cb.checked; }).length;
        if (count === 0) return;
      }
      event.preventDefault();
      pendingForm = form;
      lastFocused = document.activeElement;
      if (dialogTitle) {
        dialogTitle.textContent = form.dataset.confirmTitle || dialogTitle.dataset.defaultTitle || '';
      }
      if (dialogMessage) {
        dialogMessage.textContent = form.dataset.confirm || '';
      }
      dialog.showModal();
      if (cancelBtn) cancelBtn.focus();
    });

    if (cancelBtn) {
      cancelBtn.addEventListener('click', closeAndRestore);
    }

    dialog.addEventListener('cancel', function (event) {
      event.preventDefault();
      closeAndRestore();
    });

    dialog.addEventListener('click', function (event) {
      if (event.target === dialog) closeAndRestore();
    });

    if (confirmBtn) {
      confirmBtn.addEventListener('click', function () {
        var form = pendingForm;
        pendingForm = null;
        if (dialog.open) dialog.close();
        if (!form) return;
        if (typeof form.requestSubmit === 'function') {
          form.dataset.confirmed = 'true';
          form.requestSubmit();
        } else {
          form.submit();
        }
      });
    }
  }
})();
