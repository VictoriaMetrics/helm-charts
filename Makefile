# renovate: image=alpine/helm
HELM_IMAGE = alpine/helm:4.3.2
# renovate: image=quay.io/helmpack/chart-testing
CT_IMAGE = quay.io/helmpack/chart-testing:v3.15.0
HELM?=helm-docker
CT?=ct-docker
CONTAINER_TOOL ?= docker
REPODIR := $(dir $(realpath $(lastword $(MAKEFILE_LIST))))
WORKDIR := $(REPODIR)/..
UID := "$(shell id -u)"
PLATFORM := $(shell uname -m)
DOCKER_PLATFORM := "linux/$(if $(findstring $(PLATFORM),arm64),arm64,amd64)"

include $(shell find hack -name Makefile)
include codespell/Makefile

ifeq ($(CONTAINER_TOOL),docker)
    CONTAINER_USER_OPTION = --user $(shell id -u):$(shell id -g)
    CONTAINER_VOLUME_OPTION_SUFFIX =
else
    ifeq ($(CONTAINER_TOOL),podman)
        CONTAINER_USER_OPTION =
        CONTAINER_VOLUME_OPTION_SUFFIX = :z
    else
        $(error CONTAINER values currently supported are: docker, podman)
    endif
endif

helm-docker:
	mkdir -p .helm/cache
	$(CONTAINER_TOOL) run --rm --name helm-exec  \
		$(CONTAINER_USER_OPTION) \
		--volume "$(REPODIR):/helm-charts$(CONTAINER_VOLUME_OPTION_SUFFIX)" \
		--volume "$(REPODIR)/.github/ci/helm-repos.yaml:/helm-charts/.helm/config/repositories.yaml$(CONTAINER_VOLUME_OPTION_SUFFIX)" \
		-w /helm-charts \
		-e HELM_CACHE_HOME=/helm-charts/.helm/cache \
		-e HELM_CONFIG_HOME=/helm-charts/.helm/config \
		-e HELM_DATA_HOME=/helm-charts/.helm/data \
		$(HELM_IMAGE) \
		$(CMD)

helm-local:
	helm \
		$(CMD)

ct-docker:
	mkdir -p .helm/cache
	$(CONTAINER_TOOL) run --rm --name helm-exec  \
		$(CONTAINER_USER_OPTION) \
		--volume "$(REPODIR):/helm-charts$(CONTAINER_VOLUME_OPTION_SUFFIX)" \
		--volume "$(REPODIR)/.github/ci/helm-repos.yaml:/helm-charts/.helm/config/repositories.yaml$(CONTAINER_VOLUME_OPTION_SUFFIX)" \
		-w /helm-charts \
		-e HELM_CACHE_HOME=/helm-charts/.helm/cache \
		-e HELM_CONFIG_HOME=/helm-charts/.helm/config \
		-e HELM_DATA_HOME=/helm-charts/.helm/data \
		--entrypoint 'ct' \
		$(CT_IMAGE) \
		$(CMD)

ct-local:
	ct \
		$(CMD)

helm-plugins:
	CMD="plugin install https://github.com/helm-unittest/helm-unittest.git --verify=false" $(MAKE) $(HELM)

helm-repo-update:
	CMD="repo update" $(MAKE) $(HELM)

# Run linter for helm chart
lint: helm-repo-update
	$(foreach values,$(wildcard charts/*/lint/*.yaml), \
		$(eval chart := $(word 2, $(subst /, ,$(values)))) \
		CMD="dep build charts/$(chart)" $(MAKE) $(HELM) || exit 1; \
		CMD="lint charts/$(chart) -f $(values)" $(MAKE) $(HELM) || exit 1; \
	)

update: helm-repo-update
	$(foreach values,$(wildcard charts/*/Chart.yaml), \
		$(eval chart := $(word 2, $(subst /, ,$(values)))) \
		CMD="dep update charts/$(chart)" $(MAKE) $(HELM) || exit 1; \
        )

# Run template for helm charts
template: helm-repo-update
	$(foreach values,$(wildcard charts/*/lint/*.yaml), \
		$(eval chart := $(word 2, $(subst /, ,$(values)))) \
		CMD="dep build charts/$(chart)" $(MAKE) $(HELM) || exit 1; \
		CMD="template charts/$(chart) -f $(values)" $(MAKE) $(HELM) || exit 1; \
	)

unittest: helm-repo-update
	$(foreach values,$(wildcard */*/tests), \
		$(eval chart := $(word 2, $(subst /, ,$(values)))) \
		$(eval location := $(word 1, $(subst /, ,$(values)))) \
		CMD="dep build $(location)/$(chart)" $(MAKE) $(HELM) || exit 1; \
		CMD="unittest $(location)/$(chart)" $(MAKE) $(HELM) || exit 1; \
	)

lint-ct:
	CMD="lint --config .github/ci/ct.yaml --all" $(MAKE) $(CT)

lint-ct-local:
	CT="ct-local" $(MAKE) lint-ct

lint-local:
	HELM="helm-local" $(MAKE) lint

template-local:
	HELM="helm-local" $(MAKE) template
