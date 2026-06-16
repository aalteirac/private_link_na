# Private Link Postgres — Native App + SPCS Demo

## Overview

This repository demonstrates a **Snowflake Native App** that runs a container in
**Snowpark Container Services (SPCS)** and connects to an **existing Snowflake
Postgres instance protected by AWS PrivateLink**.

The app shows the end-to-end pattern:

- A **native Streamlit** setup UI collects the Postgres host/user/password, stores
  the password in a Snowflake **secret**, and dynamically builds an **External Access
  Integration (EAI)** + app specification (approved by the consumer via the Permission SDK).
- An **SPCS container** (Node.js backend + vanilla JS frontend) reads the connection
  settings and runs SQL against Postgres, exercising the private network path.
- The network rule uses `PRIVATE_HOST_PORT` so traffic flows over PrivateLink instead
  of the public internet.

The guide below covers the one-time step of wiring a Postgres instance to your
account's existing PrivateLink setup.

## Activating Private Link for a Snowflake Postgres Instance

This guide explains how to provision a **private link (AWS PrivateLink) connection**
to a Snowflake-managed Postgres instance so the SPCS container in this Native App
can reach Postgres over a private endpoint instead of the public internet.

## Configure for your account

Before deploying, a new user must adjust a few values to match their own Snowflake
account and naming.

### `app/Makefile`

| Variable | Default | Change to |
|----------|---------|-----------|
| `snow_conn_name` | `MainAnthonyAccount` | The name of **your** Snowflake CLI connection (see `snow connection list`). |
| `snow_role` | `ACCOUNTADMIN` | A role that can create databases, image repositories, compute pools, warehouses and applications. |
| `DB_NAME` | `PG_PRIVATE_LINK_DB` | (Optional) the database that holds the image repository. |
| `SCHEMA_NAME` | `DEVOPS` | (Optional) the schema that holds the image repository. |
| `IMAGE_NAME` | `pg_test_app:latest` | (Optional) image name/tag. |
| `APP_NAME` | `pg_private_link_test` | (Optional) installed application name. |

### `app/snowflake.yml`

| Field | Default | Change to |
|-------|---------|-----------|
| `entities.pkg.identifier` | `pg_private_link_test_pkg` | (Optional) application package name. |
| `entities.app.identifier` | `pg_private_link_test` | (Optional) application name — must match `APP_NAME` in the Makefile. |
| `meta.role` (pkg & app) | `accountadmin` | The role used to create the package/app. |
| `meta.warehouse` (pkg & app) | `DEMO_WH` | A warehouse that exists in your account. |

> **Important — keep the image path in sync.**
> The container image path is hard-coded in two places:
> - `app/manifest.yml` → `container_services.images`
> - `app/src/setup.sql` → `core.build_spec()` (the `image:` line)
>
> Both use `/pg_private_link_db/devops/img/pg_test_app:latest` (lowercased
> `DB_NAME/SCHEMA_NAME/IMG/IMAGE_NAME`). If you change `DB_NAME`, `SCHEMA_NAME`
> or `IMAGE_NAME` in the Makefile, update that path in **both** files to match.

### Deploy

```bash
cd app
make all          # set-db, repo-login, build, push, deploy app
# then open the "setup_ui" Streamlit (Catalog » Apps) to configure Postgres
```

Other useful targets: `make logs` (container logs), `make events` (app log events),
`make clean-nat` (uninstall the app).

## Prerequisites

Before you start, make sure that:

1. **Your Snowflake account edition is Business Critical (or higher).**
   PrivateLink is only available on Business Critical+ accounts.
   Check with:
   ```sql
   SELECT SYSTEM$GET_PRIVATELINK_CONFIG();   -- fails / empty on non-BC accounts
   ```
2. **Account-level PrivateLink is already set up** for this account in your cloud
   provider (the VPC / VPC Endpoint Service, DNS, and Snowflake-side configuration
   are in place). This guide only covers wiring a *Postgres instance* to that
   existing PrivateLink setup.
