const express = require("express");
const os = require("os");
const fs = require("fs");
const https = require("https");
const { Client } = require("pg");
const snowflake = require("snowflake-sdk");

const app = express();
app.use(express.json());
app.use(express.static("public"));

const PORT = process.env.SERVER_PORT || 8501;
const TOKEN_PATH = "/snowflake/session/token";

function logInfo(...args) {
  console.log(new Date().toISOString(), ...args);
}

// --- Read host/port/user/db from the app table via the SPCS OAuth token ---
function readToken() {
  return fs.readFileSync(TOKEN_PATH, "utf8");
}

function snowflakeQuery(sqlText) {
  return new Promise((resolve, reject) => {
    let connection;
    try {
      connection = snowflake.createConnection({
        account: process.env.SNOWFLAKE_ACCOUNT,
        host: process.env.SNOWFLAKE_HOST,
        authenticator: "OAUTH",
        token: readToken(),
        database: process.env.SNOWFLAKE_DATABASE,
        warehouse: process.env.SNOWFLAKE_WAREHOUSE,
      });
    } catch (e) {
      return reject(e);
    }
    connection.connect((err, conn) => {
      if (err) return reject(err);
      conn.execute({
        sqlText,
        complete: (err2, stmt, rows) => {
          try { conn.destroy(() => {}); } catch (_) {}
          if (err2) return reject(err2);
          resolve(rows);
        },
      });
    });
  });
}

async function getPgConfig() {
  const rows = await snowflakeQuery(
    "SELECT pg_host, pg_port, pg_database, pg_user FROM app_state.pg_config LIMIT 1"
  );
  if (!rows || rows.length === 0) {
    throw new Error("No configuration saved yet (use the setup UI)");
  }
  const r = rows[0];
  return {
    host: r.PG_HOST,
    port: r.PG_PORT,
    database: r.PG_DATABASE,
    user: r.PG_USER,
    password: process.env.PG_PASSWORD || "",
  };
}

function pgClientFromConfig(cfg) {
  return new Client({
    host: cfg.host,
    port: Number(cfg.port),
    database: cfg.database,
    user: cfg.user,
    password: cfg.password,
    ssl: { rejectUnauthorized: false },
    connectionTimeoutMillis: 10000,
    statement_timeout: 30000,
  });
}

// --- Network info ---
function getInterfaceIps() {
  const ips = [];
  const ifaces = os.networkInterfaces();
  for (const name of Object.keys(ifaces)) {
    for (const ni of ifaces[name]) {
      if (ni.family === "IPv4") ips.push(`${name}:${ni.address}`);
    }
  }
  return ips;
}

function getPublicIp() {
  return "Unavailable"
}

// --- API ---
app.get("/api/netinfo", async (req, res) => {
  res.json({
    hostname: os.hostname(),
    interfaceIps: getInterfaceIps(),
    publicIp: await getPublicIp(),
  });
});

app.get("/api/config", async (req, res) => {
  try {
    const cfg = await getPgConfig();
    res.json({
      host: cfg.host,
      port: cfg.port,
      database: cfg.database,
      user: cfg.user,
      hasPassword: Boolean(cfg.password),
    });
  } catch (e) {
    logInfo("config error", e.message);
    res.status(500).json({ error: e.message });
  }
});

app.post("/api/query", async (req, res) => {
  const sql = (req.body && req.body.sql) || "";
  if (!sql.trim()) return res.status(400).json({ error: "SQL is required" });
  let client;
  try {
    const cfg = await getPgConfig();
    client = pgClientFromConfig(cfg);
    await client.connect();
    const result = await client.query(sql);
    res.json({
      command: result.command,
      rowCount: result.rowCount,
      fields: (result.fields || []).map((f) => f.name),
      rows: result.rows || [],
    });
  } catch (e) {
    logInfo("query error", e.message);
    res.status(500).json({ error: e.message });
  } finally {
    if (client) { try { await client.end(); } catch (_) {} }
  }
});

app.listen(PORT, "0.0.0.0", () => logInfo(`pg-test-app listening on ${PORT}`));
