COMPOSE ?= docker compose
PART ?= postgres
SERVICES_postgres = postgres
SERVICES_mcp = terraform-mcp aws-api-mcp
SERVICES_langfuse = langfuse-web langfuse-worker langfuse-postgres langfuse-clickhouse langfuse-redis langfuse-minio

.PHONY: up down all all-with-langfuse down-all postgres mcp langfuse ps logs config

.DEFAULT_GOAL := up
postgres all all-with-langfuse: .env.pg-password
ifeq ($(PART),postgres)
up: .env.pg-password
endif

.env.pg-password:
	@umask 077; set -C; openssl rand -hex 32 > $@

up:
	$(COMPOSE) --profile $(PART) up -d

# Remove only this part's containers; preserve volumes and other running parts.
down:
	$(if $(SERVICES_$(PART)),,$(error PART must be postgres, mcp or langfuse))
	$(COMPOSE) --profile $(PART) rm --stop --force $(SERVICES_$(PART))

postgres mcp langfuse:
	$(COMPOSE) --profile $@ up -d

all:
	$(COMPOSE) --profile postgres --profile mcp up -d

all-with-langfuse:
	$(COMPOSE) --profile '*' up -d

down-all:
	$(COMPOSE) --profile '*' down

ps:
	$(COMPOSE) --profile '*' ps

logs:
	$(if $(SERVICES_$(PART)),,$(error PART must be postgres, mcp or langfuse))
	$(COMPOSE) --profile $(PART) logs -f --tail=100 $(SERVICES_$(PART))

config:
	$(COMPOSE) --profile '*' config --quiet

.PHONY: check-private-data
check-private-data:
	cfn-lint -r us-east-1 ap-southeast-1 -t aws/private-data.yml
	python -m unittest discover -s tests -p test_private_data.py -v

.PHONY: check-aws
check-aws:
	cfn-lint -r us-east-1 ap-southeast-1 -t aws/*.yml
	cfn-lint -r ap-southeast-2 -t stacks/*.yml aws/github-stacks.yml
	python -m unittest discover -s tests -v

.PHONY: ci
ci: check-aws
