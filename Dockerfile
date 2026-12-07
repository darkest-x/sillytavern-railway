FROM ghcr.io/sillytavern/sillytavern:latest
COPY config-bootstrap.yaml /opt/st-bootstrap.yaml
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
EXPOSE 8000
ENTRYPOINT ["/entrypoint.sh"]

# rebuild trigger 2026-12-07
