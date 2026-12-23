ARG DEBIAN=13
FROM debian:${DEBIAN}-slim
# Debian 11 is past its support, and its security archive lists packages it no longer serves.
RUN if grep -q bullseye /etc/os-release; then sed -i /debian-security/d /etc/apt/sources.list; fi \
 && apt-get update -qq \
 && apt-get install -y -qq --no-install-recommends openssh-server tmux htop procps fish tcsh \
 && mkdir -p /run/sshd /root/.ssh && chmod 700 /root/.ssh
CMD ["/usr/sbin/sshd", "-D", "-e"]
