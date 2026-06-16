async function loadNetInfo() {
  const el = document.getElementById("netinfo");
  try {
    const r = await fetch("/api/netinfo");
    const d = await r.json();
    el.innerHTML =
      `Hostname: <code>${d.hostname}</code> &nbsp; ` +
      `Container IPs: <code>${(d.interfaceIps || []).join(", ")}</code> &nbsp; ` +
      `Public IP: <code>${d.publicIp}</code>`;
  } catch (e) {
    el.textContent = "Failed to load network info: " + e.message;
  }
}

async function loadConfig() {
  const el = document.getElementById("config");
  try {
    const r = await fetch("/api/config");
    const d = await r.json();
    if (!r.ok) throw new Error(d.error || "failed");
    el.innerHTML =
      `<div><span>host</span><br><code>${d.host}</code></div>` +
      `<div><span>port</span><br><code>${d.port}</code></div>` +
      `<div><span>database</span><br><code>${d.database}</code></div>` +
      `<div><span>user</span><br><code>${d.user}</code></div>` +
      `<div><span>password</span><br><code>${d.hasPassword ? "•••• (secret mounted)" : "MISSING"}</code></div>`;
  } catch (e) {
    el.innerHTML = `<span class="msg err">${e.message}</span>`;
  }
}

function escapeHtml(v) {
  if (v === null || v === undefined) return "";
  return String(v)
    .replaceAll("&", "&amp;")
    .replaceAll("<", "&lt;")
    .replaceAll(">", "&gt;");
}

function renderRows(data) {
  const el = document.getElementById("result");
  if (!data.rows || data.rows.length === 0) {
    el.innerHTML = `<div class="pill" style="margin-top:12px">${data.command || "OK"} — ${data.rowCount ?? 0} row(s)</div>`;
    return;
  }
  const cols = data.fields && data.fields.length ? data.fields : Object.keys(data.rows[0]);
  let html = `<div class="pill" style="margin-top:12px">${data.command || "OK"} — ${data.rowCount ?? data.rows.length} row(s)</div>`;
  html += '<div class="scroll"><table><thead><tr>';
  html += cols.map((c) => `<th>${escapeHtml(c)}</th>`).join("");
  html += "</tr></thead><tbody>";
  for (const row of data.rows) {
    html += "<tr>" + cols.map((c) => `<td>${escapeHtml(row[c])}</td>`).join("") + "</tr>";
  }
  html += "</tbody></table></div>";
  el.innerHTML = html;
}

async function runQuery() {
  const btn = document.getElementById("run");
  const status = document.getElementById("status");
  const result = document.getElementById("result");
  const sql = document.getElementById("sql").value;
  btn.disabled = true;
  status.className = "msg";
  status.textContent = "Running…";
  result.innerHTML = "";
  try {
    const r = await fetch("/api/query", {
      method: "POST",
      headers: { "Content-Type": "application/json" },
      body: JSON.stringify({ sql }),
    });
    const d = await r.json();
    if (!r.ok) throw new Error(d.error || "query failed");
    status.className = "msg ok";
    status.textContent = "Success";
    renderRows(d);
  } catch (e) {
    status.className = "msg err";
    status.textContent = e.message;
  } finally {
    btn.disabled = false;
  }
}

document.getElementById("run").addEventListener("click", runQuery);
loadNetInfo();
loadConfig();
