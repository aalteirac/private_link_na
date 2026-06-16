import streamlit as st
import snowflake.permissions as permissions
from snowflake.snowpark.context import get_active_session

session = get_active_session()

st.title("Postgres Private Link Setup")
st.caption("Configure the Postgres connection used by the SPCS container")

REQUIRED_PRIVILEGES = [
    "CREATE COMPUTE POOL",
    "CREATE WAREHOUSE",
    "BIND SERVICE ENDPOINT",
    "CREATE EXTERNAL ACCESS INTEGRATION",
]

st.subheader("1. Account privileges")
missing = permissions.get_missing_account_privileges(REQUIRED_PRIVILEGES)
if missing:
    st.warning(f"Missing privileges: {', '.join(missing)}")
    if st.button("Grant privileges"):
        permissions.request_account_privileges(REQUIRED_PRIVILEGES)
else:
    st.success("All required account privileges granted")

st.subheader("2. Postgres connection")

DEFAULTS = {
    "host": "XXXXXXX.postgres.snowflake.app",
    "port": 5432,
    "user": "snowflake_admin",
    "database": "postgres",
}

def load_saved_config():
    try:
        rows = session.sql(
            "SELECT pg_host, pg_port, pg_database, pg_user FROM app_state.pg_config LIMIT 1"
        ).collect()
        if rows:
            r = rows[0]
            return {
                "host": r["PG_HOST"] or DEFAULTS["host"],
                "port": int(r["PG_PORT"]) if r["PG_PORT"] else DEFAULTS["port"],
                "database": r["PG_DATABASE"] or DEFAULTS["database"],
                "user": r["PG_USER"] or DEFAULTS["user"],
            }
    except Exception as e:
        st.caption(f"(no saved config yet: {e})")
    return DEFAULTS

saved = load_saved_config()
if saved is not DEFAULTS:
    st.caption("Showing the currently saved configuration (password is write-only)")

host = st.text_input("Host", saved["host"])
col1, col2 = st.columns(2)
with col1:
    port = st.number_input("Port", value=int(saved["port"]), min_value=1, max_value=65535)
    user = st.text_input("Username", saved["user"])
with col2:
    database = st.text_input("Database", saved["database"])
    password = st.text_input("Password", type="password", help="Leave blank to keep the existing saved password")

if st.button("Save configuration & build EAI", type="primary"):
    if not all([host, user, database]):
        st.error("Please fill in host, username and database")
    elif not password:
        st.error("Enter the password (it is stored write-only and cannot be pre-filled)")
    else:
        session.call("config.save_pg_config", host, int(port), user, database, password)
        msg = session.call("config.configure_eai", host, int(port))
        st.success(f"Saved. {msg}")
        st.info("Now approve the external access request in step 3.")

st.subheader("3. Approve external access")
st.caption("Required so the container can reach the Postgres host you entered")
if st.button("Review external access request"):
    permissions.request_application_specification_review(["PG_EAI_SPEC"])

st.subheader("4. Start / restart the container service")
col1, col2 = st.columns(2)
with col1:
    if st.button("Start service"):
        st.write(session.call("core.start_app"))
with col2:
    if st.button("Restart service"):
        st.write(session.call("core.restart_service"))

if st.button("Get service URL"):
    st.code(session.call("core.get_service_url"))
