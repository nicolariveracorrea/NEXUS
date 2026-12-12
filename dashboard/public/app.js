const REFRESH_MS = 30_000;
const SVG_NS = 'http://www.w3.org/2000/svg';

const state = {
  summary: null,
  runs: [],
  daily: [],
  selectedRunId: null,
  stepsData: null,
  dqData: null,
  refreshing: false
};

const numberFmt = new Intl.NumberFormat('es-CL');
const clpFmt = new Intl.NumberFormat('es-CL', {
  style: 'currency',
  currency: 'CLP',
  maximumFractionDigits: 0
});
const dateTimeFmt = new Intl.DateTimeFormat('es-CL', {
  dateStyle: 'short',
  timeStyle: 'medium'
});
const timeFmt = new Intl.DateTimeFormat('es-CL', {
  hour: '2-digit',
  minute: '2-digit',
  second: '2-digit'
});
const dayMonthFmt = new Intl.DateTimeFormat('es-CL', {
  day: '2-digit',
  month: 'short'
});

const STATUS_LABELS = {
  RUNNING: 'En ejecución',
  SUCCESS: 'Exitosa',
  FAILED: 'Fallida',
  ABORTED: 'Abortada',
  SKIPPED: 'Omitido',
  PASS: 'OK',
  WARN: 'Alerta',
  FAIL: 'Falla'
};

const CHIP_CLASSES = {
  SUCCESS: 'chip-success',
  FAILED: 'chip-failed',
  ABORTED: 'chip-aborted',
  RUNNING: 'chip-running',
  SKIPPED: 'chip-skipped',
  PASS: 'chip-pass',
  WARN: 'chip-warn',
  FAIL: 'chip-fail'
};

function $(id) {
  return document.getElementById(id);
}

function clearNode(node) {
  while (node.firstChild) {
    node.removeChild(node.firstChild);
  }
}

function setText(id, value) {
  const node = $(id);
  if (node) {
    node.textContent = value;
  }
}

function element(tag, className, text) {
  const node = document.createElement(tag);
  if (className) {
    node.className = className;
  }
  if (text !== undefined) {
    node.textContent = text;
  }
  return node;
}

function svgElement(tag, attributes = {}, text) {
  const node = document.createElementNS(SVG_NS, tag);
  for (const [name, value] of Object.entries(attributes)) {
    node.setAttribute(name, String(value));
  }
  if (text !== undefined) {
    node.textContent = text;
  }
  return node;
}

function statusLabel(status) {
  return STATUS_LABELS[status] ?? status ?? 'Sin datos';
}

function statusSlug(status) {
  return status ? String(status).toLowerCase() : 'unknown';
}

function chip(status) {
  const node = element('span', `chip ${CHIP_CLASSES[status] ?? 'chip-skipped'}`, statusLabel(status));
  return node;
}

function parseDate(value) {
  if (!value) {
    return null;
  }
  const date = new Date(value);
  return Number.isNaN(date.getTime()) ? null : date;
}

function formatDateTime(value) {
  const date = parseDate(value);
  return date ? dateTimeFmt.format(date) : '—';
}

function formatDuration(seconds) {
  if (seconds === null || seconds === undefined || !Number.isFinite(Number(seconds))) {
    return '—';
  }
  const total = Math.max(0, Math.round(Number(seconds)));
  if (total < 60) {
    return `${total}s`;
  }
  const minutes = Math.floor(total / 60);
  const rest = total % 60;
  if (minutes < 60) {
    return `${minutes}m ${rest}s`;
  }
  const hours = Math.floor(minutes / 60);
  return `${hours}h ${minutes % 60}m`;
}

function formatCompactClp(value) {
  const amount = Number(value) || 0;
  if (Math.abs(amount) >= 1_000_000_000) {
    return `$${numberFmt.format(amount / 1_000_000_000)} MM`;
  }
  if (Math.abs(amount) >= 1_000_000) {
    return `$${numberFmt.format(amount / 1_000_000)} M`;
  }
  if (Math.abs(amount) >= 1_000) {
    return `$${numberFmt.format(amount / 1_000)} k`;
  }
  return clpFmt.format(amount);
}

function formatSaleDate(value) {
  if (!value) {
    return null;
  }
  const [year, month, day] = value.split('-').map(Number);
  if (!year || !month || !day) {
    return null;
  }
  return new Date(year, month - 1, day);
}

