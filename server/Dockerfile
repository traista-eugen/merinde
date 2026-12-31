# One static program, run as nobody in particular, on an image without a shell.
# The exact version, the same as in go.mod: a looser tag can stay on an old copy without the security fixes.
FROM golang:1.27.5-bookworm AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY cmd cmd
COPY internal internal
COPY migrations migrations
# Two packages at a time, so it also builds on a server with 1 GB.
RUN --mount=type=cache,target=/root/.cache/go-build \
  CGO_ENABLED=0 go build -p 2 -trimpath -ldflags='-s -w' -o /merinde ./cmd/merinde
RUN mkdir /photos

# Has the certificates for calling Apple, and a user "nonroot" (65532).
FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /merinde /merinde
# So a volume that Docker makes here belongs to the program. A real server mounts its own folder.
COPY --from=build --chown=65532:65532 /photos /photos
ENV MERINDE_LISTEN=:8080
# Go frees the 32 MiB of a password check when it has to, not before. Without this, many sign-ins at once took
# 146 MB.
ENV GOMEMLIMIT=96MiB
EXPOSE 8080
ENTRYPOINT ["/merinde"]
CMD ["serve"]
