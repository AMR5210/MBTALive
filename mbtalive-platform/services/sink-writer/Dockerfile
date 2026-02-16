FROM golang:1.25-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /out/sink-writer .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/sink-writer /sink-writer
USER nonroot:nonroot
EXPOSE 8080
ENTRYPOINT ["/sink-writer"]
