# syntax=docker/dockerfile:1
# Use Ubuntu 22.04 LTS as the base image
FROM ubuntu:22.04

# Set Arguments
ARG TARGETARCH
ARG CLIENT_VERSION=10781.21.0.1222
ARG INSTALLER_SOURCE_DIR=/home/UniVPN
ARG ACTUAL_INSTALL_DIR=/usr/local/UniVPN
ARG GUI_APP_PATH=${ACTUAL_INSTALL_DIR}
ARG GUI_APP_EXEC=UniVPN
ARG INSTALL_LOG_DIR=${ACTUAL_INSTALL_DIR}/log
ARG INSTALL_LOG_FILE=${INSTALL_LOG_DIR}/install.log
ARG FONTS_DIR=/usr/share/fonts
ARG USERNAME=vpnuser
ARG USER_UID=1000
ARG USER_GID=1000
ARG VNC_PASSWORD=univpn
ARG VNC_RESOLUTION=1280x800
ARG VNC_DEPTH=24

# Set environment variables
ENV DEBIAN_FRONTEND=noninteractive
ENV LANG=C.UTF-8
ENV LC_ALL=C.UTF-8
ENV USER=${USERNAME}
ENV HOME=/home/${USERNAME}
ENV DISPLAY=:1
ENV VNC_RESOLUTION=${VNC_RESOLUTION}
ENV VNC_PW=${VNC_PASSWORD}
ENV VNC_DEPTH=${VNC_DEPTH}
ENV TZ=Asia/Shanghai

# --- Auto Reconnect Configuration ---
ENV AUTO_RECONNECT=false
ENV RECONNECT_PING_TARGET=8.8.8.8
ENV RECONNECT_GRACE_PERIOD=60

# --- Pre-configure debconf for keyboard-configuration ---
RUN echo "keyboard-configuration keyboard-configuration/layoutcode string us" | debconf-set-selections && \
    echo "keyboard-configuration keyboard-configuration/modelcode string pc105" | debconf-set-selections && \
    echo "keyboard-configuration keyboard-configuration/variantcode string ''" | debconf-set-selections && \
    echo "keyboard-configuration keyboard-configuration/xkb-keymap select us" | debconf-set-selections