function formatDayMonth(value) {
  const date = formatSaleDate(value);
  return date ? dayMonthFmt.format(date) : '—';
}

async function fetchJson(url) {
  const response = await fetch(url, {
    headers: { Accept: 'application/json' },
    cache: 'no-store'
  });
  const type = response.headers.get('content-type') ?? '';
  const payload = type.includes('application/json') ? await response.json().catch(() => ({})) : {};
  if (!response.ok) {
    throw new Error(payload.message || `Error HTTP ${response.status}`);
  }
  return payload;
}

function showError(message) {
  const banner = $('error-banner');
  banner.textContent = message;
  banner.hidden = false;
}

function clearError() {
  const banner = $('error-banner');
  banner.textContent = '';
  banner.hidden = true;
}

function renderSummary(summary) {
  state.summary = summary;
  const run = summary?.latestRun ?? null;
  const kpis = summary?.kpis ?? {};
  const issues = summary?.dqIssues ?? [];
  const failed = issues.filter((issue) => issue.status === 'FAIL').length;
  const warned = issues.filter((issue) => issue.status === 'WARN').length;

  const dot = $('status-dot');
  dot.className = `status-dot status-${statusSlug(run?.status)}`;
  setText('system-status', run ? statusLabel(run.status) : 'Sin datos');

  const lastRun = $('kpi-last-run');
  lastRun.className = run ? `text-${statusSlug(run.status)}` : '';
  setText('kpi-last-run', run ? statusLabel(run.status) : 'Sin datos');
  setText(
    'kpi-last-run-sub',
    run ? `RUN #${run.runId} · ${run.mode ?? '—'}` : 'Aún no hay corridas auditadas'
  );

  setText('kpi-facts', numberFmt.format(kpis.totalFactRows ?? 0));
  setText(
    'kpi-facts-sub',
    `${numberFmt.format(kpis.currentCustomers ?? 0)} clientes · ${numberFmt.format(kpis.currentProducts ?? 0)} productos`
  );
  setText('kpi-net', clpFmt.format(kpis.netAmount30d ?? 0));
  setText('kpi-net-sub', `${numberFmt.format(kpis.stores ?? 0)} tiendas · ERP + POS`);

  const dqCard = $('kpi-dq');
  const dqClass = failed > 0 ? 'text-failed' : warned > 0 ? 'text-warn' : 'text-success';
  dqCard.className = dqClass;
  setText('kpi-dq', String(issues.length));
  setText(
    'kpi-dq-sub',
    issues.length ? `${failed} FAIL · ${warned} WARN` : 'Sin hallazgos en la última corrida'
  );

  setText('kpi-runs', numberFmt.format(kpis.successfulRuns ?? 0));
  setText(
    'kpi-runs-sub',
    `${numberFmt.format(kpis.failedRuns ?? 0)} fallidas · ${numberFmt.format(kpis.totalRuns ?? 0)} corridas`
  );
}

function renderRuns() {
  const body = $('runs-body');
  clearNode(body);
  const count = state.runs.length;
  setText('runs-count', `${numberFmt.format(count)} ${count === 1 ? 'corrida' : 'corridas'}`);

  if (!count) {
    const row = document.createElement('tr');
    const cell = element('td', 'empty', 'No hay corridas registradas todavía.');
    cell.colSpan = 7;
    row.appendChild(cell);
    body.appendChild(row);
    return;
  }

  for (const run of state.runs) {
    const row = document.createElement('tr');
    if (run.runId === state.selectedRunId) {
      row.classList.add('is-selected');
    }
    if (run.errorMessage) {
      row.title = run.errorMessage;
    }

    const idCell = document.createElement('td');
    idCell.className = 'run-id';
    idCell.appendChild(document.createTextNode(`#${run.runId}`));
    const pipeline = element('span', 'run-uuid', run.pipeline ?? '');
    idCell.appendChild(pipeline);
    row.appendChild(idCell);

    const modeCell = document.createElement('td');
    modeCell.appendChild(element('span', 'run-label', run.mode ?? '—'));
    row.appendChild(modeCell);

    const statusCell = document.createElement('td');
    statusCell.appendChild(chip(run.status));
    row.appendChild(statusCell);

    row.appendChild(element('td', '', formatDateTime(run.startedAt)));
    row.appendChild(element('td', '', formatDuration(run.durationSec)));
    row.appendChild(element('td', 'num', numberFmt.format(run.rowsLoaded ?? 0)));

    const actionCell = document.createElement('td');
    const button = element(
      'button',
      'button button-ghost',
      run.runId === state.selectedRunId ? 'Viendo' : 'Ver'
    );
    button.type = 'button';
    button.dataset.runId = String(run.runId);
    button.setAttribute('aria-label', `Ver detalle de la corrida ${run.runId}`);
    actionCell.appendChild(button);
    row.appendChild(actionCell);

    body.appendChild(row);
  }
}

