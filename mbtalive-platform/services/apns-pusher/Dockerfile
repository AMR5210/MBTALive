FROM golang:1.25-alpine AS build
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
COPY . .
RUN CGO_ENABLED=0 GOOS=linux go build -ldflags="-s -w" -o /out/apns-pusher .

FROM gcr.io/distroless/static-debian12:nonroot
COPY --from=build /out/apns-pusher /apns-pusher
USER nonroot:nonroot
EXPOSE 8080
ENTRYPOINT ["/apns-pusher"]
