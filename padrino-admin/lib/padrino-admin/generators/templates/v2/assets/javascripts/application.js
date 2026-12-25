/* Admin behaviour. Everything here improves a page that already works as plain links and forms. */
(function () {
  'use strict';
  var root = document.documentElement;
  function all(selector, from) { return Array.prototype.slice.call((from || document).querySelectorAll(selector)); }

  /* Theme: change it without loading the page again, so that nothing typed in a form is lost. */
  document.addEventListener('submit', function (event) {
    var form = event.target;
    var button = event.submitter;
    if (!form.matches('form[data-theme]') || !button) return;
    event.preventDefault();
    var data = new FormData(form);
    data.append(button.name, button.value);
    fetch(form.action, { method: 'POST', body: new URLSearchParams(data), redirect: 'manual' }).then(function (response) {
      if (response.type !== 'opaqueredirect') throw new Error('The theme was refused');
      if (button.value === 'system') root.removeAttribute('data-bs-theme'); else root.setAttribute('data-bs-theme', button.value);
      all('form[data-theme] button').forEach(function (other) {
        other.classList.toggle('active', other.value === button.value);
        other.setAttribute('aria-pressed', String(other.value === button.value));
      });
      closePops();
    }).catch(function () {
      var chosen = document.createElement('input');
      chosen.type = 'hidden';
      chosen.name = button.name;
      chosen.value = button.value;
      form.appendChild(chosen);
      form.submit();
    });
  });

  /* A long menu gets a box to find a page by name. */
  var find = document.querySelector('[data-menu-find]');
  var pages = all('[data-menu-pages] a');
  if (find && pages.length > 12) {
    find.hidden = false;
    find.addEventListener('input', function () {
      var term = find.value.trim().toLowerCase();
      pages.forEach(function (link) {
        link.parentNode.hidden = term !== '' && link.textContent.toLowerCase().indexOf(term) === -1;
      });
    });
  }

  /* Screen readers often skip a message that is there from the start, so it arrives once more, unless someone is on it. */
  setTimeout(function () {
    all('.alert[role="status"]:not(:hover, :focus-within)').forEach(function (message) { message.append.apply(message, Array.prototype.slice.call(message.childNodes)); });
  }, 500);

  /* The state that is shown can be past the edge of a phone. */
  all('.admin-states [aria-current]').forEach(function (link) { link.scrollIntoView({ block: 'nearest', inline: 'nearest' }); });

  /* Filters and account menu: Escape, a click outside or tabbing out closes them, so they never cover what has focus. */
  function closePops(except) {
    return all('details.admin-pop[open]').filter(function (pop) {
      if (pop === except) return false;
      if (pop.contains(document.activeElement)) pop.querySelector('summary').focus();
      pop.open = false;
      return true;
    });
  }
  document.addEventListener('keydown', function (event) { /* first the account menu, then the drawer around it */
    if (event.key === 'Escape' && closePops().length) event.stopPropagation();
  }, true);
  document.addEventListener('click', function (event) { closePops(event.target.closest('details.admin-pop')); });
  /* Not on focusin: Safari doesn't focus a button that is clicked, but what is around it, before the click. */
  document.addEventListener('keyup', function (event) { if (event.key === 'Tab') closePops(document.activeElement.closest('details.admin-pop')); });

  /* Ask before leaving a form with changes since it was last sent. A form that came back with errors isn't saved either. */
  var editForm = document.querySelector('form.admin-form[data-unsaved]');
  var savedValues;
  var formValues;
  if (editForm) {
    formValues = function () {
      var data = new FormData(editForm);
      data.delete('current_password'); /* a password manager can fill it in */
      return new URLSearchParams(data).toString();
    };
    savedValues = editForm.querySelector('.alert-danger') ? null : formValues();
    window.addEventListener('beforeunload', function (event) {
      if (formValues() === savedValues) return;
      event.preventDefault();
      event.returnValue = true; /* for older browsers */
      setTimeout(ready); /* after staying */
    });
  }

  /* After a form that changes something is sent, a second press does nothing for five seconds, and the button shows that it is
     under way. It goes by the time alone: not every browser tells when the page was stopped, the connection was lost, or the
     answer went to another tab or into a file. */
  var waiting = null;
  var spinner = document.createElement('span');
  spinner.className = 'spinner-border spinner-border-sm me-2';
  spinner.setAttribute('aria-hidden', 'true');
  function ready() { clearTimeout(waiting); waiting = null; spinner.remove(); }
  window.addEventListener('submit', function (event) { /* on the window: what others do instead of sending comes first */
    var button = event.submitter;
    if (event.defaultPrevented || ((button && button.formMethod) || event.target.method) !== 'post') return;
    if (waiting) { event.preventDefault(); return; }
    waiting = setTimeout(ready, 5000);
    if (button) button.prepend(spinner);
    if (event.target === editForm) savedValues = formValues();
  });
  window.addEventListener('pageshow', ready); /* back to this page */

  /* Row selection: select all, shift-click for a range, and how many are selected. */
  var selectAll = document.querySelector('[data-select-all]');
  var bulk = document.querySelector('[data-bulk]');
  var status = document.querySelector('[data-bulk-status]');
  var last = null;
  function boxes() { return all('tbody input[name="ids[]"]'); }
  function sync() {
    var list = boxes();
    var count = list.filter(function (box) { return box.checked; }).length;
    if (selectAll) { selectAll.checked = count > 0 && count === list.length; selectAll.indeterminate = count > 0 && count < list.length; }
    if (bulk) bulk.disabled = count === 0;
    if (status) status.textContent = count ? status.getAttribute('data-bulk-status').replace('%{count}', count) : '';
  }
  if (selectAll) {
    selectAll.parentNode.hidden = false;
    selectAll.addEventListener('change', function () { boxes().forEach(function (box) { box.checked = selectAll.checked; }); sync(); });
    document.addEventListener('click', function (event) {
      var list = boxes();
      var index = list.indexOf(event.target);
      if (index === -1) return;
      if (event.shiftKey && last !== null) {
        for (var i = Math.min(index, last); i <= Math.max(index, last); i++) list[i].checked = event.target.checked;
      }
      last = index;
      sync();
    });
    /* On every page view: after Back, the browser can restore the button's state once this script has run,
       and Safari resets the checkboxes just after this event. They have autocomplete="off", since
       the browser would restore them by position, on other records. */
    window.addEventListener('pageshow', function () { sync(); setTimeout(sync); });
  }

  /* From a ticked box to what can be done with it, which is in view: without scrolling the list away. */
  document.addEventListener('click', function (event) {
    var link = event.target.closest('.admin-check a');
    if (!link) return;
    event.preventDefault();
    document.querySelector(link.hash).focus({ preventScroll: true });
  });

  /* Ask before deleting in a dialog, with the form of the page that asks. When it can't be loaded, that page opens. */
  var dialog = document.getElementById('admin-dialog');
  if (dialog && dialog.showModal) {
    var opener;
    var confirmIn = function (address, from) {
      fetch(address, { redirect: 'manual' }).then(function (response) {
        if (!response.ok) throw new Error('The page did not load');
        return response.text();
      }).then(function (html) {
        var question = new DOMParser().parseFromString(html, 'text/html').getElementById('admin-delete');
        if (dialog.open) return;
        dialog.replaceChildren(document.adoptNode(question));
        opener = from;
        dialog.showModal();
      }).catch(function () { window.location.href = address; });
    };
    document.addEventListener('click', function (event) {
      if (event.button !== 0 || event.ctrlKey || event.metaKey || event.shiftKey || event.altKey) return;
      var link = event.target.closest('a[data-delete-dialog]');
      if (link) {
        event.preventDefault();
        confirmIn(link.href, link);
      } else if (event.target === dialog || event.target.closest('#admin-dialog [data-dialog-cancel]')) {
        event.preventDefault();
        dialog.close();
      }
    });
    document.addEventListener('submit', function (event) {
      if (!event.target.matches('form[data-delete-dialog]')) return;
      if (event.submitter && event.submitter.hasAttribute('formmethod')) return; /* not the button that deletes */
      event.preventDefault();
      confirmIn(event.target.action + '?' + new URLSearchParams(new FormData(event.target)), event.submitter);
    });
    /* Safari doesn't focus what is clicked, so it can't go back there by itself. */
    dialog.addEventListener('close', function () { if (opener) opener.focus(); });
    /* Back to this page after deleting must not ask again. */
    window.addEventListener('pagehide', function () { dialog.close(); });
  }
})();
