FROM golang:1.27-alpine
ARG HELM_DOCS_COMMIT=6610265bf35d0ed4ba1f5bd5a3d30e48fc34b80a
RUN \
   go install github.com/norwoodj/helm-docs/cmd/helm-docs@${HELM_DOCS_COMMIT} && \
   mv /go/bin/helm-docs /bin/helm-docs
