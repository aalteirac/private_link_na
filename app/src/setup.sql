CREATE APPLICATION ROLE IF NOT EXISTS app_admin;
CREATE APPLICATION ROLE IF NOT EXISTS app_user;

CREATE SCHEMA IF NOT EXISTS config;
GRANT ALL PRIVILEGES ON SCHEMA config TO APPLICATION ROLE app_admin;
GRANT USAGE ON SCHEMA config TO APPLICATION ROLE app_user;

CREATE SCHEMA IF NOT EXISTS core;
GRANT USAGE ON SCHEMA core TO APPLICATION ROLE app_admin;
GRANT USAGE ON SCHEMA core TO APPLICATION ROLE app_user;

CREATE SCHEMA app_state;
GRANT USAGE ON SCHEMA app_state TO APPLICATION ROLE app_admin;

CREATE TABLE IF NOT EXISTS app_state.pg_config (
    id INT DEFAULT 1,
    pg_host VARCHAR,
    pg_port INT DEFAULT 5432,
    pg_database VARCHAR,
    pg_user VARCHAR,
    updated_at TIMESTAMP DEFAULT CURRENT_TIMESTAMP()
);
GRANT SELECT, INSERT, UPDATE, DELETE ON TABLE app_state.pg_config TO APPLICATION ROLE app_admin;

CREATE STREAMLIT IF NOT EXISTS core.setup_ui
    FROM '/src/streamlit'
    MAIN_FILE = 'setup_app.py';
