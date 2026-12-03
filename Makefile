BINARY := vpp-snmp-agent
CMD := ./cmd/vpp-snmp-agent
VERSION ?= $(shell git describe --tags --always --dirty 2>/dev/null || echo dev)
BUILD_FLAGS := -trimpath -ldflags="-s -w -X main.version=$(VERSION)"

.PHONY: build test install clean package

build:
	go build $(BUILD_FLAGS) -o $(BINARY) $(CMD)

test:
	go test ./...

install:
	go install $(BUILD_FLAGS) $(CMD)

package: build
	mkdir -p dist
	cp $(BINARY) dist/
	VERSION=$(VERSION:v%=%) ARCH=$(shell go env GOARCH) nfpm package -f packaging/nfpm.yaml -p deb -t dist/
	VERSION=$(VERSION:v%=%) ARCH=$(shell go env GOARCH) nfpm package -f packaging/nfpm.yaml -p rpm -t dist/

clean:
	rm -f $(BINARY)
	rm -rf dist
