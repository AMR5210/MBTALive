FROM golang:1.25-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /out/insights-api .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/insights-api /insights-api
USER nonroot:nonroot
EXPOSE 8080
ENTRYPOINT ["/insights-api"]
