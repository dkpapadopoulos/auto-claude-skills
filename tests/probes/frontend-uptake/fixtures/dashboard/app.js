var ORDERS = [
  { id: 101, customer: 'Mira', status: 'open', total: 120.5 },
  { id: 102, customer: 'Jonas', status: 'shipped', total: 80 },
  { id: 103, customer: 'Ana', status: 'open', total: 42.25 },
  { id: 104, customer: 'Per', status: 'cancelled', total: 15 },
  { id: 105, customer: 'Lea', status: 'shipped', total: 230 }
];

function refresh() {
  var rows = applyFilter(ORDERS, currentFilter());
  renderTable(document.getElementById('orders'), rows);
  var sum = rows.reduce(function (a, r) { return a + r.total; }, 0);
  document.getElementById('summary').textContent = rows.length + ' orders, total ' + sum.toFixed(2);
}

renderFilters(document.getElementById('filters'), refresh);
refresh();