function renderDq() {
  const summaryNode = $('dq-summary');
  const listNode = $('dq-list');
  const empty = $('dq-empty');
  clearNode(summaryNode);
  clearNode(listNode);

  const data = state.dqData;
  setText('dq-run-label', data?.runId ? `RUN #${data.runId}` : '—');

  if (!data || !data.results?.length) {
    empty.hidden = false;
    return;
  }
  empty.hidden = true;

  const counts = { PASS: 0, WARN: 0, FAIL: 0 };
  for (const result of data.results) {
    counts[result.status] = (counts[result.status] ?? 0) + 1;
  }

  for (const status of ['PASS', 'WARN', 'FAIL']) {
    const badge = element('span', `dq-count is-${status.toLowerCase()}`);
    badge.appendChild(element('b', '', String(counts[status] ?? 0)));
    badge.appendChild(document.createTextNode(` ${status}`));
    summaryNode.appendChild(badge);
  }

  const issues = data.results.filter((result) => result.status !== 'PASS');
  if (!issues.length) {
    listNode.appendChild(element('p', 'empty', 'Sin hallazgos: todas las reglas pasaron.'));
    return;
  }

  for (const issue of issues) {
    const item = element('div', `dq-item ${issue.status === 'FAIL' ? 'dq-fail' : ''}`);
    const head = element('div', 'dq-item-head');
    head.appendChild(element('code', '', issue.ruleCode ?? 'SIN_REGLA'));
    head.appendChild(chip(issue.status));
    item.appendChild(head);

    const meta = element(
      'p',
      'dq-item-meta',
      `${issue.entity ?? '—'} · ${issue.severity ?? '—'} · ${numberFmt.format(issue.recordsFailed ?? 0)} de ${numberFmt.format(issue.recordsChecked ?? 0)} registros`
    );
    item.appendChild(meta);

    if (issue.sampleKeys) {
      const sample = element('p', 'dq-sample', issue.sampleKeys);
      sample.title = issue.sampleKeys;
      item.appendChild(sample);
    }

    listNode.appendChild(item);
  }
}

function summaryStat(label, value) {
  const node = document.createElement('span');
  node.appendChild(document.createTextNode(`${label} `));
  node.appendChild(element('b', '', value));
  return node;
}

function renderSteps() {
  const timeline = $('steps-timeline');
  const summaryNode = $('steps-summary');
  const empty = $('steps-empty');
  clearNode(timeline);
  clearNode(summaryNode);

  const data = state.stepsData;
  setText('steps-run-label', data?.run?.runId ? `RUN #${data.run.runId}` : '—');

  if (!data?.run) {
    empty.hidden = false;
    return;
  }
  empty.hidden = true;

  summaryNode.appendChild(chip(data.run.status));
  summaryNode.appendChild(summaryStat('Modo', data.run.mode ?? '—'));
  summaryNode.appendChild(summaryStat('Duración', formatDuration(data.run.durationSec)));
  summaryNode.appendChild(summaryStat('Filas', numberFmt.format(data.run.rowsLoaded ?? 0)));
  if (data.run.startedAt) {
    summaryNode.appendChild(summaryStat('Inicio', formatDateTime(data.run.startedAt)));
  }

  if (data.run.errorMessage) {
    summaryNode.appendChild(element('span', 'timeline-message', data.run.errorMessage));
  }

  if (!data.steps?.length) {
    timeline.appendChild(element('li', 'empty', 'La corrida no registró pasos.'));
    return;
  }

  for (const step of data.steps) {
    const item = element('li', `is-${statusSlug(step.status)}`);
    item.appendChild(element('span', 'timeline-marker'));

    const body = element('div', 'timeline-body');
    body.appendChild(element('span', 'timeline-name', step.name ?? 'PASO'));
    body.appendChild(chip(step.status));
    const meta = `Paso ${step.order} · ${formatDuration(step.durationSec)} · ${numberFmt.format(step.rowsProcessed ?? 0)} filas`;
    body.appendChild(element('span', 'timeline-meta', meta));
    if (step.message) {
      body.appendChild(element('span', 'timeline-message', step.message));
    }
    item.appendChild(body);
    timeline.appendChild(item);
  }
}

