var COLUMNS = ['id', 'customer', 'status', 'total'];
var sortKey = 'id';

function renderTable(table, rows) {
  var head = table.tHead;
  head.innerHTML = '';
  var tr = head.insertRow();
  COLUMNS.forEach(function (c) {
    var th = document.createElement('th');
    th.textContent = c;
    th.onclick = function () { sortKey = c; renderTable(table, rows); };
    tr.appendChild(th);
  });
  var body = table.tBodies[0];
  body.innerHTML = '';
  rows.slice().sort(function (a, b) { return a[sortKey] > b[sortKey] ? 1 : -1; }).forEach(function (r) {
    var row = body.insertRow();
    COLUMNS.forEach(function (c) { row.insertCell().textContent = r[c]; });
  });
}
