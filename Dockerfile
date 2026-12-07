FROM ghcr.io/sillytavern/sillytavern:latest
COPY config-bootstrap.yaml /opt/st-bootstrap.yaml
COPY entrypoint.sh /entrypoint.sh
RUN chmod +x /entrypoint.sh
# Railway container lacks /.dockerenv, so ST's is-docker() is false -> runtime webpack compile OOMs in 512MB.
# Create the marker so ST uses the image's pre-baked dist/_webpack and skips compilation.
RUN touch /.dockerenv
EXPOSE 8000
ENTRYPOINT ["/entrypoint.sh"]