3. You have a running **Snowflake Postgres instance** (here named `PG_PL`) and a
   role with privileges to `ALTER` it and run `SYSTEM$PROVISION_PRIVATELINK_ENDPOINT`.

## Step 1 — Find the Postgres instance endpoint

```sql
DESCRIBE POSTGRES INSTANCE PG_PL;
SHOW POSTGRES INSTANCES;
```

Note the host (`...aws.postgres.snowflake.app`) and the VPC Endpoint Service name
(`com.amazonaws.vpce.<region>.vpce-svc-...`) from the output.

## Step 2 — Provision the private endpoint

```sql
SET plinksi     = 'com.amazonaws.vpce.<region>.vpce-svc-xxxxxxxxxxxxxxxxx';
SET pghost      = '<instance-id>.<org>-<account>.<region>.aws.postgres.snowflake.app';
SET pghost_port = $pghost || ':5432';

SELECT SYSTEM$PROVISION_PRIVATELINK_ENDPOINT($plinksi, $pghost);
```

Expected output:

```
Private endpoint with ID "vpce-xxxxxxxxxxxxxxxxx" to resource
"com.amazonaws.vpce.<region>.vpce-svc-xxxxxxxxxxxxxxxxx" has been provisioned successfully.
```

## Step 3 — Find and authorize the connection request

```sql
SHOW PRIVATELINK CONNECTIONS IN POSTGRES INSTANCE PG_PL;
```

Take the connection id from the result and authorize it:

```sql
-- ALTER POSTGRES INSTANCE PG_PL AUTHORIZE PRIVATELINK CONNECTIONS = ('<connection_id>');
ALTER POSTGRES INSTANCE PG_PL AUTHORIZE PRIVATELINK CONNECTIONS = ('<connection_id>');
```

## Step 4 — Verify

```sql
SHOW PRIVATELINK CONNECTIONS IN POSTGRES INSTANCE PG_PL;
SHOW POSTGRES INSTANCES;
```

The connection should now show as authorized. Use the `$pghost` value (port `5432`)
as the host in the Native App setup UI. Because traffic now flows over PrivateLink,
the EAI in the app should use `PRIVATE_HOST_PORTS` (already the default in
`src/setup.sql`'s `configure_eai`).

## Network rule TYPE: `HOST_PORT` vs `PRIVATE_HOST_PORT`

The EAI created by the app (`config.configure_eai` in `src/setup.sql`) builds an
egress network rule. The `TYPE` controls **how the traffic is routed**:

| TYPE | Routing | When to use |
|------|---------|-------------|
| `HOST_PORT` | Egress over the **public internet** to the host:port. | Testing against the public `...postgres.snowflake.app` endpoint, before PrivateLink is set up. |
| `PRIVATE_HOST_PORT` | Egress over the account's **AWS PrivateLink** connection to the host:port. Traffic never leaves the private network. | Production / once the PrivateLink endpoint (Steps 1–4 above) is provisioned and authorized. |

Example (private link):

```sql
CREATE OR REPLACE NETWORK RULE config.pg_network_rule
    TYPE = PRIVATE_HOST_PORT
    MODE = EGRESS
    VALUE_LIST = ('<pghost>:5432');
```

Key points about `PRIVATE_HOST_PORT`:

- It only works when account-level PrivateLink is configured **and** the Postgres
  instance has an authorized PrivateLink connection (see Steps 2–3).
- The `VALUE_LIST` host must be the same `...postgres.snowflake.app` hostname — Snowflake
  resolves it privately instead of over the internet.
- The matching app specification must also use `PRIVATE_HOST_PORTS` (not `HOST_PORTS`)
  so the consumer approves private egress. `configure_eai` already does this.
- If you switch a network rule between `HOST_PORT` and `PRIVATE_HOST_PORT`, re-run the
  setup UI so the EAI and app specification are rebuilt consistently.

