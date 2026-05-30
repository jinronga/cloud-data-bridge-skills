.PHONY: test lint syntax unit

test:
	./scripts/test.sh

syntax:
	find common-lib db-manager redis-manager -name '*.sh' -print0 | xargs -0 -n1 bash -n

lint:
	shellcheck common-lib/*.sh common-lib/providers/*.sh common-lib/tests/*.sh db-manager/scripts/*.sh db-manager/scripts/lib/*.sh redis-manager/scripts/*.sh redis-manager/scripts/lib/*.sh scripts/*.sh

unit:
	bash common-lib/tests/guards_test.sh
	bash common-lib/tests/tunnel_test.sh
	bash common-lib/tests/providers_test.sh
