# Multi-stage Dockerfile for Go backend

# Development stage
FROM golang:1.23-bullseye AS development

# Install air for live reloading in development (using compatible version)
RUN go install github.com/cosmtrek/air@v1.40.4

# Set working directory
WORKDIR /app

# Copy go mod and sum files
COPY go.mod go.sum ./

# Download dependencies
RUN go mod download

# Copy source code
COPY . .

# Expose port 8080
EXPOSE 8080

# Default command for development (with hot reload)
CMD ["air", "-c", ".air.toml"]

# Build stage — Alpine so the CGO (SQLite) binary links against musl and
# runs on the alpine production stage. (A glibc Debian build copied into
# Alpine fails at runtime with a loader error.)
FROM golang:1.23-alpine AS build

RUN apk add --no-cache gcc musl-dev

# Set working directory
WORKDIR /app

# Copy go mod and sum files
COPY go.mod go.sum ./

# Download dependencies
RUN go mod download

# Copy source code
COPY . .

# Build the application with CGO enabled for SQLite.
# _LARGEFILE64_SOURCE: musl hides pread64/off64_t behind this flag, which
# mattn/go-sqlite3's bundled SQLite requires.
RUN CGO_ENABLED=1 GOOS=linux CGO_CFLAGS="-D_LARGEFILE64_SOURCE" go build -o main .

# Production stage — same libc (musl) as the build stage.
FROM alpine:3.21 AS production

# Install ca-certificates for HTTPS requests
RUN apk --no-cache add ca-certificates

# Set working directory
WORKDIR /root/

# Copy the binary from build stage
COPY --from=build /app/main .

# Expose port 8080
EXPOSE 8080

# Run the binary
CMD ["./main"]

# Default stage (development)
FROM development AS default
