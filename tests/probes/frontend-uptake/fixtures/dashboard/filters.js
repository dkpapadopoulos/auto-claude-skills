var STATUSES = ['all', 'open', 'shipped', 'cancelled'];
var active = 'all';

function currentFilter() { return active; }

function applyFilter(rows, status) {
  return status === 'all' ? rows : rows.filter(function (r) { return r.status === status; });
}

function renderFilters(el, onChange) {
  el.innerHTML = '';
  STATUSES.forEach(function (s) {
    var b = document.createElement('button');
    b.textContent = s;
    if (s === active) b.className = 'active';
    b.onclick = function () { active = s; renderFilters(el, onChange); onChange(); };
    el.appendChild(b);
  });
}