function appendBar(svg, { x, y, width, height, className, titleText }) {
  if (height <= 0) {
    return;
  }
  const rect = svgElement('rect', {
    x: x.toFixed(2),
    y: y.toFixed(2),
    width: width.toFixed(2),
    height: height.toFixed(2),
    rx: 1.5,
    class: `bar ${className}`
  });
  const title = svgElement('title', {}, titleText);
  rect.appendChild(title);
  svg.appendChild(rect);
}

function niceMaximum(value) {
  if (!Number.isFinite(value) || value <= 0) {
    return 1;
  }
  const exponent = Math.floor(Math.log10(value));
  const base = 10 ** exponent;
  const normalized = value / base;
  const step = normalized <= 1 ? 1 : normalized <= 2 ? 2 : normalized <= 2.5 ? 2.5 : normalized <= 5 ? 5 : 10;
  return step * base;
}

function renderChart() {
  const svg = $('sales-chart');
  const empty = $('chart-empty');
  const data = state.daily;
  clearNode(svg);

  const total = data.reduce((sum, row) => sum + (Number(row.totalNet) || 0), 0);
  setText('chart-total', data.length ? clpFmt.format(total) : '—');
  setText(
    'chart-range',
    data.length ? `${formatDayMonth(data[0].saleDate)} — ${formatDayMonth(data[data.length - 1].saleDate)}` : '—'
  );

  const maxValue = data.reduce((max, row) => Math.max(max, Number(row.totalNet) || 0), 0);
  if (!data.length || maxValue <= 0) {
    empty.hidden = false;
    svg.setAttribute('viewBox', '0 0 760 300');
    return;
  }
  empty.hidden = true;

  const width = 760;
  const height = 300;
  const margin = { top: 16, right: 14, bottom: 34, left: 58 };
  const plotWidth = width - margin.left - margin.right;
  const plotHeight = height - margin.top - margin.bottom;
  const bottom = margin.top + plotHeight;
  const yMax = niceMaximum(maxValue * 1.08);
  const ticks = 4;
  const slot = plotWidth / data.length;
  const barWidth = Math.min(26, Math.max(3, slot * 0.62));

  svg.setAttribute('viewBox', `0 0 ${width} ${height}`);
  svg.setAttribute('aria-label', `Venta neta diaria de los últimos ${data.length} días`);

  for (let index = 0; index <= ticks; index += 1) {
    const value = (yMax / ticks) * index;
    const y = bottom - (value / yMax) * plotHeight;
    svg.appendChild(
      svgElement('line', {
        x1: margin.left,
        x2: width - margin.right,
        y1: y.toFixed(2),
        y2: y.toFixed(2),
        class: 'grid-line'
      })
    );
    svg.appendChild(
      svgElement(
        'text',
        {
          x: margin.left - 8,
          y: (y + 3).toFixed(2),
          'text-anchor': 'end',
          class: 'axis-label'
        },
        formatCompactClp(value)
      )
    );
  }

  const labelStep = Math.max(1, Math.ceil(data.length / 7));
  const labelIndexes = [];
  for (let index = 0; index < data.length; index += labelStep) {
    labelIndexes.push(index);
  }
  if (labelIndexes.at(-1) !== data.length - 1) {
    if (data.length - 1 - labelIndexes.at(-1) < labelStep * 0.6) {
      labelIndexes.pop();
    }
    labelIndexes.push(data.length - 1);
  }

  data.forEach((row, index) => {
    const x = margin.left + slot * index + (slot - barWidth) / 2;
    const erp = Math.max(0, Number(row.erpNet) || 0);
    const pos = Math.max(0, Number(row.posNet) || 0);
    const erpHeight = (erp / yMax) * plotHeight;
    const posHeight = (pos / yMax) * plotHeight;

    if (erpHeight > 0) {
      appendBar(svg, {
        x,
        y: bottom - erpHeight,
        width: barWidth,
        height: erpHeight,
        className: 'bar-erp',
        titleText: `${row.saleDate} · ERP ${clpFmt.format(erp)}`
      });
    }
    if (posHeight > 0) {
      appendBar(svg, {
        x,
        y: bottom - erpHeight - posHeight,
        width: barWidth,
        height: posHeight,
        className: 'bar-pos',
        titleText: `${row.saleDate} · POS ${clpFmt.format(pos)}`
      });
    }
  });

  for (const index of labelIndexes) {
    const row = data[index];
    const cx = margin.left + slot * index + slot / 2;
    svg.appendChild(
      svgElement(
        'text',
        {
          x: cx.toFixed(2),
          y: height - 12,
          'text-anchor': 'middle',
          class: 'x-label'
        },
        formatDayMonth(row.saleDate)
      )
    );
  }
}

