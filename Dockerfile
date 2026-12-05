# DotPad web deployment: the Flutter web client and DotPad.Server (with the .NET 11 SDK) in one image.
#
#   docker build -t dotpad .
#   docker run -p 8080:8080 dotpad          → http://localhost:8080
#
# User programs run inside this container. Run it with resource limits (see docker-compose.yml)
# and put it behind HTTPS; set DOTPAD_TOKEN to restrict access.

ARG DOTNET_VERSION=11.0
ARG FLUTTER_VERSION=3.50.2

# ---------------------------------------------------------------- web client
FROM --platform=$BUILDPLATFORM debian:bookworm-slim AS web
ARG FLUTTER_VERSION
RUN apt-get update && apt-get install -y --no-install-recommends ca-certificates curl git unzip xz-utils \
    && rm -rf /var/lib/apt/lists/*
RUN curl -fsSL "https://storage.googleapis.com/flutter_infra_release/releases/stable/linux/flutter_linux_${FLUTTER_VERSION}-stable.tar.xz" \
    | tar -xJ -C /opt \
    && git config --global --add safe.directory /opt/flutter
ENV PATH="/opt/flutter/bin:${PATH}"
RUN flutter config --no-analytics && flutter precache --web
WORKDIR /src/app
COPY app/pubspec.yaml app/pubspec.lock ./
COPY app/third_party ./third_party
RUN flutter pub get
COPY app/ ./
RUN flutter build web --release --no-wasm-dry-run

# ---------------------------------------------------------------- server
FROM --platform=$BUILDPLATFORM mcr.microsoft.com/dotnet/sdk:${DOTNET_VERSION} AS server
ARG TARGETARCH
WORKDIR /src/server
COPY server/ ./
RUN RID="linux-$(echo ${TARGETARCH:-amd64} | sed 's/amd64/x64/')" \
    && dotnet publish DotPad.Server/DotPad.Server.csproj -c Release -r "$RID" --self-contained false \
       -p:PublishReadyToRun=true -o /out

# ---------------------------------------------------------------- runtime
# The SDK image provides the runtime, ASP.NET Core and the reference assemblies programs compile against,
# and (with clang) Native AOT builds. Set DOTPAD_NATIVE_AOT=0 to turn those off on busy shared servers.
FROM mcr.microsoft.com/dotnet/sdk:${DOTNET_VERSION}
ARG TARGETARCH
ENV DOTNET_CLI_TELEMETRY_OPTOUT=1 \
    DOTNET_NOLOGO=1 \
    DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 \
    DOTNET_CLI_HOME=/tmp \
    HOME=/tmp \
    NUGET_PACKAGES=/opt/nuget \
    ASPNETCORE_URLS=http://+:8080 \
    DOTPAD_RUN_TIMEOUT=120 \
    DOTPAD_RUN_MEMORY_MB=512 \
    DOTPAD_MAX_OUTPUT=2000000 \
    DOTPAD_MAX_RUNS=8
RUN apt-get update && apt-get install -y --no-install-recommends clang zlib1g-dev \
    && rm -rf /var/lib/apt/lists/*
RUN useradd --create-home --uid 10001 dotpad
# Fetch the Native AOT compiler packages (and FSharp.Core) now, so the container needs no NuGet access
# and works with a read-only file system.
RUN RID="linux-$(echo ${TARGETARCH:-amd64} | sed 's/amd64/x64/')" && mkdir -p /opt/nuget /tmp/warm && cd /tmp/warm \
    && dotnet new console -lang 'C#' -o cs >/dev/null && dotnet restore cs -r "$RID" -p:PublishAot=true \
    && dotnet new console -lang 'F#' -o fs >/dev/null && dotnet restore fs -r "$RID" -p:PublishAot=true \
    && cd / && rm -rf /tmp/warm /tmp/.dotnet /tmp/NuGetScratch* && chown -R dotpad /opt/nuget
WORKDIR /app
COPY --from=server /out ./
COPY --from=web /src/app/build/web ./wwwroot
USER dotpad
EXPOSE 8080
HEALTHCHECK --interval=30s --timeout=5s CMD curl -fsS http://localhost:8080/api/health || exit 1
ENTRYPOINT ["dotnet", "/app/DotPad.Server.dll"]
