# Architecture-neutral data. ADD preserves the tar's hard links.
FROM scratch
ADD catalog.tar /catalog/
ARG REVISION
LABEL org.opencontainers.image.revision=$REVISION