# Install dependencies
RUN apt-get update && \
    apt-get install -y --no-install-recommends \
    unzip \
    locales \
    ca-certificates \
    sudo \
    net-tools \
    iproute2 \
    iputils-ping \
    dante-server \
    tinyproxy \
    dbus \
    tzdata \
    libx11-6 \
    libxext6 \
    libxrender1 \
    libxtst6 \
    libqt5widgets5 \
    libqt5gui5 \
    libqt5core5a \
    libqt5dbus5 \
    fonts-liberation \
    fonts-noto-core \
    fonts-wqy-zenhei \
    tigervnc-standalone-server \
    tigervnc-tools \
    fluxbox \
    supervisor \
    novnc \
    websockify \
    && \
    locale-gen C.UTF-8 && \
    apt-get clean && \
    rm -rf /var/lib/apt/lists/*

# Configure timezone and fix dbus directory permissions
RUN ln -fs /usr/share/zoneinfo/$TZ /etc/localtime && \
    dpkg-reconfigure -f noninteractive tzdata && \
    mkdir -p /var/run/dbus && \
    chown messagebus:messagebus /var/run/dbus

# --- Add Font Cache Update Step ---
RUN echo "Updating font cache..." && \
    fc-cache -fv && \
    echo "Font cache updated."

# --- Create a Helper Reconnect Command ---
RUN echo '#!/bin/bash' > /usr/local/bin/reconnect && \
    echo 'echo "Killing UniVPN process to trigger restart..."' >> /usr/local/bin/reconnect && \
    echo 'pkill -f "/usr/local/UniVPN/UniVPN"' >> /usr/local/bin/reconnect && \
    chmod +x /usr/local/bin/reconnect

# Create the non-root user and group, add to sudoers
RUN groupadd --gid ${USER_GID} ${USERNAME} && \
    useradd --uid ${USER_UID} --gid ${USER_GID} --shell /bin/bash --create-home ${USERNAME} && \
    adduser ${USERNAME} sudo && \
    echo '%sudo ALL=(ALL) NOPASSWD:ALL' >> /etc/sudoers

# Verify home directory ownership and permissions
RUN echo "Verifying ${USERNAME} home directory..." && \
    ls -ld /home/${USERNAME} && \
    chown ${USERNAME}:${USERNAME} /home/${USERNAME} && \
    chmod 750 /home/${USERNAME} && \
    echo "Ownership/permissions verified for /home/${USERNAME}"

# Create installer source directory owned by user
RUN mkdir -p ${INSTALLER_SOURCE_DIR} && \
    chown ${USERNAME}:${USERNAME} ${INSTALLER_SOURCE_DIR}

# Set the working directory TO the installer source directory
WORKDIR ${INSTALLER_SOURCE_DIR}

# Mount bin/ and extract the architecture-matching installer zip without storing the zip in a layer
RUN --mount=type=bind,source=bin,target=/tmp/bin \
    ARCH="${TARGETARCH:-$(uname -m)}" && \
    case "$ARCH" in \
      amd64|x86_64) ARCH_PREFIXES="linux-64 linux-amd64 linux-x86_64" ;; \
      arm64|aarch64) ARCH_PREFIXES="linux-arm64 linux-aarch64 linuxarm-64" ;; \
      *) echo "Error: Unsupported architecture: $ARCH" && exit 1 ;; \
    esac && \
    ZIP_FILE="" && \
    for p in $ARCH_PREFIXES; do \
      if [ -f "/tmp/bin/univpn-${p}-${CLIENT_VERSION}.zip" ]; then \
        ZIP_FILE="/tmp/bin/univpn-${p}-${CLIENT_VERSION}.zip"; \
        break; \
      fi; \
    done && \
    if [ -z "$ZIP_FILE" ]; then \
      ZIP_FILE=$( \
        for p in $ARCH_PREFIXES; do \
          for f in /tmp/bin/univpn-${p}-*.zip; do \
            [ -e "$f" ] || continue; \
            ver=$(basename "$f" .zip | grep -oE '[0-9]+(\.[0-9]+)+$' || true); \
            [ -n "$ver" ] && printf '%s\t%s\n' "$ver" "$f"; \
          done; \
        done | sort -V -k1,1 | tail -n 1 | cut -f2- || true \
      ); \
    fi && \
    if [ -z "$ZIP_FILE" ]; then \
      echo "Error: No UniVPN zip file found in bin/ for architecture $ARCH"; \
      ls -la /tmp/bin; \
      exit 1; \
    fi && \
    echo "Using installer archive: $ZIP_FILE" && \
    unzip "$ZIP_FILE" -d ${INSTALLER_SOURCE_DIR} && \
    echo "Listing extracted files in ${INSTALLER_SOURCE_DIR}:" && \
    ls -l

# Find and verify the installer file
RUN INSTALLER_RUN_FILE=$(ls *.run 2>/dev/null | head -1) && \
    if [ -z "$INSTALLER_RUN_FILE" ]; then \
        echo "Error: No installer file matching '*.run' found in ${INSTALLER_SOURCE_DIR}."; \
        exit 1; \
    fi && \
    chmod +x "$INSTALLER_RUN_FILE" && \
    echo "Found and made executable: $INSTALLER_RUN_FILE" && \
    echo "INSTALLER_RUN_FILE=$INSTALLER_RUN_FILE" > /tmp/installer_env.sh

# Ensure the target log directory exists BEFORE running the installer
RUN mkdir -p ${INSTALL_LOG_DIR}

# Ensure the target fonts directory exists BEFORE running the installer
RUN mkdir -p ${FONTS_DIR} && \
    echo "Ensured directory ${FONTS_DIR} exists."

# Run the installer FROM the current directory, redirecting output to the log file
RUN . /tmp/installer_env.sh && \
    echo "Running installer as root from $(pwd)... Output logged to ${INSTALL_LOG_FILE}" && \
    ./$INSTALLER_RUN_FILE > ${INSTALL_LOG_FILE} 2>&1 \
    && \
    echo "Installation finished. Check ${INSTALL_LOG_FILE} for details."

# Clean up the installer file after successful execution
RUN . /tmp/installer_env.sh && \
    rm $INSTALLER_RUN_FILE && \
    rm /tmp/installer_env.sh && \
    echo "Removed installer file and environment script."

# --- VNC/Supervisor/noVNC Setup ---
# Create supervisor log directory
RUN mkdir -p /var/log/supervisor

# Copy supervisor configuration
COPY supervisord.conf /etc/supervisor/supervisord.conf

# Copy Dante configuration
COPY danted.conf /etc/danted.conf
RUN chown ${USERNAME}:${USERNAME} /etc/danted.conf

# Copy Tinyproxy configuration
COPY tinyproxy.conf /etc/tinyproxy/tinyproxy.conf

# Copy VNC startup script and Fluxbox config
COPY vnc_startup.sh /usr/local/bin/vnc_startup.sh
RUN mkdir -p /home/${USERNAME}/.fluxbox && \
    chown -R ${USERNAME}:${USERNAME} /home/${USERNAME}/.fluxbox
COPY fluxbox_keys /home/${USERNAME}/.fluxbox/keys
COPY fluxbox_menu /home/${USERNAME}/.fluxbox/menu
RUN chmod +x /usr/local/bin/vnc_startup.sh && \
    chown ${USERNAME}:${USERNAME} /home/${USERNAME}/.fluxbox/*

# Copy Dante wrapper script
COPY wait_and_start_dante.sh /usr/local/bin/wait_and_start_dante.sh
RUN chmod +x /usr/local/bin/wait_and_start_dante.sh

# Copy noVNC launch script
COPY novnc_launch.sh /usr/local/bin/novnc_launch.sh
RUN chmod +x /usr/local/bin/novnc_launch.sh

# --- Copy the UniVPN Keeper Script ---
COPY univpn-keeper.sh /usr/local/bin/univpn-keeper.sh
RUN chmod +x /usr/local/bin/univpn-keeper.sh

# --- Copy the Xtigervnc-session Script ---
COPY Xtigervnc-session /etc/X11/Xtigervnc-session
RUN chmod +x /etc/X11/Xtigervnc-session

# Set final working directory to user's home
WORKDIR /home/${USERNAME}

# Expose VNC and noVNC ports
EXPOSE 5901 6901

# Run Supervisor as the main process
CMD ["/usr/bin/supervisord", "-c", "/etc/supervisor/supervisord.conf"]

# --- Optional Metadata ---
LABEL maintainer="Xavier Xiong <zx900930@gmail.com>"
LABEL version="${CLIENT_VERSION}"
LABEL description="Docker container with VNC access for Huawei UniVPN GUI Client (v${CLIENT_VERSION})"
