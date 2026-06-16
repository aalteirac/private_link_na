snow_conn_name = MainAnthonyAccount
snow_role = ACCOUNTADMIN

DB_NAME = PG_PRIVATE_LINK_DB
SCHEMA_NAME = DEVOPS
IMG_REPO = $(DB_NAME).$(SCHEMA_NAME).IMG
IMAGE_NAME = pg_test_app:latest
APP_NAME = pg_private_link_test
SERVICE = $(APP_NAME).core.pg_test_service

drop-db:
	snow sql -q "DROP DATABASE IF EXISTS $(DB_NAME) CASCADE;" --connection $(snow_conn_name) --role $(snow_role)

set-db:
	snow sql -q "CREATE DATABASE IF NOT EXISTS $(DB_NAME);" --connection $(snow_conn_name) --role $(snow_role)
	snow sql -q "CREATE SCHEMA IF NOT EXISTS $(DB_NAME).$(SCHEMA_NAME);" --connection $(snow_conn_name) --role $(snow_role)
	snow sql -q "CREATE IMAGE REPOSITORY IF NOT EXISTS $(IMG_REPO);" --connection $(snow_conn_name) --role $(snow_role)

repo-login:
	snow spcs image-registry login --connection $(snow_conn_name)

build:
	$(eval repository_url := $(shell snow spcs image-repository url $(IMG_REPO) --connection $(snow_conn_name)))
	docker build --platform=linux/amd64 -t pg_test_app ./container
	docker tag pg_test_app $(repository_url)/$(IMAGE_NAME)

push:
	$(eval repository_url := $(shell snow spcs image-repository url $(IMG_REPO) --connection $(snow_conn_name)))
	docker push $(repository_url)/$(IMAGE_NAME)

nat:
	snow app run --role $(snow_role) --force --no-interactive --connection $(snow_conn_name)

clean-nat:
	snow app teardown --cascade --force --no-interactive --connection $(snow_conn_name)

logs:
	snow sql -q "SELECT SYSTEM\$$GET_SERVICE_LOGS('$(SERVICE)', 0, 'pg-test-ui', 200)" --connection $(snow_conn_name) --role $(snow_role)

events:
	@snow app events --connection $(snow_conn_name) --type log --last 200 2>/dev/null | grep -E "[0-9]{2}:[0-9]{2}:[0-9]{2}\.[0-9]{3}000 " || true

all-scratch:
	$(MAKE) clean-nat drop-db set-db repo-login build push nat

all:
	$(MAKE) set-db repo-login build push nat
