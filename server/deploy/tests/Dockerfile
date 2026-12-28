# A made-up server for scripts/check-deploy.sh: Ubuntu as one rents it, with systemd and SSH, and nothing else.
FROM ubuntu:24.04
RUN apt-get update -qq && DEBIAN_FRONTEND=noninteractive apt-get install -y -qq \
  ca-certificates curl git iproute2 openssh-server rsync sudo systemd systemd-sysv >/dev/null \
  && ssh-keygen -A >/dev/null
STOPSIGNAL SIGRTMIN+3
CMD ["/sbin/init"]
