# RomRunner Server
#   docker build -t romrunner-server server/
#   docker run -d -p 8686:8686 -v /path/to/roms:/roms -v rr-data:/data \
#     -e ROMRUNNER_ADMIN_PASSWORD=change-me romrunner-server
FROM --platform=$BUILDPLATFORM golang:1.24-alpine AS build
ARG TARGETOS TARGETARCH TARGETVARIANT VERSION=dev
WORKDIR /src
COPY go.mod ./
COPY . .
RUN GOARM=${TARGETVARIANT#v} CGO_ENABLED=0 GOOS=$TARGETOS GOARCH=$TARGETARCH \
    go build -trimpath -ldflags "-s -w -X main.Version=${VERSION}" -o /out/romrunner-server . \
 && mkdir -p /out/roms /out/data

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/romrunner-server /usr/local/bin/romrunner-server
COPY --from=build --chown=65532:65532 /out/roms /roms
COPY --from=build --chown=65532:65532 /out/data /data
ENV ROMRUNNER_ROMS=/roms ROMRUNNER_DATA=/data ROMRUNNER_ADDR=:8686
VOLUME ["/roms", "/data"]
EXPOSE 8686
USER 65532:65532
HEALTHCHECK --interval=30s --timeout=5s CMD ["/usr/local/bin/romrunner-server", "-healthcheck"]
ENTRYPOINT ["/usr/local/bin/romrunner-server"]
