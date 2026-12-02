# renovate: image=ghcr.io/norwoodj/helm-docs
HELM_DOCS_IMAGE = ghcr.io/norwoodj/helm-docs:v1.15.1

gen-docs:
	$(CONTAINER_TOOL) run --rm \
		$(CONTAINER_USER_OPTION) \
		--volume "$(REPODIR):/helm-charts$(CONTAINER_VOLUME_OPTION_SUFFIX)" \
		-w /helm-charts \
		$(HELM_DOCS_IMAGE) \
		-c charts \
		--skip-version-footer \
		-t hack/docs/template.tmpl \
		-t _index.md.gotmpl \
		-o _index.md

docs-image:
	if [ ! -d $(WORKDIR)/vmdocs ]; then \
		git clone --depth 1 git@github.com:VictoriaMetrics/vmdocs $(WORKDIR)/vmdocs; \
	fi; \
	cd $(WORKDIR)/vmdocs && \
	git checkout main && \
	git pull origin main && \
	cd $(REPODIR) && \
	$(CONTAINER_TOOL) build \
		--build-arg UID=$(UID) \
		--platform $(DOCKER_PLATFORM) \
		-t vmdocs \
		$(WORKDIR)/vmdocs

docs-debug: gen-docs docs-image
	$(CONTAINER_TOOL) run \
		--rm \
		--name vmdocs \
		--platform $(DOCKER_PLATFORM) \
		-p 1313:1313 \
		-v ./:/opt/docs/content/helm \
		$(foreach chart,$(wildcard charts/*), -v ./$(chart):/opt/docs/content/helm/$(basename $(chart))) \
		vmdocs

docs-check-links: gen-docs docs-image
	rm -rf $(REPODIR)/.helm/docs/public
	mkdir -p $(REPODIR)/.helm/docs/public
	$(CONTAINER_TOOL) run \
		--rm \
		--name vmdocs \
		--platform $(DOCKER_PLATFORM) \
		$(CONTAINER_USER_OPTION) \
		-v $(REPODIR)/_index.md:/opt/docs/content/helm/_index.md$(CONTAINER_VOLUME_OPTION_SUFFIX) \
		$(foreach chart,$(wildcard charts/*), -v $(REPODIR)/$(chart):/opt/docs/content/helm/$(notdir $(chart))$(CONTAINER_VOLUME_OPTION_SUFFIX)) \
		-v $(REPODIR)/.helm/docs/public:/opt/docs/public$(CONTAINER_VOLUME_OPTION_SUFFIX) \
		--entrypoint /bin/sh \
		vmdocs \
		-c "yarn install && hugo --minify && yarn run check-links"; \
		status=$$?; \
		rm -rf $(REPODIR)/.helm/docs/public; \
		exit $$status

docs-images-to-webp: docs-image
	$(CONTAINER_TOOL) run \
		--rm \
		--entrypoint /usr/bin/find \
		--platform $(DOCKER_PLATFORM) \
		--name vmdocs \
		-v ./:/opt/docs/content/helm \
                $(foreach chart,$(wildcard charts/*), -v ./$(chart):/opt/docs/content/helm/$(basename $(chart))) \
		vmdocs \
			content/helm \
				-regex ".*\.\(png\|jpg\|jpeg\)" \
				-exec sh -c 'cwebp -preset drawing -m 6 -o $$(echo {} | cut -f-1 -d.).webp {} && rm -rf {}' {} \;
