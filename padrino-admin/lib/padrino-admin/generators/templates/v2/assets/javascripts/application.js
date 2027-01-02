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

  /* The menu is a dialog while it is open as a drawer, and Bootstrap then leaves it without a role. */
  var menu = document.getElementById('admin-menu');
  if (menu) menu.addEventListener('hidden.bs.offcanvas', function () { menu.setAttribute('role', 'navigation'); });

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

  /* Ask before leaving a form with something typed that the server hasn't saved. Only the page that comes next can tell that it
     was saved, so sending the form changes nothing here. A form that came back with errors isn't saved either. */
  var editForm = document.querySelector('form.admin-form[data-unsaved]');
  var sending = null; /* the form whose answer comes next */
  if (editForm) {
    var values = function (form) {
      var data = new FormData(form);
      data.delete('current_password'); /* a password manager can fill it in */
      var list = [];
      data.forEach(function (value, name) { list.push([name, typeof value === 'string' ? value : value.name]); }); /* of a file */
      return JSON.stringify(list);
    };
    editForm.querySelectorAll('input[type="time"]').forEach(function (field) { /* as Chrome writes it when it restores the field */
      field.setAttribute('value', field.defaultValue.replace(/(:00)?\.000$/, ''));
    });
    /* As it came: after Back, the browser has put what was typed in its fields, of which some can be outside of it. */
    var fresh = document.createElement('form');
    Array.prototype.forEach.call(editForm.elements, function (field) { if (!field.matches('fieldset, :disabled')) fresh.appendChild(field.cloneNode(true)); });
    HTMLFormElement.prototype.reset.call(fresh); /* a button can be named reset */
    var came = new FormData(fresh);
    var sent = JSON.parse(editForm.getAttribute('data-sent')); /* on the answer to a save the fields that it called changed, false on a page that was opened */
    var again = sent || [];
    var saved = again.length ? null : values(fresh);
    /* The form says which fields somebody changed, for admin_save: a saved record keeps the rest, such as what a field can't
       show, and what somebody else saved since. One that was changed and put back counts: after Back, the record can have the
       change already. So does one with hidden inputs alone, whose value is the page's own, and on the answer to a save, such
       as one with an error, what that one named. Without the list, admin_save takes every field. */
    var touched = {};
    var fieldOf = function (name) { return (/^[^[]+\[[^\]]*\]/.exec(name) || [])[0]; }; /* post[tags] for each post[tags][] */
    ['input', 'change'].forEach(function (type) {
      document.addEventListener(type, function (event) { if (event.target.form === editForm) touched[fieldOf(event.target.name)] = true; }, true);
    });
    var parts = function (data) {
      var found = {};
      data.forEach(function (value, name) {
        var field = fieldOf(name);
        if (field) (found[field] = found[field] || []).push([name, typeof value === 'string' ? value : value.name]);
      });
      return found;
    };
    var changed = function (data) {
      var shown = Array.prototype.filter.call(editForm.elements, function (field) { return field.type !== 'hidden'; }).map(function (field) { return fieldOf(field.name); });
      var before = parts(came);
      var now = parts(data);
      return Object.keys(now).filter(function (field) {
        return touched[field] || again.indexOf(field) !== -1 || shown.indexOf(field) === -1 || JSON.stringify(now[field]) !== JSON.stringify(before[field]);
      });
    };
    editForm.addEventListener('formdata', function (event) {
      if (sending === editForm && sent !== null) event.formData.append('changed_fields', JSON.stringify(changed(event.formData)));
    });
    /* After Back or a reload a browser restores fields as they were, each one others, and also those that nobody changed:
       over what was saved since. So the page notes which were changed as it is left, and puts the others back. The answer to
       a save has no note: a new state would make its reload a request without the form. */
    if (sent === false) {
      var visit = (history.state && history.state.adminForm) || 'admin-form-' + Date.now() + Math.random();
      var mark = function () { history.replaceState(Object.assign({}, history.state, { adminForm: visit }), ''); };
      mark();
      window.addEventListener('hashchange', mark); /* a link within the page, such as the one to its content, is an entry of its own */
      window.addEventListener('pagehide', function () {
        try { sessionStorage.setItem(visit, JSON.stringify(changed(new FormData(editForm)))); } catch (error) { /* full, or not allowed */ }
      });
      window.addEventListener('pageshow', function () {
        var kept = null;
        try { kept = JSON.parse(sessionStorage.getItem(visit)); } catch (error) { /* not allowed */ }
        if (!kept) return;
        /* A reload throws away what was typed, but in Firefox: there it still differs from what the server sent. */
        if (performance.getEntriesByType('navigation')[0].type === 'back_forward') kept.forEach(function (name) { touched[name] = true; });
        Array.prototype.forEach.call(editForm.elements, function (field) {
          var name = fieldOf(field.name || '');
          if (!name || touched[name] || kept.indexOf(name) !== -1) return; /* the note can't have a field of another name */
          if (field.matches('[type="checkbox"], [type="radio"]')) field.checked = field.defaultChecked;
          else if (field.matches('select')) Array.prototype.forEach.call(field.options, function (option) { option.selected = option.defaultSelected; });
          else if (field.matches('input:not([type="file"]), textarea')) field.value = field.defaultValue;
        });
      });
    }
    window.addEventListener('beforeunload', function (event) {
      var form = sending;
      sending = null;
      if (form === editForm || values(editForm) === saved) return;
      event.preventDefault();
      event.returnValue = true; /* for older browsers */
      if (form) setTimeout(function () { ready(form); }); /* after staying */
    });
  }

  /* A form that changes something isn't sent again while its answer can still come, and its button shows that it is under way.
     It goes by the time alone: not every browser tells when the page was stopped, the connection was lost, or the answer went
     to another tab or into a file. What adds a record waits a minute, as servers and proxies seldom take longer and a second
     press would add another; the rest five seconds, as sending it again changes nothing more. */
  var waits = new Map();
  function ready(form) {
    var wait = waits.get(form);
    if (!wait) return;
    clearTimeout(wait.timer);
    wait.spinner.remove();
    waits.delete(form);
  }
  window.addEventListener('submit', function (event) { /* on the window: what others do instead of sending comes first */
    var form = event.target;
    var button = event.submitter;
    if (event.defaultPrevented || ((button && button.formMethod) || form.method) !== 'post') return;
    if (waits.has(form)) { event.preventDefault(); return; }
    var spinner = document.createElement('span');
    spinner.className = 'spinner-border spinner-border-sm me-2';
    spinner.setAttribute('aria-hidden', 'true');
    if (button) button.prepend(spinner);
    var adds = form === editForm && !form.querySelector('[name="_method"]');
    waits.set(form, { spinner: spinner, timer: setTimeout(function () { ready(form); }, adds ? 60000 : 5000) });
    sending = form;
    setTimeout(function () { if (sending === form) sending = null; }, 1000); /* its answer went to another tab */
  });
  window.addEventListener('pageshow', function () { waits.forEach(function (wait, form) { ready(form); }); }); /* back to this page */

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