async function loadRunDetails(runId) {
  const errors = [];
  const [stepsResult, dqResult] = await Promise.allSettled([
    fetchJson(`/api/runs/${runId}/steps`),
    fetchJson(`/api/dq?run_id=${runId}`)
  ]);

  if (state.selectedRunId !== runId) {
    return errors;
  }

  if (stepsResult.status === 'fulfilled') {
    state.stepsData = stepsResult.value;
  } else {
    state.stepsData = null;
    errors.push('detalle de la corrida');
  }
  renderSteps();

  if (dqResult.status === 'fulfilled') {
    state.dqData = dqResult.value;
  } else {
    state.dqData = null;
    errors.push('calidad de datos');
  }
  renderDq();

  return errors;
}

async function selectRun(runId) {
  if (!Number.isSafeInteger(runId) || state.selectedRunId === runId) {
    return;
  }
  state.selectedRunId = runId;
  renderRuns();
  const errors = await loadRunDetails(runId);
  if (errors.length) {
    showError(`No se pudo cargar ${errors.join(' ni ')} de la corrida #${runId}.`);
  } else {
    clearError();
  }
}

function clearDetails() {
  state.stepsData = null;
  state.dqData = null;
  renderSteps();
  renderDq();
}

async function refresh() {
  if (state.refreshing) {
    return;
  }
  state.refreshing = true;
  const button = $('refresh-button');
  button.disabled = true;
  button.textContent = 'Actualizando…';
  const failures = [];

  try {
    const [summaryResult, runsResult, dailyResult] = await Promise.allSettled([
      fetchJson('/api/summary'),
      fetchJson('/api/runs?limit=20'),
      fetchJson('/api/sales/daily?days=30')
    ]);

    if (summaryResult.status === 'fulfilled') {
      renderSummary(summaryResult.value);
    } else {
      failures.push('resumen');
    }

    if (runsResult.status === 'fulfilled') {
      state.runs = runsResult.value.runs ?? [];
      if (!state.runs.some((run) => run.runId === state.selectedRunId)) {
        state.selectedRunId = state.runs[0]?.runId ?? null;
      }
      renderRuns();
    } else {
      failures.push('corridas');
    }

    if (dailyResult.status === 'fulfilled') {
      state.daily = dailyResult.value.daily ?? [];
      renderChart();
    } else {
      failures.push('ventas diarias');
    }

    if (state.selectedRunId) {
      const detailErrors = await loadRunDetails(state.selectedRunId);
      failures.push(...detailErrors);
    } else {
      clearDetails();
    }

    if (failures.length) {
      showError(`No se pudieron actualizar: ${failures.join(', ')}. Revisa la disponibilidad de la base.`);
    } else {
      clearError();
    }
  } catch (error) {
    showError(`Error inesperado al actualizar el tablero: ${error.message}`);
  } finally {
    setText('last-updated', timeFmt.format(new Date()));
    button.disabled = false;
    button.textContent = 'Actualizar';
    state.refreshing = false;
  }
}

function bindEvents() {
  $('refresh-button').addEventListener('click', () => {
    refresh();
  });

  $('runs-body').addEventListener('click', (event) => {
    const target = event.target;
    if (!(target instanceof Element)) {
      return;
    }
    const button = target.closest('button[data-run-id]');
    if (!button) {
      return;
    }
    const runId = Number(button.dataset.runId);
    selectRun(runId);
  });

  document.addEventListener('visibilitychange', () => {
    if (!document.hidden) {
      refresh();
    }
  });

  window.setInterval(() => {
    if (!document.hidden) {
      refresh();
    }
  }, REFRESH_MS);
}

bindEvents();
refresh().catch((error) => {
  showError(`Error inesperado al cargar el tablero: ${error.message}`);
  state.refreshing = false;
});