GRANT USAGE ON STREAMLIT core.setup_ui TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE config.save_pg_config(
    host VARCHAR, port INT, usr VARCHAR, db VARCHAR, pwd VARCHAR
)
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    safe_pwd VARCHAR;
BEGIN
    DELETE FROM app_state.pg_config;
    INSERT INTO app_state.pg_config (id, pg_host, pg_port, pg_database, pg_user)
        VALUES (1, :host, :port, :db, :usr);

    safe_pwd := REPLACE(:pwd, '''', '''''');
    EXECUTE IMMEDIATE
        'CREATE OR REPLACE SECRET config.pg_password
            TYPE = GENERIC_STRING
            SECRET_STRING = ''' || safe_pwd || '''';

    GRANT READ ON SECRET config.pg_password TO APPLICATION ROLE app_admin;
    RETURN 'Configuration saved';
END;
GRANT USAGE ON PROCEDURE config.save_pg_config(VARCHAR, INT, VARCHAR, VARCHAR, VARCHAR) TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE config.configure_eai(host VARCHAR, port INT)
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    hp VARCHAR;
BEGIN
    hp := :host || ':' || :port;
    SYSTEM$LOG_INFO('configure_eai: starting for host_port=' || hp);

    EXECUTE IMMEDIATE
        'ALTER APPLICATION SET SPECIFICATION pg_eai_spec
            TYPE = EXTERNAL_ACCESS
            LABEL = ''Postgres external access''
            DESCRIPTION = ''Allow the container to reach the Postgres instance''
            PRIVATE_HOST_PORTS = (''' || hp || ''')';
    SYSTEM$LOG_INFO('configure_eai: app specification pg_eai_spec set for ' || hp);

    EXECUTE IMMEDIATE
        'CREATE OR REPLACE NETWORK RULE config.pg_network_rule
            TYPE = PRIVATE_HOST_PORT
            MODE = EGRESS
            VALUE_LIST = (''' || hp || ''')';
    SYSTEM$LOG_INFO('configure_eai: network rule config.pg_network_rule created');

    CREATE OR REPLACE EXTERNAL ACCESS INTEGRATION pg_test_eai
        ALLOWED_NETWORK_RULES = (config.pg_network_rule)
        ENABLED = TRUE;
    SYSTEM$LOG_INFO('configure_eai: external access integration pg_test_eai created');

    RETURN 'EAI and app specification configured for ' || hp;
EXCEPTION
    WHEN OTHER THEN
        SYSTEM$LOG_ERROR('configure_eai FAILED for ' || hp ||
            ' | sqlcode=' || sqlcode ||
            ' | sqlerrm=' || sqlerrm ||
            ' | sqlstate=' || sqlstate);
        RETURN 'ERROR in configure_eai: ' || sqlerrm || ' (sqlstate=' || sqlstate || ')';
END;
GRANT USAGE ON PROCEDURE config.configure_eai(VARCHAR, INT) TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.build_spec()
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    db VARCHAR;
    wh_name VARCHAR DEFAULT 'pg_test_wh';
BEGIN
    db := (SELECT CURRENT_DATABASE());
    RETURN 'spec:
  containers:
    - name: pg-test-ui
      image: /pg_private_link_db/devops/img/pg_test_app:latest
      env:
        SNOWFLAKE_DATABASE: ' || db || '
        SNOWFLAKE_WAREHOUSE: ' || wh_name || '
      secrets:
        - snowflakeSecret: ' || db || '.config.pg_password
          secretKeyRef: secret_string
          envVarName: PG_PASSWORD
      resources:
        requests:
          memory: 512M
          cpu: 0.5
        limits:
          memory: 1G
          cpu: 1
  endpoints:
    - name: ui
      port: 8501
      public: true
  networkPolicyConfig:
    allowInternetEgress: true';
END;
GRANT USAGE ON PROCEDURE core.build_spec() TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.start_app()
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    pool_name VARCHAR DEFAULT 'pg_test_pool';
    wh_name VARCHAR DEFAULT 'pg_test_wh';
    spec VARCHAR;
    create_sql VARCHAR;
BEGIN
    SYSTEM$LOG_INFO('start_app: starting');

    CREATE WAREHOUSE IF NOT EXISTS IDENTIFIER(:wh_name)
        WAREHOUSE_SIZE = XSMALL
        AUTO_SUSPEND = 60
        AUTO_RESUME = TRUE
        INITIALLY_SUSPENDED = TRUE;
    SYSTEM$LOG_INFO('start_app: warehouse ' || wh_name || ' ready');

    CREATE COMPUTE POOL IF NOT EXISTS IDENTIFIER(:pool_name)
        MIN_NODES = 1
        MAX_NODES = 1
        INSTANCE_FAMILY = CPU_X64_XS
        AUTO_RESUME = TRUE
        AUTO_SUSPEND_SECS = 300;
    SYSTEM$LOG_INFO('start_app: compute pool ' || pool_name || ' ready');

    CALL core.build_spec() INTO :spec;

    create_sql := 'CREATE SERVICE IF NOT EXISTS core.pg_test_service
        IN COMPUTE POOL ' || pool_name || '
        FROM SPECIFICATION ' || CHR(36) || CHR(36) || spec || CHR(36) || CHR(36) || '
        EXTERNAL_ACCESS_INTEGRATIONS = (PG_TEST_EAI)
        QUERY_WAREHOUSE = ' || wh_name || '
        MIN_INSTANCES = 1
        MAX_INSTANCES = 1';

    SYSTEM$LOG_INFO('start_app: creating service core.pg_test_service with EAI PG_TEST_EAI');
    EXECUTE IMMEDIATE create_sql;
    SYSTEM$LOG_INFO('start_app: service core.pg_test_service created');

    GRANT SERVICE ROLE core.pg_test_service!ALL_ENDPOINTS_USAGE TO APPLICATION ROLE app_user;
    GRANT SERVICE ROLE core.pg_test_service!ALL_ENDPOINTS_USAGE TO APPLICATION ROLE app_admin;
    SYSTEM$LOG_INFO('start_app: endpoint usage granted');

    RETURN 'Service successfully created';
EXCEPTION
    WHEN OTHER THEN
        SYSTEM$LOG_ERROR('start_app FAILED' ||
            ' | sqlcode=' || sqlcode ||
            ' | sqlerrm=' || sqlerrm ||
            ' | sqlstate=' || sqlstate);
        RETURN 'ERROR in start_app: ' || sqlerrm || ' (sqlstate=' || sqlstate || ')';
END;
GRANT USAGE ON PROCEDURE core.start_app() TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.version_init()
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    spec VARCHAR;
BEGIN
    SYSTEM$LOG_INFO('version_init: starting');
    CALL core.build_spec() INTO :spec;

    EXECUTE IMMEDIATE 'ALTER SERVICE IF EXISTS core.pg_test_service
        FROM SPECIFICATION ' || CHR(36) || CHR(36) || spec || CHR(36) || CHR(36);
    ALTER SERVICE IF EXISTS core.pg_test_service
        SET EXTERNAL_ACCESS_INTEGRATIONS = (PG_TEST_EAI);

    SYSTEM$LOG_INFO('version_init: service spec and EAI re-applied');
    RETURN 'DONE';
EXCEPTION
    WHEN OTHER THEN
        SYSTEM$LOG_INFO('version_init: skipped (' || sqlerrm || ')');
        RETURN 'Service not found or update skipped';
END;
GRANT USAGE ON PROCEDURE core.version_init() TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.get_service_url()
RETURNS VARCHAR
LANGUAGE SQL
AS
DECLARE
    ingress VARCHAR;
    svc_status VARCHAR;
BEGIN
    SELECT SYSTEM$GET_SERVICE_STATUS('core.pg_test_service') INTO svc_status;

    SHOW ENDPOINTS IN SERVICE core.pg_test_service;
    SELECT "ingress_url" INTO ingress
        FROM TABLE(RESULT_SCAN(LAST_QUERY_ID()))
        WHERE "name" = 'ui';

    IF (ingress IS NULL OR ingress = '') THEN
        RETURN 'Endpoint provisioning... status=' || svc_status;
    ELSEIF (ingress LIKE '%Endpoints provisioning in progress%') THEN
        RETURN 'Endpoint provisioning in progress, retry shortly. status=' || svc_status;
    END IF;

    RETURN 'https://' || ingress;
EXCEPTION
    WHEN OTHER THEN
        RETURN 'get_service_url error: ' || sqlerrm || ' (sqlstate=' || sqlstate || ')';
END;
GRANT USAGE ON PROCEDURE core.get_service_url() TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.restart_service()
RETURNS STRING
LANGUAGE SQL
AS
BEGIN
    DROP SERVICE IF EXISTS core.pg_test_service;
    CALL core.start_app();
    RETURN 'Service restarted';
END;
GRANT USAGE ON PROCEDURE core.restart_service() TO APPLICATION ROLE app_admin;

CREATE OR REPLACE PROCEDURE core.stop_app()
RETURNS STRING
LANGUAGE SQL
AS
DECLARE
    pool_name VARCHAR DEFAULT 'pg_test_pool';
BEGIN
    DROP SERVICE IF EXISTS core.pg_test_service;
    DROP COMPUTE POOL IF EXISTS IDENTIFIER(:pool_name);
    RETURN 'Service and compute pool dropped';
END;
GRANT USAGE ON PROCEDURE core.stop_app() TO APPLICATION ROLE app_admin;
